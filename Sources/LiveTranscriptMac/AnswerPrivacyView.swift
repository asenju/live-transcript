import AppKit
import SwiftUI
import TranscriptCore

extension TranscriptModel.LiveHint {
    var requiresPrivateDisplay: Bool {
        AnswerPrivacy.requiresReveal(personal: personal != nil, match: match?.source, evidence: evidence,
                                     local: localEvidence?.sources ?? [], pending: pendingDecision?.sources ?? [])
    }
}

extension View {
    /// Do not rely on screen capture detection. Revoke the reveal instead of restoring it on wake.
    func hidePrivateContent(perform hide: @escaping () -> Void) -> some View {
        let workspace = NSWorkspace.shared.notificationCenter
        return self
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in hide() }
            .onReceive(workspace.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in hide() }
            .onReceive(workspace.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in hide() }
            .onReceive(workspace.publisher(for: NSWorkspace.willSleepNotification)) { _ in hide() }
            .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.apple.screenIsLocked"))) { _ in hide() }
            .onDisappear(perform: hide)
    }

    func privateSheet() -> some View { modifier(PrivateSheet()) }
}

/// Keep unsaved edits alive behind a curtain. Each nested sheet is a separate window.
private struct PrivateSheet: ViewModifier {
    @State private var concealed = false
    @Environment(\.dismiss) private var dismiss
    func body(content: Content) -> some View {
        content
            .privacySensitive()
            .opacity(concealed ? 0 : 1)
            .disabled(concealed)
            .accessibilityHidden(concealed)
            .background(PrivateWindow())
            .overlay {
                if concealed {
                    VStack(spacing: 12) {
                        Label("Private content hidden", systemImage: "lock")
                        Text("Stop screen sharing before showing this window.")
                        HStack {
                            Button("Close") { dismiss() }
                            Button("Show window") { if NSApp.isActive { concealed = false } }
                        }
                    }.padding()
                }
            }
            .hidePrivateContent { concealed = true }
            .transaction { $0.animation = nil }
    }
}

private struct PrivateWindow: NSViewRepresentable {
    final class WindowView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.sharingType = .none // Best effort only. Modern capture can ignore this.
        }
    }
    func makeNSView(context: Context) -> WindowView { WindowView() }
    func updateNSView(_ view: WindowView, context: Context) {}
}
