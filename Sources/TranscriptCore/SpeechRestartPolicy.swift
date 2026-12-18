import Foundation

/// Silence may end a recognition request; rapid failures back off instead of spinning.
/// Recording keeps retrying; `isStruggling` lets the app show a warning.
public struct SpeechRestartPolicy {
    public private(set) var rapidFailures = 0
    public let maximumDelay: TimeInterval
    public init(maximumDelay: TimeInterval = 15) { self.maximumDelay = maximumDelay }
    public var isStruggling: Bool { rapidFailures >= 3 }
    public mutating func delay(requestDuration: TimeInterval, madeProgress: Bool) -> TimeInterval {
        if madeProgress || requestDuration >= 5 {
            rapidFailures = 0
            return 0.1
        }
        rapidFailures += 1
        return min(maximumDelay, 0.5 * pow(2, Double(min(rapidFailures - 1, 20))))
    }
}

public enum SpeechErrorAction: Equatable, Sendable { case restart, stop }

/// Only errors the user must fix in System Settings stop a recording. Everything else restarts.
public enum SpeechErrorPolicy {
    public static func action(domain: String, code: Int) -> SpeechErrorAction {
        // 102: on-device speech assets are missing. 201: Dictation is turned off.
        if domain == "kLSRErrorDomain" && [102, 201].contains(code) { return .stop }
        return .restart
    }
}

/// Decides when to replace a long-running recognition request.
public struct SpeechRotationTiming: Equatable, Sendable {
    public var restartInterval: TimeInterval
    public init(restartInterval: TimeInterval = 50) { self.restartInterval = restartInterval }
    /// Past this age the request is replaced even mid-sentence; the partial is carried forward.
    public var hardLimit: TimeInterval { min(58, restartInterval + 8) }
    public func shouldRotate(requestAge: TimeInterval, hasPendingSpeech: Bool) -> Bool {
        requestAge >= hardLimit || (requestAge >= restartInterval && !hasPendingSpeech)
    }
    /// Request-relative second from which recent audio is replayed into the next request:
    /// only audio after the last recognized word, and never more than `window` seconds.
    public static func replayStart(lastWordEnd: TimeInterval?, audioDuration: TimeInterval,
                                   heardSpeech: Bool, window: TimeInterval = 1) -> TimeInterval {
        let earliest = max(0, audioDuration - window)
        guard heardSpeech else { return earliest }
        // Without word timings the overlap is unknown; replaying could duplicate words.
        guard let lastWordEnd, lastWordEnd.isFinite, lastWordEnd > 0 else { return audioDuration }
        return min(audioDuration, max(earliest, lastWordEnd))
    }
}
