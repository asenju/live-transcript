import AppKit
import CryptoKit
import UserNotifications
import TranscriptCore

@MainActor final class AnswerNotifications: NSObject, UNUserNotificationCenterDelegate {
    var onOpen: ((String, AssistantUpdateKind, UUID) -> Void)?
    private let center = UNUserNotificationCenter.current()
    private var generation = UUID()
    private var latest: [AssistantUpdateKind: (itemID: String, sessionID: UUID)] = [:]

    override init() {
        super.init()
        center.delegate = self
    }
    func requestPermission() async -> String? {
        do {
            let granted = try await center.requestAuthorization(options: [.alert])
            return granted ? nil : "Banners are off in macOS. The assistant still shows new-item badges."
        } catch { return "macOS banners are unavailable. The assistant still shows new-item badges." }
    }
    func ready(itemID: String, kind: AssistantUpdateKind, sessionID: UUID) {
        // The visible app uses its persistent badges. Background updates are grouped by kind.
        // The notification center persists userInfo, including on the lock screen.
        // Accept only opaque identifiers. Follow-up IDs may contain source text.
        guard kind != .lookup, !NSApp.isActive, kind == .followUp || UUID(uuidString: itemID) != nil else { return }
        latest[kind] = (itemID, sessionID)
        let revision = generation
        Task {
            let settings = await center.notificationSettings()
            guard revision == generation, latest[kind]?.itemID == itemID,
                  latest[kind]?.sessionID == sessionID, !NSApp.isActive else { return }
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                return
            }
            let content = UNMutableNotificationContent()
            switch kind {
            case .answer: content.title = "Answer ready"
            case .followUp: content.title = "Follow-up ready"
            case .lookup: return
            }
            content.body = "Open Live Transcript to view it."
            content.sound = nil
            content.userInfo = ["itemID": kind == .followUp ? Self.token(for: itemID) : itemID,
                                "kind": kind.rawValue, "sessionID": sessionID.uuidString]
            do {
                let identifier = notificationID(kind: kind, sessionID: sessionID, revision: revision)
                try await center.add(UNNotificationRequest(identifier: identifier, content: content,
                    trigger: UNTimeIntervalNotificationTrigger(timeInterval: 2, repeats: false)))
                if revision != generation || latest[kind]?.itemID != itemID {
                    if revision != generation || latest[kind] == nil {
                        center.removePendingNotificationRequests(withIdentifiers: [identifier])
                        center.removeDeliveredNotifications(withIdentifiers: [identifier])
                    }
                }
            } catch { /* The in-app unread badge remains available. */ }
        }
    }
    static func token(for itemID: String) -> String {
        SHA256.hash(data: Data(itemID.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func remove(_ id: UUID) {
        remove(itemID: id.uuidString, kind: .answer)
        // Also clear notifications delivered by the previous app version.
        center.removePendingNotificationRequests(withIdentifiers: [id.uuidString])
        center.removeDeliveredNotifications(withIdentifiers: [id.uuidString])
    }
    func remove(itemID: String, kind: AssistantUpdateKind) {
        guard let current = latest[kind], current.itemID == itemID else { return }
        latest[kind] = nil
        let identifier = notificationID(kind: kind, sessionID: current.sessionID, revision: generation)
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }
    private func notificationID(kind: AssistantUpdateKind, sessionID: UUID, revision: UUID) -> String {
        "assistant-\(revision.uuidString)-\(sessionID.uuidString)-\(kind.rawValue)"
    }
    func clear() {
        generation = UUID()
        latest.removeAll()
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([])
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if let itemID = (info["itemID"] ?? info["questionID"]) as? String,
           let kind = AssistantUpdateKind(rawValue: info["kind"] as? String ?? "answer"),
           let session = info["sessionID"] as? String, let sessionID = UUID(uuidString: session) {
            Task { @MainActor [weak self] in
                NSApp.activate(ignoringOtherApps: true)
                NSApp.windows.first(where: { $0.title == "Live Transcript" })?.makeKeyAndOrderFront(nil)
                self?.onOpen?(itemID, kind, sessionID)
            }
        }
        completionHandler()
    }
}
