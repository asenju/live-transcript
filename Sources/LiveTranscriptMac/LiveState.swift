import Foundation

/// Fast-changing recording values. Kept out of TranscriptModel so input levels (10 a second)
/// and partial speech redraw only the small views that show them, not the whole window.
@MainActor final class LiveAudioState: ObservableObject {
    @Published var interim = ""
    @Published var microphoneLevel = 0.0
    @Published var playbackLevel = 0.0
}

/// Save health, observed only by the save indicator and Settings.
@MainActor final class SaveStatus: ObservableObject {
    @Published private(set) var lastSaved: Date?
    @Published private(set) var failure: String?
    /// Shown briefly after a failed save recovers.
    @Published private(set) var recovered = false
    private var recoveryReset: Task<Void, Never>?

    func succeeded(at date: Date) {
        lastSaved = date
        guard failure != nil else { return }
        failure = nil
        recovered = true
        recoveryReset?.cancel()
        recoveryReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.recovered = false
        }
    }
    func failed(_ message: String) {
        if failure != message { failure = message }
        recovered = false
    }
}
