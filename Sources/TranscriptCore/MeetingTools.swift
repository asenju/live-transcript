import Foundation

/// Find in transcript: case- and diacritic-insensitive substring search over segment text.
public enum TranscriptSearch {
    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    public static func normalizedQuery(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// IDs of segments containing the query, in transcript order.
    public static func matches(_ query: String, in segments: [Segment]) -> [UUID] {
        let query = normalizedQuery(query)
        guard !query.isEmpty else { return [] }
        return segments.filter { $0.text.range(of: query, options: options) != nil }.map(\.id)
    }
    public static func ranges(of query: String, in text: String) -> [Range<String.Index>] {
        let query = normalizedQuery(query)
        guard !query.isEmpty else { return [] }
        var result: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: query, options: options, range: searchStart..<text.endIndex) {
            result.append(range)
            searchStart = range.isEmpty ? text.index(after: range.lowerBound) : range.upperBound
        }
        return result
    }
    /// Next or previous match index, wrapping at either end. Starts at the first (or last) match.
    public static func step(from index: Int?, count: Int, forward: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let index, (0..<count).contains(index) else { return forward ? 0 : count - 1 }
        return (index + (forward ? 1 : -1) + count) % count
    }
}

/// Short clock strings for the recording bar and meeting header.
public enum MeetingClock {
    /// "4:05" under an hour, "1:02:03" from an hour.
    public static func elapsed(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval.isFinite ? interval : 0))
        let hours = total / 3600, minutes = (total % 3600) / 60, seconds = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds) : String(format: "%d:%02d", minutes, seconds)
    }
    /// Minute-level meeting status relative to a calendar event, or nil when not useful.
    public static func status(start: Date, end: Date, now: Date) -> String? {
        let toStart = start.timeIntervalSince(now), toEnd = end.timeIntervalSince(now)
        if toStart > 0 {
            return toStart <= 15 * 60 ? "Starts in \(minutes(toStart))" : nil
        }
        if toEnd > 0 {
            return "\(minutes(-toStart)) in · \(minutes(toEnd)) left"
        }
        return -toEnd <= 30 * 60 ? "Over by \(minutes(-toEnd))" : nil
    }
    private static func minutes(_ interval: TimeInterval) -> String {
        let value = max(1, Int((interval / 60).rounded(.up)))
        if value < 60 { return "\(value) min" }
        let hours = value / 60, rest = value % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }
}

/// Offers to record once per calendar meeting, shortly after it starts.
public enum MeetingStartOffer {
    public static func event(in meetings: [ScheduledMeeting], now: Date, alreadyOffered: Set<String>,
                             window: TimeInterval = 5 * 60) -> ScheduledMeeting? {
        meetings.filter {
            !alreadyOffered.contains($0.id) && $0.start <= now && now < min($0.end, $0.start.addingTimeInterval(window))
        }.max { $0.start < $1.start }
    }
}

public extension Moment {
    /// Hover text for a marker, e.g. "Decision · 92% confidence".
    var confidenceDescription: String {
        let percent = Int((min(1, max(0, probability.isFinite ? probability : 0)) * 100).rounded())
        return "\(kind.title) · \(percent)% confidence"
    }
}
