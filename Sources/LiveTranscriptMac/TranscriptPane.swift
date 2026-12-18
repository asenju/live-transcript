import AppKit
import SwiftUI
import TranscriptCore

/// Find-in-transcript state. Separate from the model so typing a query redraws only the transcript.
@MainActor final class FindState: ObservableObject {
    @Published var isVisible = false
    @Published var query = ""
    @Published private(set) var matches: [UUID] = []
    @Published private(set) var current: Int?
    @Published private(set) var focusRequest = UUID()
    var currentID: UUID? { current.flatMap { matches.indices.contains($0) ? matches[$0] : nil } }

    func show() { isVisible = true; focusRequest = UUID() }
    func hide() { isVisible = false; query = ""; matches = []; current = nil }
    /// Recomputes matches, keeping the current match when it still exists.
    func refresh(in segments: [Segment], resetPosition: Bool = false) {
        let previous = currentID
        let found = TranscriptSearch.matches(query, in: segments)
        if found != matches { matches = found }
        let position = resetPosition ? nil : previous.flatMap { matches.firstIndex(of: $0) }
        let next = position ?? (matches.isEmpty ? nil : 0)
        if current != next { current = next }
    }
    func step(forward: Bool) {
        current = TranscriptSearch.step(from: current, count: matches.count, forward: forward)
    }
}

struct TranscriptStyle: Equatable {
    var fontSize: Double
    var compact: Bool
    var hideTimestamps: Bool
    var showConfidence: Bool
    var highlightAllMatches: Bool
    /// Speaker names sit in their own column when the page is wide enough.
    var gutter = false
    static let gutterWidth: CGFloat = 92
    var lineSpacing: Double { compact ? 3 : fontSize * 0.34 }
    /// About 70 characters, so a wide window does not stretch the lines.
    var measure: CGFloat { fontSize * 36 }
    /// The column needs room for roughly 45 characters beside it.
    static func fitsGutter(width: CGFloat, fontSize: Double) -> Bool {
        width - Theme.pageInset * 2 - gutterWidth >= fontSize * 21
    }
}

/// One transcript segment, set like a printed interview: the speaker is named once per turn.
/// Equatable so SwiftUI skips rows whose inputs did not change.
struct TranscriptRow: View, Equatable {
    enum Match: Equatable { case none, match, current }
    let segment: Segment
    let side: SpeakerSide
    let startsTurn: Bool
    let moments: [Moment]
    let bookmarked: Bool
    let selected: Bool
    let match: Match
    let query: String
    /// The part of this line the prompter is answering, marked like a highlighter stroke.
    var asked: String? = nil
    let style: TranscriptStyle
    @State private var hovered = false

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.segment == b.segment && a.side == b.side && a.startsTurn == b.startsTurn && a.moments == b.moments
            && a.bookmarked == b.bookmarked && a.selected == b.selected && a.match == b.match
            && a.query == b.query && a.asked == b.asked && a.style == b.style
    }

    var body: some View {
        Group {
            if style.gutter {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    VStack(alignment: .leading, spacing: 3) {
                        if startsTurn { speaker }
                        if !style.hideTimestamps { time.opacity(startsTurn || hovered ? 1 : 0) }
                    }.frame(width: TranscriptStyle.gutterWidth, alignment: .leading)
                    words
                }
            } else {
                VStack(alignment: .leading, spacing: style.compact ? 2 : 5) {
                    if startsTurn {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            speaker
                            if !style.hideTimestamps { time }
                        }
                    }
                    words
                }
            }
        }
        .padding(.vertical, style.compact ? 2 : 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { RoundedRectangle(cornerRadius: 10).fill(background).padding(.horizontal, -12) }
        .overlay(alignment: .topTrailing) {
            // Without the margin column, a later line in a turn shows its time here under the pointer.
            if !style.gutter && !startsTurn && hovered && !style.hideTimestamps {
                time.padding(.horizontal, 6).padding(.vertical, 4).background(Theme.page, in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(.top, startsTurn ? (style.compact ? 8 : 18) : (style.compact ? 2 : 6))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }

    private var speaker: some View {
        // One line in the margin; the full name stays in the tooltip and for VoiceOver.
        Text(side == .unknown ? "Unknown" : side.shortLabel).font(.system(size: 13, weight: .semibold))
            .foregroundStyle(side == .other ? Theme.ink : Theme.faint)
            .lineLimit(1).fixedSize()
            .help(side.sourceLabel).accessibilityLabel(side.sourceLabel)
    }
    private var time: some View {
        Text(segment.timestamp, style: .time).font(.system(size: 11)).monospacedDigit()
            .foregroundStyle(Theme.faint).lineLimit(1).fixedSize()
    }
    private var words: some View {
        VStack(alignment: .leading, spacing: style.compact ? 4 : 8) {
            Text(highlighted).font(.system(size: style.fontSize)).lineSpacing(style.lineSpacing)
                .foregroundStyle(side == .you ? Theme.ownWords : Theme.ink)
                .textSelection(.enabled)
                .accessibilityValue(startsTurn || style.hideTimestamps ? "" : segment.timestamp.formatted(date: .omitted, time: .shortened))
                .frame(maxWidth: style.measure, alignment: .leading)
            if !moments.isEmpty || bookmarked {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { markers }.fixedSize()
                    VStack(alignment: .leading, spacing: 4) { markers }
                }
            }
        }
    }
    @ViewBuilder private var markers: some View {
        ForEach(moments) { moment in
            let label = marker(moment.kind.title, moment.kind.symbol)
            if style.showConfidence { label.help(moment.confidenceDescription) } else { label }
        }
        if bookmarked { marker("Bookmarked", "bookmark.fill") }
    }
    private func marker(_ title: String, _ symbol: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 11, weight: .medium)).accessibilityHidden(true)
            Text(title).font(.system(size: 12, weight: .medium))
        }.foregroundStyle(Theme.soft)
    }

    private var background: Color {
        if selected { return Theme.accent.opacity(0.14) }
        if match == .current { return Theme.accent.opacity(0.10) }
        return .clear
    }
    private var highlighted: AttributedString {
        var text = AttributedString(segment.text)
        if let asked, let range = segment.text.range(of: asked, options: [.caseInsensitive, .diacriticInsensitive]),
           let marked = Range(range, in: text) {
            text[marked].backgroundColor = Theme.marker
            text[marked].foregroundColor = Theme.onMarker
        }
        guard match != .none else { return text }
        for range in TranscriptSearch.ranges(of: query, in: segment.text) {
            guard let attributed = Range(range, in: text) else { continue }
            text[attributed].backgroundColor = Theme.accent.opacity(match == .current ? 0.42 : 0.2)
        }
        return text
    }
}

/// Partial speech, ending in a still caret. Observes only the live state, so the transcript
/// list is not redrawn as words arrive.
struct InterimRow: View {
    @ObservedObject var live: LiveAudioState
    let style: TranscriptStyle
    let onChange: () -> Void
    var body: some View {
        Group {
            if !live.interim.isEmpty {
                (Text(live.interim).foregroundStyle(Theme.soft) + Text("\u{2009}|").fontWeight(.light).foregroundStyle(Theme.accent))
                    .font(.system(size: style.fontSize)).lineSpacing(style.lineSpacing)
                    .frame(maxWidth: style.measure, alignment: .leading)
                    .padding(.leading, style.gutter ? TranscriptStyle.gutterWidth : 0)
                    .padding(.top, style.compact ? 8 : 18)
                    .accessibilityLabel(live.interim)
            }
        }.onChange(of: live.interim) { _, _ in onChange() }
    }
}

/// A still line of sound: the app's mark for "nothing has been said yet".
struct SoundLine: View {
    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 7, count = Int(size.width / step)
            guard count > 1 else { return }
            for index in 0..<count {
                let position = Double(index) / Double(count - 1), x = Double(index)
                let swell = pow(sin(.pi * position), 1.6)
                let voice = abs(sin(x * 0.83) + 0.7 * sin(x * 0.31 + 1.3) + 0.5 * sin(x * 2.17)) / 2.2
                let height = 3 + (size.height - 3) * swell * voice
                let bar = CGRect(x: CGFloat(index) * step, y: (size.height - height) / 2, width: 2.5, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 1.25), with: .color(Theme.accent.opacity(0.22 + 0.6 * swell)))
            }
        }.accessibilityHidden(true)
    }
}

/// Before anyone speaks, the page is about the meeting you are walking into.
struct EmptyTranscriptState: View {
    @ObservedObject var model: TranscriptModel
    @ObservedObject var live: LiveAudioState
    private var title: String {
        if model.recording { return "Listening" }
        if model.starting { return "Starting" }
        return model.meetingEvent == nil ? "Ready when you are" : model.displayTitle
    }
    private var message: String {
        if model.recording {
            return model.captureMode == .meetingAudio ? "The transcript appears as people speak in your call or video."
                : "Your transcript will appear as people speak."
        }
        if model.starting { return "Connecting to your audio inputs." }
        return "Press Start when your call begins. Speech is transcribed on this Mac."
    }
    var body: some View {
        if live.interim.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SoundLine().frame(maxWidth: 300).frame(height: 44)
                if !model.recording, !model.starting, let event = model.meetingEvent {
                    let running = event.start <= Date() && Date() < event.end
                    Text(running ? "Now, until \(event.end.formatted(date: .omitted, time: .shortened))" : MeetingDay.label(event.start))
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.accent).padding(.top, 36)
                }
                Text(title).font(.serif(title.count > 44 ? 34 : 46, .medium)).tracking(-1).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, model.meetingEvent == nil || model.recording || model.starting ? 36 : 8)
                Text(message).font(.system(size: 16)).lineSpacing(5).foregroundStyle(Theme.soft)
                    .frame(maxWidth: 440, alignment: .leading).fixedSize(horizontal: false, vertical: true).padding(.top, 14)
                if !model.recording && !model.starting {
                    HStack(spacing: 18) {
                        StartMeetingButton(model: model).fixedSize()
                        AudioPicker(model: model)
                    }.padding(.top, 30)
                    if model.isLoaded {
                        Button("Preview an example") { model.showDemo() }
                            .buttonStyle(.jump).font(.system(size: 13)).padding(.top, 26)
                    }
                }
            }.frame(maxWidth: 560, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 84).padding(.leading, 20)
        }
    }
}

struct AudioPicker: View {
    @ObservedObject var model: TranscriptModel
    var body: some View {
        Menu {
            Picker("Audio to record", selection: $model.captureMode) {
                ForEach(SpeechCaptureMode.allCases) { mode in Text(mode.title).tag(mode) }
            }.pickerStyle(.inline).labelsHidden()
        } label: { Text(model.captureMode.title).font(.system(size: 13)) }
            .menuStyle(.borderlessButton).tint(Theme.soft).fixedSize()
            .help("Choose which audio to capture before recording")
            .accessibilityLabel("Audio to record").accessibilityValue(model.captureMode.title)
    }
}

struct FindBar: View {
    @ObservedObject var find: FindState
    let segments: [Segment]
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.soft)
            TextField("Find in transcript", text: $find.query, prompt: Text("Find in transcript").foregroundStyle(Theme.faint))
                .textFieldStyle(.plain).focused($focused)
                .onSubmit { find.step(forward: true) }
                .onExitCommand { find.hide() }
            if !TranscriptSearch.normalizedQuery(find.query).isEmpty {
                Text(find.matches.isEmpty ? "No matches" : "\((find.current ?? 0) + 1) of \(find.matches.count)")
                    .font(.caption).monospacedDigit().foregroundStyle(Theme.soft)
            }
            HStack(spacing: 0) {
                Button { find.step(forward: false) } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(.smallIcon).disabled(find.matches.isEmpty).help("Previous match (Shift-Command-G)")
                    .accessibilityLabel("Previous match")
                Button { find.step(forward: true) } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.smallIcon).disabled(find.matches.isEmpty).help("Next match (Command-G)")
                    .accessibilityLabel("Next match")
            }
            Button("Done") { find.hide() }.buttonStyle(.jump)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 12).frame(height: 34)
        .background(Theme.side, in: RoundedRectangle(cornerRadius: 9))
        .onAppear { focused = true }
        .onChange(of: find.focusRequest) { _, _ in focused = true }
        .onChange(of: find.query) { _, _ in find.refresh(in: segments, resetPosition: true) }
    }
}

/// Input levels for the recording bar. Off by default because it moves constantly.
struct LevelMeter: View {
    @ObservedObject var live: LiveAudioState
    let mode: SpeechCaptureMode
    var body: some View {
        HStack(spacing: 10) {
            if mode.includesMicrophone { bar("mic.fill", live.microphoneLevel) }
            if mode.includesMeetingAudio { bar("speaker.wave.2.fill", live.playbackLevel) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Input levels")
    }
    private func bar(_ symbol: String, _ level: Double) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9)).foregroundStyle(Theme.soft)
            Capsule().fill(Theme.line).frame(width: 34, height: 3)
                .overlay(alignment: .leading) {
                    Capsule().fill(Theme.accent).frame(width: 34 * min(1, max(0, level)), height: 3)
                        .animation(.linear(duration: 0.1), value: level)
                }
        }
    }
}

/// Shows only problems: "Not saved" with a retry, then a brief "Saved" once it recovers.
struct SaveIndicator: View {
    @ObservedObject var status: SaveStatus
    let retry: () -> Void
    var body: some View {
        if let failure = status.failure {
            HStack(spacing: 6) {
                Label("Not saved", systemImage: "exclamationmark.triangle.fill")
                Button("Retry", action: retry).buttonStyle(.jump)
            }
            .font(.system(size: 12)).foregroundStyle(Theme.warning).help(failure)
        } else if status.recovered {
            Label("Saved", systemImage: "checkmark").font(.system(size: 12)).foregroundStyle(Theme.soft)
        }
    }
}

/// The running clock, in its own small view because it ticks.
struct RecordingLabel: View {
    let start: Date?
    let showClock: Bool
    var body: some View {
        if showClock, let start {
            TimelineView(.periodic(from: start, by: 1)) { context in
                let elapsed = MeetingClock.elapsed(context.date.timeIntervalSince(start))
                Text(elapsed).monospacedDigit().accessibilityLabel("Recording " + elapsed)
            }.fontWeight(.medium).fixedSize()
        } else {
            Text("Recording").fontWeight(.medium).fixedSize()
        }
    }
}

/// Event date plus time in and time left, refreshed each minute.
struct MeetingSubtitle: View {
    let event: ScheduledMeeting
    let showClock: Bool
    /// During the call only the time that is left matters.
    var live = false
    var body: some View {
        TimelineView(.everyMinute) { context in
            let date = event.start.formatted(.dateTime.weekday(.wide).month().day().hour().minute())
            if showClock, let status = MeetingClock.status(start: event.start, end: event.end, now: context.date) {
                // The running clock already shows the time in.
                Text(live ? (status.components(separatedBy: " · ").last ?? status) : date + " · " + status)
            } else {
                Text(date)
            }
        }
    }
}
