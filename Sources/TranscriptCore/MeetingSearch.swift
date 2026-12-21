import Foundation

/// One place a query matched: a title, a line of notes, a write-up bullet, a transcript line or prep.
public struct MeetingSearchHit: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case title, notes, writeUp, transcript, prep
        public var title: String {
            switch self {
            case .title: return "Title"
            case .notes: return "Notes"
            case .writeUp: return "Write-up"
            case .transcript: return "Transcript"
            case .prep: return "Prep"
            }
        }
        var weight: Double {
            switch self {
            case .title: return 4
            case .writeUp: return 2.5
            case .notes: return 2
            case .prep: return 1.5
            case .transcript: return 1
            }
        }
    }
    public var id: String
    public var meetingID: UUID
    public var meetingTitle: String
    public var date: Date
    public var kind: Kind
    public var segmentID: UUID?
    public var snippet: String
    public var score: Double
    public init(id: String, meetingID: UUID, meetingTitle: String, date: Date, kind: Kind, segmentID: UUID?, snippet: String, score: Double) {
        self.id = id; self.meetingID = meetingID; self.meetingTitle = meetingTitle; self.date = date
        self.kind = kind; self.segmentID = segmentID; self.snippet = snippet; self.score = score
    }
}

/// A local inverted index over saved meetings. Nothing leaves the Mac.
public struct MeetingSearchIndex: Sendable {
    struct Passage: Sendable {
        var kind: MeetingSearchHit.Kind
        var segmentID: UUID?
        var text: String
        var tokens: [String]
        var date: Date
        var ordinal: Int
    }
    struct Meeting: Sendable {
        var id: UUID
        var title: String
        var date: Date
        var passages: [Passage]
        var postings: [String: [Int]]
    }
    private var meetings: [UUID: Meeting] = [:]

    public init(records: [MeetingRecord] = []) {
        for record in records { update(record) }
    }
    public var meetingCount: Int { meetings.count }
    public func contains(_ id: UUID) -> Bool { meetings[id] != nil }

    public mutating func update(_ record: MeetingRecord) {
        let date = record.event?.start ?? record.session.segments.first?.timestamp ?? record.updatedAt
        var passages: [Passage] = []
        func add(_ kind: MeetingSearchHit.Kind, _ text: String, segment: UUID? = nil, at time: Date? = nil) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            passages.append(Passage(kind: kind, segmentID: segment, text: trimmed, tokens: Self.tokens(trimmed),
                                    date: time ?? date, ordinal: passages.count))
        }
        add(.title, record.displayTitle)
        for line in record.notes.components(separatedBy: .newlines) { add(.notes, line) }
        if let writeUp = record.writeUp {
            add(.writeUp, writeUp.summary, segment: writeUp.summarySegmentIDs.first)
            for item in writeUp.sections.flatMap(\.items) + writeUp.decisions + writeUp.openQuestions {
                add(.writeUp, item.text, segment: item.segmentIDs.first)
            }
            for item in writeUp.actionItems { add(.writeUp, item.text, segment: item.segmentIDs.first) }
        }
        for segment in record.session.segments { add(.transcript, segment.text, segment: segment.id, at: segment.timestamp) }
        for item in record.prep.items { add(.prep, item.text) }
        var postings: [String: [Int]] = [:]
        for passage in passages {
            for token in Set(passage.tokens) { postings[token, default: []].append(passage.ordinal) }
        }
        meetings[record.id] = Meeting(id: record.id, title: record.displayTitle, date: date, passages: passages, postings: postings)
    }
    public mutating func remove(_ id: UUID) { meetings[id] = nil }

    /// Case- and accent-insensitive word tokens.
    public static func tokens(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// Only the word still being typed can match a prefix, even when we skip stop words.
    public func search(_ query: String, limit: Int = 40, perMeeting: Int = 5) -> [MeetingSearchHit] {
        let queryTokens = Self.tokens(query)
        let meaningful = queryTokens.filter { !Self.stopWords.contains($0) }
        let terms = meaningful.isEmpty ? queryTokens : meaningful
        guard let lastTerm = terms.last else { return [] }
        let allowPrefix = lastTerm == queryTokens.last && lastTerm.count >= 2 && !(query.last?.isWhitespace ?? false)
        let phrase = queryTokens.joined(separator: " ")
        var hits: [MeetingSearchHit] = []
        for meeting in meetings.values {
            var matched: Set<Int>?
            for (offset, term) in terms.enumerated() {
                var postings = Set(meeting.postings[term] ?? [])
                if allowPrefix && offset == terms.count - 1 {
                    for (token, list) in meeting.postings where token.hasPrefix(term) { postings.formUnion(list) }
                }
                matched = matched.map { $0.intersection(postings) } ?? postings
                if matched?.isEmpty == true { break }
            }
            var found: [MeetingSearchHit] = []
            for ordinal in matched ?? [] {
                let passage = meeting.passages[ordinal]
                let exact = terms.filter { passage.tokens.contains($0) }.count
                var score = passage.kind.weight + 0.4 * Double(exact)
                if terms.count > 1, passage.tokens.joined(separator: " ").contains(phrase) { score += 2 }
                score += 0.5 / (1 + abs(meeting.date.timeIntervalSinceNow) / (30 * 86_400))
                found.append(hit(meeting, passage, terms: terms, score: score))
            }
            found.sort { $0.score == $1.score ? $0.date > $1.date : $0.score > $1.score }
            hits += found.prefix(max(1, perMeeting))
        }
        return Array(hits.sorted { $0.score == $1.score ? $0.date > $1.date : $0.score > $1.score }.prefix(max(1, limit)))
    }

    /// Earlier mentions of a term, whole words in order. In the current meeting only notes and prep count,
    /// since its transcript is where the term just came up.
    public func relatedMentions(of term: String, currentMeetingID: UUID?, limit: Int = 4) -> [MeetingSearchHit] {
        let terms = Self.tokens(term)
        guard !terms.isEmpty else { return [] }
        let phrase = " " + terms.joined(separator: " ") + " "
        var hits: [MeetingSearchHit] = []
        for meeting in meetings.values {
            var matched: Set<Int>?
            for term in terms {
                let postings = Set(meeting.postings[term] ?? [])
                matched = matched.map { $0.intersection(postings) } ?? postings
            }
            let current = meeting.id == currentMeetingID
            var found: [Passage] = []
            for ordinal in matched ?? [] {
                let passage = meeting.passages[ordinal]
                if current && passage.kind != .notes && passage.kind != .prep { continue }
                let words: String = " " + passage.tokens.joined(separator: " ") + " "
                if words.contains(phrase) { found.append(passage) }
            }
            found.sort { left, right in
                left.kind.weight == right.kind.weight ? left.ordinal < right.ordinal : left.kind.weight > right.kind.weight
            }
            hits += found.prefix(2).map { hit(meeting, $0, terms: terms, score: $0.kind.weight) }
        }
        return Array(hits.sorted { $0.date == $1.date ? $0.score > $1.score : $0.date > $1.date }.prefix(max(1, limit)))
    }

    /// Passages that share the most informative words with a question, for "All meetings" in Ask.
    public func rankedPassages(for question: String, limit: Int = 24) -> [MeetingSearchHit] {
        let terms = Array(Set(Self.tokens(question).filter { !Self.stopWords.contains($0) && ($0.count > 2 || $0.allSatisfy(\.isNumber)) }))
        guard !terms.isEmpty else { return [] }
        var documentFrequency: [String: Int] = [:]
        var total = 0
        for meeting in meetings.values {
            total += meeting.passages.count
            for term in terms { documentFrequency[term, default: 0] += meeting.postings[term]?.count ?? 0 }
        }
        var hits: [MeetingSearchHit] = []
        for meeting in meetings.values {
            var scores: [Int: Double] = [:]
            for term in terms {
                let weight = log(1 + Double(total) / Double(max(1, documentFrequency[term] ?? 1)))
                for ordinal in meeting.postings[term] ?? [] { scores[ordinal, default: 0] += weight }
            }
            for (ordinal, base) in scores {
                let passage = meeting.passages[ordinal]
                guard passage.kind != .title else { continue }
                hits.append(hit(meeting, passage, terms: terms, score: base * (0.75 + 0.1 * passage.kind.weight), snippetRadius: 160))
            }
        }
        return Array(hits.sorted { $0.score == $1.score ? $0.date > $1.date : $0.score > $1.score }.prefix(max(1, limit)))
    }

    private func hit(_ meeting: Meeting, _ passage: Passage, terms: [String], score: Double, snippetRadius: Int = 70) -> MeetingSearchHit {
        MeetingSearchHit(id: "\(meeting.id.uuidString):\(passage.ordinal)", meetingID: meeting.id, meetingTitle: meeting.title,
                         date: passage.date, kind: passage.kind, segmentID: passage.segmentID,
                         snippet: Self.snippet(passage.text, around: terms, radius: snippetRadius), score: score)
    }

    /// About `radius` characters either side of the first match, cut at word boundaries.
    public static func snippet(_ text: String, around terms: [String], radius: Int = 70) -> String {
        // Show Markdown links as their text; prep files often contain them.
        let flat = text.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        guard flat.count > radius * 2 + 20 else { return flat }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let first = terms.compactMap { flat.range(of: $0, options: options) }.min { $0.lowerBound < $1.lowerBound }
        let anchor = first?.lowerBound ?? flat.startIndex
        var start = flat.index(anchor, offsetBy: -radius, limitedBy: flat.startIndex) ?? flat.startIndex
        var end = flat.index(anchor, offsetBy: radius * 2, limitedBy: flat.endIndex) ?? flat.endIndex
        if start > flat.startIndex, let space = flat[start..<anchor].firstIndex(of: " ") { start = flat.index(after: space) }
        if end < flat.endIndex, let space = flat[anchor..<end].lastIndex(of: " ") { end = space }
        return (start > flat.startIndex ? "…" : "") + flat[start..<end].trimmingCharacters(in: .whitespaces) + (end < flat.endIndex ? "…" : "")
    }

    static let stopWords: Set<String> = ["a", "an", "and", "are", "as", "at", "be", "but", "by", "did", "do", "does", "for", "from",
        "had", "has", "have", "he", "her", "his", "how", "i", "in", "is", "it", "its", "me", "my", "of", "on", "or", "our", "she",
        "so", "that", "the", "their", "them", "they", "this", "to", "was", "we", "were", "what", "when", "where", "which", "who",
        "why", "will", "with", "you", "your", "about", "said", "say", "tell", "there", "any", "can", "could", "would", "should"]
}
