import Foundation

/// One transcript line as sent to the helper, with a short ID such as `s12`.
public struct ExcerptLine: Codable, Equatable, Sendable {
    public var id: String
    public var time: String
    public var speaker: String
    public var text: String
    public init(id: String, time: String, speaker: String, text: String) {
        self.id = id; self.time = time; self.speaker = speaker; self.text = text
    }
    var cost: Int { id.count + time.count + speaker.count + text.count + 8 }
}

/// The transcript within a character budget. IDs are stable: `sN` is always the Nth segment,
/// so a thinned excerpt still cites the right lines.
public struct TranscriptExcerpt: Sendable {
    public private(set) var lines: [ExcerptLine]
    /// Segments left out to fit the budget.
    public private(set) var omitted: Int
    private var map: [String: UUID]

    public static func shortID(_ index: Int) -> String { "s\(index + 1)" }

    public static func make(_ segments: [Segment], characterBudget: Int, priority: Set<UUID> = [],
                            lineLimit: Int = 600, timeZone: TimeZone = .current) -> TranscriptExcerpt {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        func line(_ index: Int, cap: Int?) -> ExcerptLine {
            let segment = segments[index]
            var text = segment.text.replacingOccurrences(of: "\n", with: " ")
            if let cap, text.count > cap { text = String(text.prefix(cap - 1)) + "…" }
            return ExcerptLine(id: shortID(index), time: formatter.string(from: segment.timestamp),
                               speaker: SpeakerSide.from(source: segment.source).shortLabel, text: text)
        }
        let budget = max(0, characterBudget)
        let full = segments.indices.map { line($0, cap: nil) }
        var selected: [Int]
        var built: [ExcerptLine]
        if full.reduce(0, { $0 + $1.cost }) <= budget {
            selected = Array(segments.indices); built = full
        } else {
            let capped = segments.indices.map { line($0, cap: max(40, lineLimit)) }
            if capped.reduce(0, { $0 + $1.cost }) <= budget {
                selected = Array(segments.indices); built = capped
            } else {
                // Keep marked lines first, then spread the rest evenly so the whole meeting is represented.
                let important = segments.indices.filter { priority.contains(segments[$0].id) }
                let others = segments.indices.filter { !priority.contains(segments[$0].id) }
                var chosen: [Int] = []
                var used = 0
                for index in evenlySpaced(important, fitting: budget, cost: { capped[$0].cost }) {
                    chosen.append(index); used += capped[index].cost
                }
                for index in evenlySpaced(others, fitting: budget - used, cost: { capped[$0].cost }) {
                    chosen.append(index); used += capped[index].cost
                }
                selected = chosen.sorted()
                built = selected.map { capped[$0] }
            }
        }
        var excerpt = TranscriptExcerpt(lines: built, omitted: segments.count - selected.count, map: [:])
        for index in selected { excerpt.map[shortID(index)] = segments[index].id }
        return excerpt
    }

    /// Picks indices spread across `indices` whose total cost fits `budget`.
    private static func evenlySpaced(_ indices: [Int], fitting budget: Int, cost: (Int) -> Int) -> [Int] {
        guard !indices.isEmpty, budget > 0 else { return [] }
        let total = indices.reduce(0) { $0 + cost($1) }
        if total <= budget { return indices }
        let average = max(1, Double(total) / Double(indices.count))
        var count = min(indices.count, max(1, Int(Double(budget) / average)))
        while count > 0 {
            let picks = (0..<count).map { indices[min(indices.count - 1, Int((Double($0) + 0.5) * Double(indices.count) / Double(count)))] }
            var seen = Set<Int>()
            let unique = picks.filter { seen.insert($0).inserted }
            if unique.reduce(0, { $0 + cost($1) }) <= budget { return unique }
            count -= max(1, count / 10)
        }
        return []
    }

    public var characterCount: Int { lines.reduce(0) { $0 + $1.cost } }
    public func segmentID(for shortID: String) -> UUID? { map[shortID] }
    /// Known IDs only, in the given order, without repeats.
    public func resolve(_ ids: [String]) -> [UUID] {
        var seen = Set<UUID>()
        return ids.compactMap { map[$0] }.filter { seen.insert($0).inserted }
    }
    public func shortID(for segmentID: UUID) -> String? { map.first { $0.value == segmentID }?.key }
}

public enum TranscriptStats {
    public static func wordCount(_ segments: [Segment]) -> Int {
        segments.reduce(0) { total, segment in
            total + SpeechTranscriptBuffer.wordExpression.numberOfMatches(
                in: segment.text, range: NSRange(segment.text.startIndex..., in: segment.text))
        }
    }
    /// Deterministic text fingerprint (FNV-1a). `hashValue` changes between launches.
    public static func fingerprint(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return String(hash, radix: 16)
    }
}
