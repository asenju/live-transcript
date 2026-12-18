import AppKit
import SwiftUI
import TranscriptCore

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = TranscriptModel()
    let miniWindow = MiniWindowController()
    func applicationWillFinishLaunching(_ notification: Notification) {
        // One meeting window; the system's tab bar commands only add clutter to the View menu.
        NSWindow.allowsAutomaticWindowTabbing = false
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationWillTerminate(_ notification: Notification) {
        miniWindow.close()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    /// Asks before ending a recording, then writes the meeting before the app exits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.recording || model.starting {
            let alert = NSAlert()
            alert.messageText = "Stop recording and quit?"
            alert.informativeText = "Live Transcript is recording. The transcript so far will be saved."
            alert.addButton(withTitle: "Keep Recording").keyEquivalent = "\r"
            alert.addButton(withTitle: "Stop and Quit").hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        guard !model.shutdown() else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "This meeting couldn’t be saved"
        alert.informativeText = (model.saveStatus.failure ?? "The file could not be written.") + " Quit anyway?"
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Anyway")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}

@main struct LiveTranscriptMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene {
        let model = delegate.model
        WindowGroup("Live Transcript") {
            TranscriptWindow(model: model, miniWindow: delegate.miniWindow)
                .frame(minWidth: 1100, minHeight: 540)
        }
        .defaultSize(width: 1380, height: 760)
        // The meeting's own title is the title; the panes run to the top edge.
        .windowStyle(.hiddenTitleBar)
        .commands { TranscriptCommands(model: model) }
        Settings { TranscriptSettings(model: model) }
    }
}

struct TranscriptCommands: Commands {
    @ObservedObject var model: TranscriptModel
    @AppStorage(PreferenceKey.textSize) private var textSize = Preferences.defaultTextSize
    @AppStorage(PreferenceKey.quietMode) private var quietMode = false
    @AppStorage(PreferenceKey.miniWindow) private var miniWindow = false
    @AppStorage(PreferenceKey.bookmarks) private var bookmarks = true
    @AppStorage(PreferenceKey.askBox) private var askBox = true
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Meeting") { model.reset() }.keyboardShortcut("n", modifiers: [.command])
                .disabled(model.recording || model.starting || !model.isLoaded)
            Divider()
            Button(model.starting ? "Cancel Recording" : model.recording ? "Stop Recording"
                   : model.isDemo || model.session.segments.isEmpty ? "Start Meeting" : "Resume Meeting") {
                Task { await model.toggleRecording() }
            }.keyboardShortcut("r", modifiers: [.command])
                .disabled(!model.isLoaded)
            Divider()
            Button("Export Transcript…") { model.exportTranscript() }.keyboardShortcut("e", modifiers: [.command])
            Menu("Export As") {
                ForEach(TranscriptExportFormat.allCases) { format in
                    Button(format.title + "…") { model.exportTranscript(format: format) }
                }
            }
        }
        // No help book ships with the app; an empty group avoids a menu item that only says help is unavailable.
        CommandGroup(replacing: .help) {}
        CommandGroup(after: .pasteboard) {
            Button("Copy Transcript") { model.copyTranscript() }.keyboardShortcut("c", modifiers: [.command, .shift])
        }
        CommandGroup(after: .textEditing) {
            Divider()
            Button("Find in Transcript…") { model.showFind() }.keyboardShortcut("f", modifiers: [.command])
            Button("Find Next") { model.findStep(forward: true) }.keyboardShortcut("g", modifiers: [.command])
            Button("Find Previous") { model.findStep(forward: false) }.keyboardShortcut("g", modifiers: [.command, .shift])
        }
        CommandGroup(after: .toolbar) {
            Button("Bigger Text") { textSize = Preferences.textSize(from: textSize, step: 1) }.keyboardShortcut("+", modifiers: [.command])
            Button("Smaller Text") { textSize = Preferences.textSize(from: textSize, step: -1) }.keyboardShortcut("-", modifiers: [.command])
            Button("Actual Size") { textSize = Preferences.textSize(from: textSize, step: 0) }.keyboardShortcut("0", modifiers: [.command])
            Divider()
        }
        CommandMenu("Meeting") {
            Button("Bookmark This Moment") { model.toggleBookmark() }.keyboardShortcut("b", modifiers: [.command])
                .disabled(!bookmarks)
            Divider()
            Button("Search Meetings…") { model.focusSearch() }.keyboardShortcut("f", modifiers: [.command, .shift])
            Button("Answer Now") { model.answerNow() }.keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(!model.isLoaded)
            Divider()
            Toggle("Quiet Mode", isOn: $quietMode).keyboardShortcut("m", modifiers: [.command, .shift])
        }
    }
}

/// Lets the window ask before closing while recording. Forwards every other delegate call to SwiftUI's delegate.
struct WindowCloseGuard: NSViewRepresentable {
    let shouldClose: (NSWindow) -> Bool
    let willClose: () -> Void
    func makeNSView(context: Context) -> GuardView { GuardView() }
    func updateNSView(_ view: GuardView, context: Context) {
        view.handlers = (shouldClose, willClose)
        view.install()
    }

    final class GuardView: NSView {
        var handlers: ((NSWindow) -> Bool, () -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            install()
        }
        /// Re-checked on every update in case SwiftUI replaced the window delegate.
        func install() {
            guard let window, let handlers else { return }
            // Best effort only. Some screen sharing tools can still capture this window.
            if window.sharingType != .none { window.sharingType = .none }
            if let proxy = window.delegate as? WindowDelegateProxy {
                proxy.shouldClose = handlers.0; proxy.willClose = handlers.1
                return
            }
            let proxy = WindowDelegateProxy(original: window.delegate, shouldClose: handlers.0, willClose: handlers.1)
            // The window holds its delegate weakly; tie the proxy's lifetime to the window.
            objc_setAssociatedObject(window, &WindowDelegateProxy.associationKey, proxy, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            window.delegate = proxy
        }
    }
}

final class WindowDelegateProxy: NSObject, NSWindowDelegate {
    nonisolated(unsafe) static var associationKey: UInt8 = 0
    private weak var original: NSWindowDelegate?
    var shouldClose: (NSWindow) -> Bool
    var willClose: () -> Void
    init(original: NSWindowDelegate?, shouldClose: @escaping (NSWindow) -> Bool, willClose: @escaping () -> Void) {
        self.original = original; self.shouldClose = shouldClose; self.willClose = willClose
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard shouldClose(sender) else { return false }
        return original?.windowShouldClose?(sender) ?? true
    }
    func windowWillClose(_ notification: Notification) {
        willClose()
        original?.windowWillClose?(notification)
    }
    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (original?.responds(to: selector) ?? false)
    }
    override func forwardingTarget(for selector: Selector!) -> Any? {
        original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
    }
}

struct TranscriptWindow: View {
    @ObservedObject var model: TranscriptModel
    let miniWindow: MiniWindowController
    @ObservedObject private var find: FindState
    @State private var expandedAnswerID: UUID?
    @AppStorage(JevNoteService.preference) private var jevConnection = ""
    @State private var jevReview: JevReview?
    @State private var followLive = true
    @State private var renaming = false
    @State private var renameText = ""
    @State private var showsGutter = true
    /// The meetings list steps aside while you record and comes back when you stop.
    @State private var focusedOnCall = false
    @AppStorage("window.sidebarHidden") private var sidebarHidden = false
    @AppStorage(PreferenceKey.followAutomatically) private var followAutomatically = true
    @AppStorage(PreferenceKey.textSize) private var textSize = Preferences.defaultTextSize
    @AppStorage(PreferenceKey.compactDensity) private var compact = false
    @AppStorage(PreferenceKey.hideTimestamps) private var hideTimestamps = false
    @AppStorage(PreferenceKey.showMarkerConfidence) private var showConfidence = true
    @AppStorage(PreferenceKey.highlightFindMatches) private var highlightAllMatches = true
    @AppStorage(PreferenceKey.showMeetingClock) private var showMeetingClock = true
    @AppStorage(PreferenceKey.showLevelMeter) private var showLevelMeter = false
    @AppStorage(PreferenceKey.bookmarks) private var bookmarksEnabled = true
    @AppStorage(PreferenceKey.quietMode) private var quietMode = false
    @AppStorage(PreferenceKey.miniWindow) private var miniWindowEnabled = false
    @AppStorage(PreferenceKey.answerCopyButtons) private var copyButtons = true
    @AppStorage(PreferenceKey.askBox) private var askBox = true

    init(model: TranscriptModel, miniWindow: MiniWindowController) {
        self.model = model
        self.miniWindow = miniWindow
        _find = ObservedObject(wrappedValue: model.find)
    }

    private var fontSize: Double { Preferences.clamped(textSize, to: Preferences.textSizeRange, fallback: Preferences.defaultTextSize) }
    private var style: TranscriptStyle {
        TranscriptStyle(fontSize: fontSize, compact: compact, hideTimestamps: hideTimestamps, showConfidence: showConfidence,
                        highlightAllMatches: highlightAllMatches, gutter: showsGutter)
    }
    var body: some View {
        HSplitView {
            if showsSidebar {
                MeetingsSidebar(model: model, calendar: model.calendar, search: model.search).frame(minWidth: 210, idealWidth: 236, maxWidth: 290)
            }
            VStack(spacing: 0) {
                if !isStartPage { header }
                if let offer = model.meetingStartOffer { startOffer(offer) }
                documentBar
                Hairline()
                if find.isVisible && model.documentTab == "transcript" {
                    FindBar(find: find, segments: model.session.segments)
                        .padding(.horizontal, Theme.pageInset - 12).padding(.vertical, 10)
                    Hairline()
                }
                if model.documentTab == "notes" {
                    NotesDocument(model: model, state: model.writeUps)
                } else {
                    transcriptList
                }
                if model.recording, !model.playbackUnavailable, let status = model.playbackStatus {
                    PlaybackNotice(status: status, compact: false, retry: model.retryMacAudio)
                }
                captureNotice
            }.frame(minWidth: 430, maxWidth: .infinity).background(Theme.page.ignoresSafeArea())
            prompter.frame(minWidth: 380, idealWidth: showsSidebar ? 420 : 500, maxWidth: 680)
        }
        .onChange(of: model.recording || model.starting, initial: true) { _, active in focusedOnCall = active }
        .foregroundStyle(Theme.ink)
        .tint(Theme.accent)
        .background(Theme.page.ignoresSafeArea())
        .background(WindowCloseGuard(shouldClose: confirmClose) { miniWindow.close() })
        .background(hiddenShortcuts)
        .sheet(isPresented: $model.showSources, onDismiss: { SourceOnboarding.finish() }) {
            ConnectedSourcesView(model: model, firstLaunch: true)
        }
        .sheet(item: $jevReview) { review in
            JevReviewSheet(review: review)
        }
        .onChange(of: model.session.id) { jevReview = nil }
        .onChange(of: model.meetingNotes) { jevReview = nil }
        .onChange(of: miniWindowEnabled) { _, value in if AppProfile.privateSetup { miniWindow.setVisible(value, model: model) } }
        .onChange(of: quietMode) { _, value in model.quietModeChanged(value) }
        .alert("Rename meeting", isPresented: $renaming) {
            TextField("Meeting name", text: $renameText)
            Button("Rename") { model.renameMeeting(model.session.id, to: renameText) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Leave the name empty to use the calendar title.") }
        .alert("Live Transcript", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.dismissError() } })) {
            if let settings = model.recoverySettings {
                Button(settings.buttonTitle) { model.openRecordingSettings(settings) }
                Button("Cancel", role: .cancel) { model.dismissError() }
            } else {
                Button("OK") { model.dismissError() }
            }
        } message: { Text(model.errorMessage ?? "") }
    }

    /// Command-= also enlarges text; the menu shows Command-+.
    private var hiddenShortcuts: some View {
        Group {
            Button("") { textSize = Preferences.textSize(from: textSize, step: 1) }.keyboardShortcut("=", modifiers: [.command])
            Button("") { toggleSidebar() }.keyboardShortcut("s", modifiers: [.command, .control])
        }.opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }

    private var showsSidebar: Bool { !sidebarHidden && !focusedOnCall }
    private func toggleSidebar() {
        if showsSidebar { if model.recording || model.starting { focusedOnCall = true } else { sidebarHidden = true } }
        else { focusedOnCall = false; sidebarHidden = false }
    }
    /// Nothing recorded yet: the page introduces the meeting, so the header would only repeat it.
    private var isStartPage: Bool {
        model.documentTab != "notes" && model.session.segments.isEmpty && !model.isDemo && !model.recording && !model.starting
    }
    /// The line the prompter is answering, so the same words can be marked in the transcript.
    private var askedLine: (segment: UUID, words: String)? {
        guard let hint = model.liveHint else {
            return model.session.questions.last.map { ($0.segmentID, $0.text) }
        }
        let known = hint.segmentID ?? hint.questionID.flatMap { id in model.session.questions.first { $0.id == id }?.segmentID }
        let segment = known ?? model.session.segments.suffix(12).last { $0.text.localizedCaseInsensitiveContains(hint.text) }?.id
        return segment.map { ($0, hint.text) }
    }

    private func confirmClose(_ window: NSWindow) -> Bool {
        guard model.recording || model.starting else { return true }
        let alert = NSAlert()
        alert.messageText = "Stop recording and close?"
        alert.informativeText = "The transcript so far will be saved. Closing this window quits Live Transcript."
        alert.addButton(withTitle: "Keep Recording").keyEquivalent = "\r"
        alert.addButton(withTitle: "Stop and Close").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { response in
            guard response == .alertSecondButtonReturn else { return }
            Task { @MainActor in
                if model.recording || model.starting { await model.toggleRecording() }
                window.close()
            }
        }
        return false
    }

    private var header: some View {
        let title = model.isDemo ? "A conversation, in focus" : model.displayTitle
        return HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                // Long calendar titles step down a size instead of filling the page.
                Text(title)
                    .font(.serif(title.count > 44 ? 21 : 26, .medium)).tracking(-0.5)
                    .lineLimit(2).truncationMode(.tail).fixedSize(horizontal: false, vertical: true)
                    .onTapGesture(count: 2) { beginRename() }
                    .contextMenu { if !model.isDemo { Button("Rename…") { beginRename() } } }
                    .help(model.isDemo ? "" : "Double-click to rename")
                if model.isDemo {
                    HStack(spacing: 12) {
                        Text("Example transcript").foregroundStyle(Theme.soft)
                        Button("Exit example") { model.exitDemo() }.buttonStyle(.jump)
                    }.font(.system(size: 13))
                } else if let event = model.meetingEvent {
                    MeetingSubtitle(event: event, showClock: showMeetingClock, live: model.recording).font(.system(size: 13)).foregroundStyle(Theme.soft)
                }
            }
            Spacer(minLength: 0)
            // Full size at any window width; the title wraps instead.
            HStack(spacing: 14) {
                if model.recording {
                    if showLevelMeter { LevelMeter(live: model.live, mode: model.captureMode) }
                    HStack(spacing: 8) {
                        Circle().fill(Theme.recording).frame(width: 8, height: 8).accessibilityHidden(true)
                        RecordingLabel(start: model.recordingStartedAt, showClock: showMeetingClock)
                    }.font(.system(size: 14)).help("Recording " + model.captureMode.title)
                }
                StartMeetingButton(model: model)
            }.fixedSize().layoutPriority(1)
        }.padding(.horizontal, Theme.pageInset).padding(.top, 14).padding(.bottom, 8)
    }

    /// Transcript or Notes, then the actions on this document.
    private var documentBar: some View {
        HStack(spacing: 20) {
            Button { toggleSidebar() } label: { Image(systemName: "sidebar.left") }
                .buttonStyle(.icon).padding(.leading, -7).padding(.trailing, -10)
                .help((showsSidebar ? "Hide" : "Show") + " meetings (Control-Command-S)")
                .accessibilityLabel(showsSidebar ? "Hide meetings" : "Show meetings")
            documentTab("Transcript", "transcript")
            documentTab("Notes", "notes")
            Spacer(minLength: 0)
            SaveIndicator(status: model.saveStatus, retry: model.retrySave)
            HStack(spacing: 2) {
                if model.documentTab != "notes" && !find.isVisible {
                    Button { model.showFind() } label: { Image(systemName: "magnifyingglass") }
                        .help("Find in transcript (Command-F)").accessibilityLabel("Find in transcript")
                }
                Button { model.copyTranscript() } label: { Image(systemName: "doc.on.doc") }
                    .help("Copy transcript (Shift-Command-C)").accessibilityLabel("Copy transcript")
                    .disabled(model.session.segments.isEmpty)
                Button { model.exportTranscript() } label: { Image(systemName: "square.and.arrow.up") }
                    .help("Export transcript (Command-E)").accessibilityLabel("Export transcript")
                    .disabled(model.session.segments.isEmpty)
            }.buttonStyle(.icon).padding(.trailing, -7)
        }.padding(.horizontal, Theme.pageInset).padding(.top, isStartPage ? 10 : 0)
    }
    private func documentTab(_ title: String, _ value: String) -> some View {
        Button { model.documentTab = value } label: { TabLabel(title: title, selected: model.documentTab == value) }
            .buttonStyle(.plain).accessibilityAddTraits(model.documentTab == value ? .isSelected : [])
    }

    private func beginRename() {
        guard !model.isDemo, model.isLoaded else { return }
        renameText = model.displayTitle
        renaming = true
    }

    private func startOffer(_ event: ScheduledMeeting) -> some View {
        HStack(spacing: 12) {
            Text("“\(event.title)” has started.").font(.system(size: 13, weight: .medium)).lineLimit(1)
            Spacer(minLength: 8)
            Button("Not now") { model.dismissMeetingStartOffer() }.buttonStyle(ActionButtonStyle(role: .quiet))
            Button("Record") { Task { await model.acceptMeetingStartOffer() } }.buttonStyle(ActionButtonStyle())
        }
        .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 10)
        .background(Theme.side, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, Theme.pageInset - 12).padding(.bottom, 8)
    }

    private var transcriptList: some View {
        let segments = model.session.segments
        let moments = Dictionary(grouping: model.session.moments, by: \.segmentID)
        let bookmarked = bookmarksEnabled ? model.session.bookmarkedSegmentIDs : []
        let matches = find.isVisible ? Set(find.matches) : []
        let current = find.isVisible ? find.currentID : nil
        let query = find.query
        let style = self.style, fontSize = self.fontSize
        let turns = TranscriptTurns.starts(in: segments)
        let asked = askedLine
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if segments.isEmpty { EmptyTranscriptState(model: model, live: model.live) }
                    ForEach(segments) { segment in
                        let match: TranscriptRow.Match = segment.id == current ? .current
                            : (style.highlightAllMatches && matches.contains(segment.id)) ? .match : .none
                        TranscriptRow(segment: segment, side: SpeakerSide.from(source: segment.source),
                                      startsTurn: turns.contains(segment.id), moments: moments[segment.id] ?? [], bookmarked: bookmarked.contains(segment.id),
                                      selected: model.selectedSegment == segment.id, match: match,
                                      query: match == .none ? "" : query,
                                      asked: asked?.segment == segment.id ? asked?.words : nil, style: style)
                            .equatable()
                            .id(segment.id)
                    }
                    InterimRow(live: model.live, style: style) {
                        if followLive && followAutomatically { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                    Color.clear.frame(height: 1).padding(.top, 24).id("bottom")
                }.padding(.horizontal, Theme.pageInset).padding(.top, 4).frame(maxWidth: .infinity, alignment: .leading)
            }
            .onGeometryChange(for: Bool.self) { TranscriptStyle.fitsGutter(width: $0.size.width, fontSize: fontSize) } action: { showsGutter = $0 }
            .overlay(alignment: .bottom) {
                if !followLive && followAutomatically && !segments.isEmpty {
                    Button { followLive = true } label: {
                        Label("Jump to latest", systemImage: "arrow.down").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.accent).padding(.horizontal, 13).frame(height: 30)
                            .background(Theme.floating, in: Capsule())
                            .overlay { Capsule().strokeBorder(Theme.line) }
                            .shadow(color: .black.opacity(0.10), radius: 8, y: 2)
                    }.buttonStyle(.plain).padding(.bottom, 14)
                }
            }
            .onChange(of: model.selectedSegment) { _, value in
                if let value { followLive = false; withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(value, anchor: .center) } }
            }
            .onChange(of: find.currentID) { _, value in
                if let value { followLive = false; withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(value, anchor: .center) } }
            }
            .onChange(of: segments.count) { _, _ in
                if find.isVisible { find.refresh(in: model.session.segments) }
                if followLive && followAutomatically { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: followLive) { _, value in if value { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: followAutomatically) { _, value in if value { followLive = true; proxy.scrollTo("bottom", anchor: .bottom) } }
        }
    }

    /// Only what needs attention: connecting, a capture warning, or the audio choice before resuming.
    @ViewBuilder private var captureNotice: some View {
        if model.starting || model.captureWarning != nil || (!model.recording && !isStartPage && !model.isDemo) {
            Hairline()
            HStack(spacing: 10) {
                if model.starting {
                    ProgressView().controlSize(.mini)
                    Text(model.captureStatus).lineLimit(2).foregroundStyle(Theme.soft)
                } else if !model.recording {
                    AudioPicker(model: model).padding(.leading, -4)
                }
                if let warning = model.captureWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning).lineLimit(2).layoutPriority(1).help(warning)
                }
                Spacer(minLength: 0)
            }.font(.system(size: 13)).padding(.horizontal, Theme.pageInset).frame(minHeight: 44)
        }
    }

    // MARK: Assistant

    private var prompter: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("Q&A").font(.system(size: 18, weight: .semibold)).fixedSize()
                Spacer(minLength: 0)
                Toggle("Auto-answer", isOn: Binding(get: { model.automaticAnswers }, set: model.setAutomaticAnswers))
                    .toggleStyle(.switch).controlSize(.mini).font(.system(size: 13)).foregroundStyle(Theme.soft)
                    .fixedSize().disabled(model.isDemo)
                    .help("Suggest an answer when someone asks a question.")
                Button("Answer now") { model.answerNow() }
                    .buttonStyle(ActionButtonStyle(role: .quiet)).fixedSize().disabled(!model.isLoaded)
                    .help("Answer the latest question or the selected transcript line (Shift-Command-Return)")
                Menu {
                    Button("Key moments and bookmarks") { model.sidebar = "moments" }
                    if !quietMode && !model.assistantUpdates.items.isEmpty {
                        Button("Open newest update") { model.openNextAssistantUpdate() }
                            .keyboardShortcut("u", modifiers: [.command, .shift])
                    }
                    Menu("Meeting performance") {
                        let stats = model.performance
                        Text("\(stats.detected) auto-detected caller questions")
                        Text("\(stats.complete) replies · \(stats.partial) partial · \(stats.detected - stats.complete - stats.partial) without a reply")
                        Divider()
                        if let median = stats.percentile(0.5), let p95 = stats.percentile(0.95) {
                            Text("Median \(median) ms · 95th percentile \(p95) ms")
                            Text("\(stats.underSecond) of \(stats.delaysMS.count) timed replies under 1 s")
                        } else {
                            Text("No timed replies yet")
                        }
                        Text("Estimated from last audible Mac audio to first full reply")
                        Text("An existing preview counts as 0 ms. Overlap can shorten the estimate.")
                        Divider()
                        Text("Mac audio interrupted \(stats.interruptions) times · restored \(stats.recoveries) times")
                        if let warnings = stats.signalWarnings {
                            Text("Mac audio signal warnings \(warnings) · sound returned \(stats.signalReturns ?? 0)")
                        }
                    }
                    Divider()
                    Toggle("Quiet mode", isOn: $quietMode)
                    SettingsLink { Text("Assistant settings…") }
                } label: { Image(systemName: "ellipsis").font(.system(size: 13, weight: .medium)) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).tint(Theme.soft).frame(width: 24, height: 28)
                    .help("Bookmarks and assistant settings").accessibilityLabel("Assistant options")
            }.padding(.horizontal, Theme.paneInset).padding(.vertical, 15)
            Hairline()
            if model.sidebar == "moments" || model.sidebar == "ask" {
                Button { model.sidebar = "answers" } label: {
                    Label("Back to Q&A", systemImage: "chevron.left").font(.system(size: 13))
                }.buttonStyle(.jump).padding(.horizontal, Theme.paneInset).padding(.top, 14)
                if model.sidebar == "moments" { momentsList }
                else { AskHistoryPane(model: model, state: model.ask) }
            } else {
                conversation
            }
            if AppProfile.privateSetup && askBox {
                AskBar(model: model, state: model.ask)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onStage()
    }

    /// A live reply replaces its own row. Never render transient private text as saved history.
    private var conversation: some View {
        let hint = model.liveHint
        let liveID = hint?.questionID ?? model.session.questions.last { question in
            question.segmentID == hint?.segmentID && question.text == hint?.text
        }?.id
        let showLive = hint != nil && (hint?.requiresPrivateDisplay == true || hint?.draft != nil ||
            liveID.flatMap { model.answers[$0] }?.isReady != true)
        let questions = model.session.questions.reversed().filter { !showLive || $0.id != liveID }
        let unread = quietMode ? [] : model.unreadAnswers
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id("latest")
                    if let notice = model.assistantNotice {
                        Label(notice, systemImage: "wifi.exclamationmark").font(.caption).foregroundStyle(Theme.soft)
                            .fixedSize(horizontal: false, vertical: true).padding(.top, 16)
                    }
                    if showLive, let hint {
                        LiveAnswerView(model: model, hint: hint).id(hint.id)
                            .padding(.vertical, 22).id(liveID ?? hint.id)
                        if !model.isDemo, hint.canCheckWithJev, let connection = UUID(uuidString: jevConnection) {
                            Button("Check with Jev…") {
                                jevReview = JevReview(meeting: model.session.id, connection: connection,
                                                      question: hint.text, typedNotes: model.meetingNotes)
                            }
                            .help("Review the question and select text before sending it to TypeSafe.")
                            .buttonStyle(.jump).padding(.bottom, 16)
                        }
                        if !questions.isEmpty { Hairline() }
                    } else if questions.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Questions will appear here").font(.system(size: 16, weight: .medium))
                            Text("When someone asks a question, you’ll see a suggested reply below it.")
                                .font(.system(size: 14)).lineSpacing(3).foregroundStyle(Theme.soft)
                        }.padding(.vertical, 24)
                    }
                    ForEach(questions) { question in
                        questionRow(question, latest: !showLive && question.id == questions.first?.id,
                                    unread: unread.contains(question.id))
                            .id(question.id)
                        if question.id != questions.last?.id { Hairline() }
                    }
                    if !quietMode, let suggestion = model.displayedFollowUp {
                        Hairline()
                        VStack(alignment: .leading, spacing: 7) {
                            Text("Suggested follow-up").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.soft)
                            Text(suggestion.text).font(.system(size: 15)).lineSpacing(3).textSelection(.enabled)
                        }.padding(.vertical, 18)
                            .onAppear { model.assistantUpdates.markRead(itemID: suggestion.id, kind: .followUp) }
                            .id("follow-up")
                    }
                }.padding(.horizontal, Theme.paneInset)
            }
            .onChange(of: model.session.id) {
                expandedAnswerID = nil
                proxy.scrollTo("latest", anchor: .top)
            }
            .onChange(of: model.session.questions.last?.id) {
                if expandedAnswerID == nil { proxy.scrollTo("latest", anchor: .top) }
            }
            .onChange(of: hint?.id) {
                if showLive && (expandedAnswerID == nil || hint?.requested == true) {
                    proxy.scrollTo("latest", anchor: .top)
                }
            }
            .onChange(of: model.assistantNavigationID) {
                if let id = model.selectedQuestion {
                    expandedAnswerID = nil
                    proxy.scrollTo(id, anchor: .top)
                } else if hint?.requested == true {
                    proxy.scrollTo("latest", anchor: .top)
                } else { proxy.scrollTo("follow-up") }
            }
        }
    }

    private func questionRow(_ question: MeetingQuestion, latest: Bool, unread: Bool) -> some View {
        let answer = model.answers[question.id]
        let expanded = expandedAnswerID == question.id
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    model.documentTab = "transcript"
                    model.selectedSegment = question.segmentID
                } label: {
                    HStack(spacing: 6) {
                        if model.session.speaker(for: question) == .you { Text("You") }
                        Text(question.timestamp, style: .time).monospacedDigit()
                        Image(systemName: "arrow.up.left").font(.system(size: 10))
                    }
                }.buttonStyle(.plain).foregroundStyle(Theme.soft).help("Show in transcript")
                if unread {
                    Button("New") { model.markAnswerRead(question.id) }.buttonStyle(.jump).help("Mark as read")
                }
                Spacer()
                if model.activeQuestion == question.id {
                    Text(model.answerStatus[question.id] ?? "Answering…").foregroundStyle(Theme.soft)
                } else if answer?.isReady != true && !model.isDemo {
                    Button(answer == nil ? "Answer" : "Try again") { model.answerQuestion(question) }
                        .buttonStyle(.jump).disabled(!model.isLoaded)
                } else if let answer, answer.isReady && copyButtons {
                    copyButton(answer.answer)
                }
            }.font(.system(size: 12))
            if latest {
                MarkedQuestion(text: question.text)
            } else {
                Text(question.text).font(.system(size: 14, weight: .semibold)).lineSpacing(3).textSelection(.enabled)
            }
            if let answer, answer.isReady {
                if latest { SpokenText(answer.answer, compact: true) }
                else {
                    Text(answer.answer).font(.system(size: 15)).lineSpacing(3).textSelection(.enabled)
                        .foregroundStyle(Theme.soft)
                }
                if !answer.sources.isEmpty {
                    Button(expanded ? "Hide sources" : "Sources") {
                        expandedAnswerID = expanded ? nil : question.id
                        if unread { model.markAnswerRead(question.id) }
                    }.buttonStyle(.jump).font(.system(size: 12))
                }
                if expanded {
                    ForEach(answer.sources) { source in
                        if let url = URL(string: source.url), ["https", "file", "livetranscript"].contains(url.scheme ?? "") {
                            Button {
                                if url.scheme == "livetranscript", url.host == "notes" { model.documentTab = "notes" }
                                else if url.scheme == "livetranscript" { model.documentTab = "transcript"; model.selectedSegment = question.segmentID }
                                else { NSWorkspace.shared.open(url) }
                            } label: {
                                Label(source.title, systemImage: source.kind == "Web" ? "globe" : "doc.text").font(.system(size: 12)).lineLimit(3)
                            }.buttonStyle(.jump)
                        }
                    }
                }
            } else if let answer, model.activeQuestion != question.id {
                Text(answer.needsContext ? "I couldn’t find an answer in the available sources." : answer.displayStatus)
                    .font(.system(size: 14)).foregroundStyle(Theme.soft)
            } else if question.resolved {
                Text("Answered in the meeting").font(.system(size: 13)).foregroundStyle(Theme.soft)
            }
        }.padding(.vertical, 18).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func copyButton(_ text: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        } label: { Image(systemName: "doc.on.doc") }
            .buttonStyle(.smallIcon)
            .help("Copy answer").accessibilityLabel("Copy answer")
    }

    private struct MarkerEntry: Identifiable {
        var id: String
        var order: Int
        var segment: Segment
        var moment: Moment?
        var bookmark: Bookmark?
    }
    private var momentsList: some View {
        let session = model.session
        var entries: [MarkerEntry] = session.moments.compactMap { moment in
            session.index(ofSegment: moment.segmentID).map {
                MarkerEntry(id: moment.id, order: $0 * 2, segment: session.segments[$0], moment: moment)
            }
        }
        if bookmarksEnabled {
            entries += session.bookmarks.compactMap { mark in
                session.resolvedSegmentID(for: mark).flatMap { session.index(ofSegment: $0) }.map {
                    MarkerEntry(id: mark.id.uuidString, order: $0 * 2 + 1, segment: session.segments[$0], bookmark: mark)
                }
            }
        }
        entries.sort { $0.order < $1.order }
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Moments").font(.system(size: 15, weight: .semibold)).padding(.bottom, 8)
                if entries.isEmpty {
                    Text(bookmarksEnabled ? "Decisions, commitments and topic changes appear as the conversation develops. Press Command-B to bookmark a moment."
                                          : "Decisions, commitments and topic changes appear as the conversation develops.")
                        .font(.system(size: 14)).lineSpacing(4).foregroundStyle(Theme.soft)
                }
                ForEach(entries) { entry in
                    Button { model.documentTab = "transcript"; model.selectedSegment = entry.segment.id } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                if let moment = entry.moment {
                                    Text(moment.kind.title)
                                        .help(showConfidence ? moment.confidenceDescription : moment.kind.title)
                                } else {
                                    Text("Bookmark")
                                }
                                Spacer()
                                Text(entry.segment.timestamp, style: .time).font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.faint)
                            }.font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
                            Text(entry.segment.text).font(.system(size: 14)).lineSpacing(3).lineLimit(4).multilineTextAlignment(.leading)
                        }.padding(.vertical, 13).frame(maxWidth: .infinity, alignment: .leading)
                            .overlay(alignment: .bottom) { if entry.id != entries.last?.id { Hairline() } }
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .contextMenu {
                            if let bookmark = entry.bookmark {
                                Button("Remove Bookmark") { model.removeBookmark(bookmark.id) }
                            }
                        }
                }
            }.padding(.horizontal, Theme.paneInset).padding(.vertical, 18)
        }
    }

}

/// The main recording control, in the meeting header.
struct StartMeetingButton: View {
    @ObservedObject var model: TranscriptModel
    var body: some View {
        button.buttonStyle(ActionButtonStyle(role: model.recording || model.starting ? .stop : .primary, large: true))
    }
    private var idleTitle: String { model.isDemo || model.session.segments.isEmpty ? "Start meeting" : "Resume meeting" }
    private var button: some View {
        Button { Task { await model.toggleRecording() } } label: {
            HStack(spacing: 9) {
                if model.starting {
                    ProgressView().controlSize(.small)
                    Text("Cancel")
                } else if model.recording {
                    Image(systemName: "stop.fill").font(.system(size: 12))
                    Text("Stop")
                } else {
                    Text(idleTitle)
                    Text("⌘R").fontWeight(.regular).opacity(0.75).accessibilityHidden(true)
                }
            }
        }
        .disabled(!model.isLoaded)
        .help(model.starting ? "Cancel recording (Command-R)" : model.recording ? "Stop recording (Command-R)"
              : idleTitle == "Start meeting" ? "Start recording this meeting (Command-R)"
              : "Keep recording into this meeting's transcript (Command-R)")
    }
}

struct PlaybackNotice: View {
    let status: PlaybackMonitor.Status
    let compact: Bool
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
            VStack(alignment: .leading, spacing: 3) {
                Text(status == .reconnecting ? "Reconnecting Mac audio…" :
                     status == .noBuffers ? "Mac audio stopped arriving" : "No sound from Mac audio").fontWeight(.semibold)
                if !compact && status != .reconnecting {
                    Text("If you hear the caller, check the call’s speaker output and retry. Auto-answer needs their audio.")
                        .font(.system(size: 12)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if status != .reconnecting {
                Button(compact ? "Retry" : "Retry Mac audio", action: retry)
                    .buttonStyle(ActionButtonStyle(role: .quiet)).fixedSize()
                    .help("Reconnect Mac audio without stopping the meeting")
            }
        }
        .font(.system(size: compact ? 12 : 13))
        .padding(.horizontal, compact ? 14 : Theme.pageInset).padding(.vertical, compact ? 8 : 12)
        .background(Theme.warning.opacity(0.1))
    }
}

/// What a tab will hold, before it holds anything.
struct EmptyPane: View {
    let title: String
    let message: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 15, weight: .semibold)).tracking(-0.15)
            Text(message).font(.system(size: 14)).lineSpacing(4).foregroundStyle(Theme.soft)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
