import SwiftUI
import TranscriptCore

/// Lives outside the setup sheet so it stays visible after Connect and sync.
struct ImportStatus: View {
    @ObservedObject var model: TranscriptModel

    var body: some View {
        let counts = model.connected.granolaCounts
        let paused = model.recording || model.starting
        if counts == nil || (counts?.pending ?? 0) > 0 {
            VStack(alignment: .leading, spacing: 5) {
                let offline = counts == nil && !model.syncing && !paused
                let title = model.connected.settings.automaticDaily == true ? "Preparing your meetings" : "Syncing Granola"
                Text(paused ? "Sync paused during call" : offline ? "Granola unavailable" : title)
                    .font(.system(size: 12, weight: .semibold))
                if let counts {
                    ProgressView(value: Double(counts.synced), total: Double(max(1, counts.total)))
                        .tint(Theme.accent).accessibilityLabel("Granola transcripts synced")
                    Text("\(counts.synced) of \(counts.total) transcripts synced")
                        .monospacedDigit()
                    if counts.failed > 0 { Text("\(counts.failed) unavailable. Will retry.") }
                } else if !paused {
                    Text(offline ? "Check Answer sources in Settings." : "Checking Granola access…")
                }
            }.font(.caption).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
        }
    }
}

/// Calendar access is requested only from the connection button. Automation starts on Save.
struct DailySetup: View {
    @ObservedObject var model: TranscriptModel
    @ObservedObject var calendar: MeetingCalendar
    @Binding var settings: ConnectedAnswers.Settings
    @State private var connecting = false
    @State private var showNotes = false

    private var selected: [MeetingCalendar.CalendarChoice] {
        calendar.calendars.filter { calendar.selectedIDs.contains($0.id) }
    }
    private var enabled: Binding<Bool> {
        Binding(get: { settings.automaticDaily == true }, set: { settings.automaticDaily = $0 ? true : nil })
    }
    private func summary(_ notes: DailyAutomation) -> String {
        if notes.upcoming.isEmpty, !notes.reviews.isEmpty {
            return notes.reviews.count == 1 ? "1 after-call review today" : "\(notes.reviews.count) after-call reviews today"
        }
        let count = notes.upcoming.reduce(0) { $0 + $1.count }
        let ready = count == 1 ? "1 answer ready" : "\(count) answers ready"
        let meetings = notes.briefs.count == 1 ? "1 meeting today" : "\(notes.briefs.count) meetings today"
        return ready + " · " + meetings
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "calendar.badge.clock").font(.title2).foregroundStyle(Theme.accent)
                Text("Daily Meeting Notes").font(.headline)
                Spacer()
                if calendar.connected || enabled.wrappedValue {
                    Toggle("Prepare daily notes", isOn: enabled).labelsHidden().toggleStyle(.switch)
                }
                if !calendar.connected {
                    Button(connecting ? "Connecting…" : "Connect Calendar") {
                        connecting = true
                        Task {
                            await calendar.connect()
                            connecting = false
                            if calendar.connected {
                                if calendar.calendars.count == 1, let only = calendar.calendars.first, selected.isEmpty {
                                    calendar.toggle(only.id)
                                }
                                enabled.wrappedValue = true
                            }
                        }
                    }.disabled(connecting)
                }
            }
            Text("While the app is open, it matches agenda questions to your sources on this Mac and flags gaps after calls.")
                .font(.callout).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
            if !calendar.connected && (calendar.authorization == .denied || calendar.authorization == .restricted || calendar.authorization == .writeOnly) {
                Text(calendar.status).font(.callout).foregroundStyle(Theme.warning)
            }
            if calendar.connected && enabled.wrappedValue {
                HStack {
                    Menu {
                        ForEach(calendar.calendars) { choice in
                            Toggle(choice.title, isOn: Binding(get: { calendar.selectedIDs.contains(choice.id) },
                                set: { _ in calendar.toggle(choice.id) }))
                        }
                    } label: {
                        Text(selected.isEmpty ? "Choose calendars" : "Calendars selected: \(selected.count)")
                    }.fixedSize()
                    Text("These also appear in Meetings.").font(.caption).foregroundStyle(Theme.soft)
                }
                if model.connected.settings.automaticDaily == true, let notes = model.automaticNotes {
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: summary(notes))
                            Text("Last checked \(notes.generated.formatted(date: .omitted, time: .shortened))").foregroundStyle(Theme.soft)
                        }.font(.caption)
                        Spacer()
                        Button("Review privately…") { showNotes = true }.disabled(notes.briefs.isEmpty)
                    }
                    if notes.briefs.isEmpty {
                        Text("No meetings today on these calendars.").font(.callout)
                    } else if notes.upcoming.contains(where: { $0.count == 0 }) {
                        Text("Some calls have no matching answers. Check the source sync or add approved notes.").font(.callout).foregroundStyle(Theme.warning)
                    }
                } else {
                    Text("Starts on sync. Refreshes at 7 AM, noon and 6 PM, and when meetings or sources change.")
                        .font(.caption).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14).background(Theme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .sheet(isPresented: $showNotes) { DailyReview(model: model) }
    }
}

private struct DailyReview: View {
    @ObservedObject var model: TranscriptModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.controlActiveState) private var active
    @State private var reveal = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Today’s meeting notes").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if reveal && active == .key, let notes = model.automaticNotes {
                HStack {
                    Text("Check past replies before quoting them.").font(.callout)
                    Spacer()
                    Button("Hide") { reveal = false }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(notes.upcoming + notes.reviews, id: \.event.id) { brief in
                            Divider()
                            Text(verbatim: brief.event.title).font(.headline)
                            Text(brief.event.start.formatted(date: .omitted, time: .shortened) +
                                 (brief.review ? " · After-call review" : " · Likely questions"))
                                .font(.caption).foregroundStyle(.secondary)
                            if brief.items.isEmpty {
                                Text(brief.review ? "No matching questions to review." : "No supported answers yet.").foregroundStyle(.secondary)
                            }
                            ForEach(brief.items.indices, id: \.self) { i in
                                item(brief.items[i])
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.privacySensitive()
            } else {
                Spacer()
                Text("Stop sharing your screen before revealing private notes.")
                Button("Show for 30s") { reveal = true }.disabled(active != .key || model.automaticNotes == nil)
                Spacer()
            }
        }
        .padding(24).frame(width: 530, height: 440)
        .privateSheet().hidePrivateContent { reveal = false }
        .onChange(of: active) { _, state in if state != .key { reveal = false } }
        .onChange(of: model.automaticNotes?.generated) { _, _ in reveal = false }
        .task(id: reveal) {
            guard reveal else { return }
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            reveal = false
        }
    }

    private func item(_ value: DailyAutomation.Item) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: value.question).fontWeight(.medium)
            if let reply = value.result {
                if let text = reply.text { Text(verbatim: text) }
                if let caveat = reply.caveat { Text(verbatim: caveat).foregroundStyle(Theme.warning) }
                ForEach(reply.gaps, id: \.self) { Text("Needs confirmation · \($0)").foregroundStyle(Theme.warning) }
                if let info = reply.saved.first?.syncInfo { Text(verbatim: info).font(.caption) }
                if reply.caveat != nil && !reply.saved.isEmpty {
                    DisclosureGroup("Compare sources") {
                        ForEach(reply.saved.prefix(5)) { row in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: row.draft.title).font(.caption).foregroundStyle(.secondary)
                                Text(verbatim: row.draft.answer)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } else {
                    Text(verbatim: Set(reply.saved.map { $0.draft.title }).sorted().joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Needs confirmation").foregroundStyle(Theme.warning)
            }
        }
    }
}
