import AppKit
import CoreMedia
import Foundation
import OSLog
import ScreenCaptureKit
import TranscriptCore

/// Receives only audio sample buffers. No screen or file recording output is registered.
private final class SystemAudioOutput: NSObject, SCStreamOutput, @unchecked Sendable {
    let onAudio: @Sendable (CMSampleBuffer) -> Void
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "org.livetranscript.mac", category: "MacAudio")
    private var received = 0
    init(onAudio: @escaping @Sendable (CMSampleBuffer) -> Void) { self.onAudio = onAudio }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        received += 1
        if received == 1 || received % 500 == 0 {
            let asbd = CMSampleBufferGetFormatDescription(sampleBuffer)
                .flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
            logger.info("Mac audio buffers=\(self.received, privacy: .public) frames=\(CMSampleBufferGetNumSamples(sampleBuffer), privacy: .public) rate=\(asbd?.mSampleRate ?? 0, privacy: .public) channels=\(asbd?.mChannelsPerFrame ?? 0, privacy: .public) flags=\(asbd?.mFormatFlags ?? 0, privacy: .public)")
        }
        onAudio(sampleBuffer)
    }
}

/// Captures Mac playback, excluding this process. No app selection is required.
@MainActor final class SystemAudioCapture: NSObject, SCStreamDelegate {
    var onError: (SpeechCaptureFailure) -> Void = { _ in }
    var onSourceSelected: ((String) -> Void)?
    private let output: SystemAudioOutput
    private let queue = DispatchQueue(label: "org.livetranscript.mac.meeting-audio")
    private var stream: SCStream?
    private var operation = UUID()

    init(onAudio: @escaping @Sendable (CMSampleBuffer) -> Void) {
        output = SystemAudioOutput(onAudio: onAudio)
        super.init()
    }

    func start() async throws {
        let operation = UUID()
        self.operation = operation
        do {
            // macOS requests capture permission only in response to Record.
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            guard self.operation == operation else { throw CancellationError() }
            // Audio comes from every app, whichever display its windows are on (checked live with two displays).
            guard let display = content.displays.first else {
                throw SpeechCaptureFailure(message: "Mac audio needs an available display. Connect or wake a display, then start recording again.", retryablePlayback: true)
            }
            // Capture all Mac playback; the user opted into this scope.
            let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
            let configuration = SCStreamConfiguration()
            configuration.capturesAudio = true
            configuration.excludesCurrentProcessAudio = true
            configuration.sampleRate = 48_000
            configuration.channelCount = 1
            // A display filter is required, but no screen output is consumed or saved.
            configuration.width = 2
            configuration.height = 2
            configuration.minimumFrameInterval = CMTime(seconds: 1, preferredTimescale: 1)
            configuration.queueDepth = 3
            configuration.showsCursor = false
            let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
            try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: queue)
            // The required display filter still sends a tiny frame each second; taking it here keeps ScreenCaptureKit
            // from logging a dropped-frame error every second. The handler ignores everything but audio.
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: queue)
            self.stream = stream
            try await stream.startCapture()
            guard self.operation == operation else {
                try? await stream.stopCapture()
                throw CancellationError()
            }
            onSourceSelected?("Mac audio · on this Mac")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if self.operation == operation { stop() }
            if let failure = error as? SpeechCaptureFailure { throw failure }
            throw Self.failure(for: error)
        }
    }

    func stop() {
        operation = UUID()
        guard let stream else { return }
        self.stream = nil
        try? stream.removeStreamOutput(output, type: .audio)
        try? stream.removeStreamOutput(output, type: .screen)
        Task { @MainActor [stream] in try? await stream.stopCapture() }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor [weak self] in
            guard let self, self.stream === stream else { return }
            self.stop()
            self.onError(Self.failure(for: error))
        }
    }

    private static func failure(for error: Error) -> SpeechCaptureFailure {
        let code = (error as NSError).code
        let message: String
        if code == -3801 {
            message = "Mac audio permission was not granted. Allow Live Transcript in System Settings → Privacy & Security → Screen & System Audio Recording (Screen Recording on older macOS). Reopen the app if macOS requests it, then start recording again. No recording is running."
        } else if code == -3817 {
            message = "macOS stopped Mac audio capture. Your transcript is saved. Start recording again to continue."
        } else {
            message = "Mac audio stopped (\(code)). Check Screen & System Audio Recording permission in System Settings → Privacy & Security, then start recording again. Your transcript is saved."
        }
        return SpeechCaptureFailure(message: message, settings: code == -3801 ? .macAudio : nil,
                                    retryablePlayback: (error as NSError).domain == SCStreamErrorDomain && PlaybackRecovery.transient(code))
    }
}
