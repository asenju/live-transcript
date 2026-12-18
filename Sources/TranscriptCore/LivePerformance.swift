import Foundation

/// Recover a running playback stream only on known ScreenCaptureKit transport errors.
/// User stop (-3817), denial (-3801), and unknown failures never schedule a restart.
public struct PlaybackRecovery {
    private var attempts = 0
    private var resumedAt: TimeInterval?
    public init() {}
    public static func transient(_ code: Int) -> Bool {
        [-3802, -3804, -3805, -3811, -3814, -3815, -3818, -3821].contains(code)
    }
    public mutating func resumed(at now: TimeInterval) { resumedAt = now }
    public mutating func retry(afterErrorAt now: TimeInterval) -> Int? {
        if let resumedAt, now - resumedAt >= 30 { attempts = 0 }
        resumedAt = nil
        guard attempts < 4 else { return nil }
        defer { attempts += 1 }
        return 1 << attempts
    }
}

/// Warn only during sustained audible playback without new recognition results.
/// Conversation pauses and short sound effects do not indicate a failed input.
public struct PlaybackProgress {
    private var first: TimeInterval?
    private var last: TimeInterval?
    public init() {}
    public mutating func observe(audible: Bool, at now: TimeInterval) -> Bool {
        if let last, now - last > 1.5 { first = nil }
        if audible {
            if first == nil { first = now }
            last = now
        }
        return first.map { now - $0 >= 12 } ?? false
    }
}

/// A valid stream can deliver thousands of all-zero buffers without an error.
/// Use the mixer's timestamps, so speech between two UI meter ticks still counts.
public struct PlaybackMonitor {
    public enum Status: Equatable, Sendable { case silent, noBuffers, reconnecting }
    private var started: TimeInterval
    private var lastTick: TimeInterval
    private var microphoneActivity: TimeInterval = 0
    private var heardSound = false
    private var retried = false
    public private(set) var status: Status?

    public init(start: TimeInterval) {
        started = start
        lastTick = start
    }

    // A sound before a device change says nothing about the new route.
    // This never replenishes the automatic retry budget.
    public mutating func deviceChanged(at now: TimeInterval) {
        guard status == nil else { return }
        started = now
        lastTick = now
        microphoneActivity = 0
        heardSound = false
    }

    public mutating func reconnect(at now: TimeInterval) {
        retried = true
        status = .reconnecting
        started = now
        lastTick = now
        microphoneActivity = 0
    }

    /// Returns true only for the single automatic retry budgeted per recording.
    /// A monologue after normal playback can show a reminder but never cuts a working stream.
    public mutating func observe(at now: TimeInterval, lastBuffer: TimeInterval?, lastSound: TimeInterval?,
                                 microphoneActive: Bool) -> Bool {
        guard now >= lastTick else { return false }
        let elapsed = min(0.2, now - lastTick)
        lastTick = now
        if let lastSound, lastSound >= started, now - lastSound < 1 {
            heardSound = true
            microphoneActivity = 0
            status = nil
            return false
        }
        if microphoneActive { microphoneActivity += elapsed }
        let absent = now - max(started, lastBuffer ?? started) >= 8
        let quiet = now - max(started, lastSound ?? started)
        if status == .reconnecting, now - started < 5 { return false }
        let talking = microphoneActivity >= 1.5
        let waitingForFirstSound = !heardSound && (quiet >= 45 || (quiet >= 15 && talking))
        if absent {
            status = .noBuffers
        } else if status != nil || waitingForFirstSound || (quiet >= 60 && talking) {
            status = .silent
        } else {
            return false
        }
        guard !retried, absent || (!heardSound && talking) else { return false }
        reconnect(at: now)
        return true
    }
}

/// Saved with the meeting. Never includes audio, text, wall times, or identifying metadata.
public struct MeetingPerformance: Codable, Sendable {
    public private(set) var detected = 0
    public private(set) var partial = 0
    public private(set) var complete = 0
    public private(set) var interruptions = 0
    public private(set) var recoveries = 0
    // Optional so meetings saved before signal monitoring still decode.
    public private(set) var signalWarnings: Int?
    public private(set) var signalReturns: Int?
    public mutating func signalChanged(restored: Bool) {
        if restored { signalReturns = (signalReturns ?? 0) + 1 }
        else { signalWarnings = (signalWarnings ?? 0) + 1 }
    }
    public private(set) var delaysMS: [Int] = []
    public init() {}
    public mutating func interrupted() { interruptions += 1 }
    public mutating func recovered() { recoveries += 1 }
    public mutating func question() { detected += 1 }
    public mutating func ready(partial: Bool, delayMS: Int?) {
        if partial { self.partial += 1; return }
        complete += 1
        guard let delayMS else { return }
        if delaysMS.count >= 512 { delaysMS.removeFirst() }
        delaysMS.append(delayMS)
    }
    public var underSecond: Int { delaysMS.filter { $0 < 1000 }.count }
    public func percentile(_ fraction: Double) -> Int? {
        guard !delaysMS.isEmpty else { return nil }
        let rank = (min(1, max(0, fraction)) * Double(delaysMS.count)).rounded(.up)
        return delaysMS.sorted()[max(0, Int(rank) - 1)]
    }
}

/// Pending clocks are deliberately not encoded. A late cloud result cannot count a second time.
public struct AnswerClock {
    private struct Start {
        let segment: UUID
        let signal: TimeInterval?
    }
    private var pending = [Start]()
    public init() {}
    public mutating func begin(_ id: UUID, signal: TimeInterval?, now: TimeInterval) {
        if pending.count >= 32 { pending.removeFirst() }
        let recent = signal.flatMap { (0...8).contains(now - $0) ? $0 : nil }
        pending.append(Start(segment: id, signal: recent))
    }
    @discardableResult public mutating func finish(_ id: UUID, readyAt: TimeInterval, partial: Bool,
                                                  into stats: inout MeetingPerformance) -> Bool {
        guard let index = pending.firstIndex(where: { $0.segment == id }) else { return false }
        let signal = pending.remove(at: index).signal
        // A matching interim response may already be visible when the speaker finishes.
        let delay = signal.map { Int((max(0, readyAt - $0) * 1000).rounded()) }
        stats.ready(partial: partial, delayMS: delay)
        return true
    }
}
