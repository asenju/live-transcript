import AppKit
import Combine
import SwiftUI
import TranscriptCore

/// The floating overlay (formerly the mini window): translucent, always on top, on every Space and over
/// full-screen meeting apps, draggable, remembers its place, collapses to one line, and requests exclusion from
/// screen sharing when that switch is on. Also owns the global shortcuts.
@MainActor final class MiniWindowController: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private weak var model: TranscriptModel?
    private let hotKeys = GlobalHotKeys()
    private var observers: Set<AnyCancellable> = []
    /// Shown by a global shortcut until it is hidden again.
    private var revealed = false
    /// Hidden by you during this recording; it comes back with the next recording.
    private var suppressed = false
    /// Shortcuts last asked for, so a shortcut macOS refused is not retried on every settings write.
    private var requestedHotKeys: Set<GlobalHotKeys.Action>?
    private static let frameName = "LiveTranscriptMiniWindow"
    private static let expandedHeightKey = "overlay.expandedHeight"
    private static let collapsedHeight: CGFloat = 28

    func attach(_ model: TranscriptModel) {
        self.model = model
        hotKeys.onAction = { [weak self] action in self?.handle(action) }
        model.$recording.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] recording in
            if recording { self?.suppressed = false }
            self?.refresh()
        }.store(in: &observers)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &observers)
        // The recording overlay is for other apps; inside Live Transcript the main window already shows it all.
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification))
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.refresh() }.store(in: &observers)
        model.overlay.$collapsed.dropFirst().removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applyCollapsed(animated: true) }.store(in: &observers)
        refresh()
    }

    /// The main window closed or the app is quitting: hide and release the global shortcuts.
    func close() {
        observers.removeAll()
        hotKeys.unregisterAll()
        requestedHotKeys = []
        hide()
    }

    /// The "Floating overlay" switch changed.
    func setVisible(_ visible: Bool, model: TranscriptModel) {
        if self.model == nil { attach(model) }
        if !visible {
            revealed = false
            if model.recording { suppressed = true }
        } else { suppressed = false }
        refresh()
    }

    func toggle() {
        if panel?.isVisible == true {
            revealed = false
            if model?.recording == true { suppressed = true }
            UserDefaults.standard.set(false, forKey: PreferenceKey.miniWindow)
        } else {
            suppressed = false
            UserDefaults.standard.set(true, forKey: PreferenceKey.miniWindow)
        }
        refresh()
    }

    private func handle(_ action: GlobalHotKeys.Action) {
        guard let model else { return }
        switch action {
        case .whatToSay: reveal(); model.whatShouldISay()
        case .toggleOverlay: toggle()
        }
    }

    private func reveal() {
        if panel?.isVisible != true { revealed = true; suppressed = false; refresh() }
        if model?.overlay.collapsed == true { model?.overlay.collapsed = false }
    }

    private var shouldShow: Bool {
        guard let model else { return false }
        let defaults = UserDefaults.standard
        return defaults.bool(forKey: PreferenceKey.miniWindow) || revealed
            || (defaults.bool(forKey: PreferenceKey.overlayWhileRecording) && model.recording && !suppressed && !NSApp.isActive)
    }

    /// Idempotent: runs on every settings change and on recording start and stop.
    func refresh() {
        guard let model else { return }
        // Global shortcuts take the key combination away from every other app, so they are held only
        // while recording or while the overlay is showing, not all day.
        let wanted = (model.recording || shouldShow) ? GlobalHotKeys.enabledActions() : []
        if wanted != requestedHotKeys {
            hotKeys.update(enabled: wanted)
            requestedHotKeys = wanted
        }
        let missing = GlobalHotKeys.Action.allCases.filter { hotKeys.unavailable.contains($0) }.map(\.title)
        if model.overlay.unavailableHotKeys != missing { model.overlay.unavailableHotKeys = missing }
        if shouldShow { show(model) } else { hide() }
        applyAppearance()
    }

    private func show(_ model: TranscriptModel) {
        if let panel {
            if !panel.isVisible { panel.orderFrontRegardless() }
            return
        }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 300),
                            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .utilityWindow, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.title = "Live Transcript"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        let material = NSVisualEffectView()
        material.material = .popover
        material.blendingMode = .behindWindow
        material.state = .active
        let hosting = NSHostingView(rootView: OverlayView(model: model, overlay: model.overlay))
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = false
        material.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: material.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: material.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: material.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: material.bottomAnchor)
        ])
        panel.contentView = material
        panel.delegate = self
        if !panel.setFrameUsingName(Self.frameName), let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.maxX - 360, y: screen.maxY - 320))
        }
        panel.setFrameAutosaveName(Self.frameName)
        self.panel = panel
        applyAppearance()
        applyCollapsed(animated: false)
        panel.orderFrontRegardless()
    }

    private func hide() {
        guard let panel else { return }
        panel.delegate = nil
        panel.close()
        self.panel = nil
    }

    /// Opacity and screen-sharing visibility. `sharingType = .none` is best effort: some capture paths ignore it.
    private func applyAppearance() {
        guard let panel else { return }
        let defaults = UserDefaults.standard
        let opacity = Preferences.clamped((defaults.object(forKey: PreferenceKey.overlayOpacity) as? Double) ?? Preferences.defaultOverlayOpacity,
                                          to: Preferences.overlayOpacityRange, fallback: Preferences.defaultOverlayOpacity)
        if abs(panel.alphaValue - opacity) > 0.001 { panel.alphaValue = opacity }
        let sharing: NSWindow.SharingType = defaults.bool(forKey: PreferenceKey.overlayHideFromSharing) ? .none : .readOnly
        guard panel.sharingType != sharing else { return }
        if panel.isVisible, let model {
            // A window keeps the sharing type it was first shown with as far as screen capture is
            // concerned; changing it on a visible window (even after re-ordering it) left the overlay
            // capturable. Rebuild the panel so the new type is set before it appears.
            hide()
            show(model)
        } else {
            panel.sharingType = sharing
        }
    }

    private func applyCollapsed(animated: Bool) {
        guard let panel, let model else { return }
        let defaults = UserDefaults.standard
        var frame = panel.frame
        let top = frame.maxY
        if model.overlay.collapsed {
            if frame.height > Self.collapsedHeight + 40 { defaults.set(Double(frame.height), forKey: Self.expandedHeightKey) }
            panel.minSize = NSSize(width: 240, height: Self.collapsedHeight)
            frame.size.height = Self.collapsedHeight
        } else {
            panel.minSize = NSSize(width: 240, height: 160)
            let saved = CGFloat((defaults.object(forKey: Self.expandedHeightKey) as? Double) ?? 300)
            if frame.height < 160 { frame.size.height = max(180, saved) }
        }
        frame.origin.y = top - frame.height
        guard frame != panel.frame else { return }
        panel.setFrame(frame, display: true, animate: animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func windowWillClose(_ notification: Notification) {
        panel = nil
        revealed = false
        if model?.recording == true { suppressed = true }
        UserDefaults.standard.set(false, forKey: PreferenceKey.miniWindow)
    }
}

/// The overlay's content: a short feed, newest first, and "What should I say?".
struct OverlayView: View {
    @ObservedObject var model: TranscriptModel
    @ObservedObject var overlay: OverlayState
    @AppStorage(PreferenceKey.overlayProactive) private var proactive = true
    @AppStorage(PreferenceKey.overlayFollowUps) private var showFollowUps = true
    @AppStorage(PreferenceKey.quietMode) private var quietMode = false
    @AppStorage(PreferenceKey.answerCopyButtons) private var copyButtons = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hint: TranscriptModel.LiveHint? {
        guard let hint = model.liveHint, !hint.requiresPrivateDisplay, proactive || hint.requested else { return nil }
        return hint
    }

    private var entries: [OverlayFeedEntry] {
        var all: [OverlayFeedEntry] = []
        if hint == nil, model.liveHint?.requiresPrivateDisplay != true, let question = model.currentQuestion {
            all.append(OverlayFeedEntry(id: "q:" + question.id.uuidString, kind: .answer, date: question.timestamp, requested: false))
        }
        if let followUp = model.displayedFollowUp {
            all.append(OverlayFeedEntry(id: "f:" + followUp.id, kind: .followUp, date: followUp.createdAt ?? .distantPast, requested: false))
        }
        if let say = overlay.sayNext {
            all.append(OverlayFeedEntry(id: "s:", kind: .sayNext, date: say.createdAt, requested: true))
        }
        return OverlayFeed.arrange(all, proactive: proactive, showLookups: false, showFollowUps: showFollowUps, quiet: quietMode)
    }

    var body: some View {
        let feed = entries
        VStack(alignment: .leading, spacing: 0) {
            header(feed)
            if !overlay.collapsed {
                if model.recording, !model.playbackUnavailable, let status = model.playbackStatus {
                    PlaybackNotice(status: status, compact: true, retry: model.retryMacAudio)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if let hint {
                            LiveAnswerView(model: model, hint: hint, compact: true)
                                .padding(.top, 6).padding(.bottom, 16)
                            if !feed.isEmpty || overlay.saying { Hairline() }
                        }
                        if overlay.saying {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.mini)
                                Text("Drafting something you could say…").font(.system(size: 12)).foregroundStyle(Theme.soft)
                            }.padding(.vertical, 12)
                            Hairline()
                        }
                        if feed.isEmpty && hint == nil { emptyState } else {
                            ForEach(feed, id: \.id) { entry in
                                row(entry).padding(.vertical, 12)
                                if entry.id != feed.last?.id { Hairline() }
                            }
                        }
                    }.padding(.horizontal, 16)
                    .animation(quietMode || reduceMotion ? nil : .easeOut(duration: 0.2), value: feed.map(\.id))
                }
                Hairline()
                HStack(spacing: 8) {
                    Button("Answer now") { model.answerNow() }
                        .buttonStyle(ActionButtonStyle(role: .tinted)).fixedSize()
                        .help("Answer the latest question")
                    Button("What should I say?") { model.whatShouldISay() }
                        .buttonStyle(ActionButtonStyle(role: .quiet))
                        .disabled(overlay.saying || (!model.isDemo && model.session.segments.isEmpty))
                        .help("Draft a short reply from the conversation and your notes (Option-Command-K)")
                    Spacer(minLength: 0)
                }.padding(.horizontal, 10).padding(.vertical, 10)
            }
        }
        .frame(minWidth: 240, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(Theme.ink).tint(Theme.accent)
        // The prompter, floating. Nearly opaque, so text stays readable over any app.
        .background(Theme.stage.opacity(0.94))
        .environment(\.colorScheme, .dark)
        // The title shares the first line with the close button.
        .ignoresSafeArea(.container, edges: .top)
    }

    /// Matches the main window: the example has its own title.
    private var headerTitle: String { model.isDemo ? "A conversation, in focus" : model.displayTitle }

    private var collapsedAnswer: String? {
        if let id = hint?.questionID, let answer = model.answers[id], answer.isReady { return answer.answer }
        return hint?.match?.source.text ?? hint?.text
    }

    private func header(_ feed: [OverlayFeedEntry]) -> some View {
        HStack(spacing: 6) {
            if model.recording { Circle().fill(Theme.recording).frame(width: 7, height: 7).accessibilityLabel("Recording") }
            Text(overlay.collapsed ? (collapsedAnswer ?? feed.first.map(oneLine) ?? headerTitle) : headerTitle)
                .lineLimit(1).truncationMode(.tail)
                .font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 4)
            Button { overlay.collapsed.toggle() } label: {
                Image(systemName: overlay.collapsed ? "chevron.down" : "chevron.up")
            }.buttonStyle(.smallIcon)
                .help(overlay.collapsed ? "Expand" : "Collapse to one line")
                .accessibilityLabel(overlay.collapsed ? "Expand overlay" : "Collapse overlay")
        }
        .padding(.leading, 32).padding(.trailing, 10).frame(height: 26).padding(.bottom, overlay.collapsed ? 2 : 6)
    }

    private func oneLine(_ entry: OverlayFeedEntry) -> String {
        switch entry.kind {
        case .sayNext: return overlay.sayNext.map { $0.text.isEmpty ? ($0.note ?? "") : "Say: " + $0.text } ?? ""
        case .answer: return model.currentQuestion?.text ?? ""
        case .followUp: return model.displayedFollowUp.map { "Follow-up: " + $0.text } ?? ""
        case .lookup: return ""
        }
    }

    private var emptyState: some View {
        Text(model.recording ? "Listening for a question…" : "Questions and answers appear here during a meeting.")
            .font(.system(size: 13)).lineSpacing(3).foregroundStyle(Theme.soft).padding(.vertical, 10)
    }

    @ViewBuilder private func row(_ entry: OverlayFeedEntry) -> some View {
        switch entry.kind {
        case .sayNext:
            if let say = overlay.sayNext {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("You could say").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
                        Spacer()
                        if !say.text.isEmpty && copyButtons { copyButton(say.text) }
                    }
                    if say.text.isEmpty {
                        Text(say.note ?? "Nothing useful to add right now.").font(.system(size: 14)).foregroundStyle(Theme.soft)
                    } else {
                        SpokenText(say.text, compact: true)
                    }
                }
            }
        case .answer:
            if let question = model.currentQuestion {
                VStack(alignment: .leading, spacing: 5) {
                    MarkedQuestion(text: question.text, size: 13)
                    if let answer = model.answers[question.id], answer.isReady {
                        HStack {
                            Text("Suggested answer").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
                            Spacer()
                            if copyButtons { copyButton(answer.answer) }
                        }
                        SpokenText(answer.answer, compact: true)
                    } else {
                        Text(model.activeQuestion == question.id ? (model.answerStatus[question.id] ?? "Finding an answer…") : "Waiting for an answer")
                            .font(.system(size: 12)).foregroundStyle(Theme.soft)
                    }
                }
            }
        case .lookup: EmptyView()
        case .followUp:
            if let followUp = model.displayedFollowUp {
                VStack(alignment: .leading, spacing: 4) {
                    Text("A follow-up to consider").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
                    Text(followUp.text).font(.system(size: 14)).lineLimit(4).textSelection(.enabled)
                }
            }
        }
    }

    private func copyButton(_ text: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        } label: { Image(systemName: "doc.on.doc") }
            .buttonStyle(.smallIcon).help("Copy").accessibilityLabel("Copy")
    }
}
