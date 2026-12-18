import Foundation

/// Exponential backoff for automatic retries: base, 2×base, 4×base … capped at `maximum`.
public struct RetryBackoff: Equatable, Sendable {
    public let base: TimeInterval
    public let maximum: TimeInterval
    public private(set) var failures = 0
    public init(base: TimeInterval = 2, maximum: TimeInterval = 60) {
        self.base = base; self.maximum = maximum
    }
    public mutating func failed() -> TimeInterval {
        failures += 1
        return min(maximum, base * pow(2, Double(min(failures - 1, 30))))
    }
    public mutating func succeeded() { failures = 0 }
}

/// Coalesces frequent changes into at most one save per interval.
/// The first change after a quiet period saves promptly; later changes wait for the interval.
public struct SaveCoalescingPolicy: Equatable, Sendable {
    public var interval: TimeInterval
    public private(set) var lastSave: Date?
    public private(set) var isScheduled = false
    public init(interval: TimeInterval = 1.5) { self.interval = max(0.2, interval) }
    /// Returns the delay for a new save, or nil when a save is already scheduled.
    public mutating func changeRequested(at now: Date) -> TimeInterval? {
        guard !isScheduled else { return nil }
        isScheduled = true
        guard let lastSave else { return 0 }
        return max(0, interval - now.timeIntervalSince(lastSave))
    }
    /// Call when a scheduled save runs or an immediate flush replaces it.
    public mutating func saved(at now: Date) {
        isScheduled = false
        lastSave = now
    }
}

/// Segments waiting for question detection. Nothing is dropped silently: overflow and
/// repeated failures are counted in `skipped` so the app can say so.
public struct AnalysisBacklog: Sendable {
    public let capacity: Int
    public private(set) var items: [Segment] = []
    public private(set) var skipped = 0
    private var attempts: [UUID: Int] = [:]
    public init(capacity: Int = 400) { self.capacity = max(1, capacity) }

    public var isEmpty: Bool { items.isEmpty }
    public var count: Int { items.count }

    public mutating func enqueue(_ segment: Segment) {
        guard !items.contains(where: { $0.id == segment.id }) else { return }
        items.append(segment)
        while items.count > capacity {
            attempts[items.removeFirst().id] = nil
            skipped += 1
        }
    }
    public mutating func popFirst() -> Segment? {
        items.isEmpty ? nil : items.removeFirst()
    }
    /// Puts a failed segment back at the front. Returns false (and counts it skipped) after `maxAttempts`.
    @discardableResult public mutating func retryLater(_ segment: Segment, maxAttempts: Int) -> Bool {
        let tries = (attempts[segment.id] ?? 0) + 1
        guard tries < maxAttempts else {
            attempts[segment.id] = nil
            skipped += 1
            return false
        }
        attempts[segment.id] = tries
        items.insert(segment, at: 0)
        return true
    }
    public mutating func completed(_ id: UUID) { attempts[id] = nil }
    /// Requests in flight at once. A backlog is worked through in parallel; normal speech stays sequential
    /// so each segment sees questions detected in the one before it.
    public func parallelism(maximum: Int = 3) -> Int {
        items.count >= 4 ? max(1, maximum) : 1
    }
    public mutating func removeAll() { items.removeAll(); attempts.removeAll() }
    public mutating func clearSkipped() { skipped = 0 }
}
