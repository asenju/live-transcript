import Foundation

public enum AskScope: String, Codable, CaseIterable, Sendable {
    case thisMeeting, allMeetings
    public var title: String { self == .thisMeeting ? "This meeting" : "All meetings" }
}

/// A clickable source under an answer: a transcript line, or a meeting's notes.
public struct AskCitation: Codable, Equatable, Hashable, Sendable {
    public var meetingID: UUID
    public var segmentID: UUID?
    public var label: String
    public var kind: MeetingSearchHit.Kind
    public init(meetingID: UUID, segmentID: UUID?, label: String, kind: MeetingSearchHit.Kind) {
        self.meetingID = meetingID; self.segmentID = segmentID; self.label = label; self.kind = kind
    }
}

public struct AskExchange: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var question: String
    public var scope: AskScope
    public var answer: String
    public var citations: [AskCitation]
    public var notFound: Bool
    /// The helper could not answer; `answer` holds the reason.
    public var failed: Bool?
    public var askedAt: Date
    public init(id: UUID = UUID(), question: String, scope: AskScope, answer: String, citations: [AskCitation] = [],
                notFound: Bool = false, failed: Bool? = nil, askedAt: Date = Date()) {
        self.id = id; self.question = question; self.scope = scope; self.answer = answer
        self.citations = citations; self.notFound = notFound; self.failed = failed; self.askedAt = askedAt
    }
}

public enum AskHistory {
    public static let limit = 20
    /// Keeps the newest `limit` exchanges, oldest first.
    public static func appending(_ exchange: AskExchange, to history: [AskExchange], limit: Int = AskHistory.limit) -> [AskExchange] {
        Array((history + [exchange]).suffix(max(1, limit)))
    }
}

/// One excerpt line sent to the helper for Ask.
public struct AskLine: Codable, Equatable, Sendable {
    public var id: String
    public var meeting: String
    public var time: String
    public var speaker: String
    public var text: String
    public init(id: String, meeting: String, time: String, speaker: String, text: String) {
        self.id = id; self.meeting = meeting; self.time = time; self.speaker = speaker; self.text = text
    }
}

/// The excerpts an Ask sends, with the citation behind each short ID.
public struct AskContext: Sendable {
    public var lines: [AskLine]
    public var citations: [String: AskCitation]
    public init(lines: [AskLine] = [], citations: [String: AskCitation] = [:]) { self.lines = lines; self.citations = citations }

    /// The whole meeting within a budget, plus your notes.
    public static func thisMeeting(meetingID: UUID, title: String, session: TranscriptSession, notes: String,
                                   characterBudget: Int = 24_000, timeZone: TimeZone = .current, locale: Locale = .current) -> AskContext {
        let noteLines = WriteUpNotes.lines(from: notes, limit: 40)
        let noteCost = noteLines.reduce(0) { $0 + $1.text.count + 10 }
        let excerpt = TranscriptExcerpt.make(session.segments, characterBudget: max(2_000, characterBudget - noteCost), timeZone: timeZone)
        let label = labelFormatter(timeZone: timeZone, locale: locale)
        var context = AskContext()
        for line in excerpt.lines {
            guard let segmentID = excerpt.segmentID(for: line.id), let segment = session.segment(withID: segmentID) else { continue }
            context.lines.append(AskLine(id: line.id, meeting: title, time: line.time, speaker: line.speaker, text: line.text))
            context.citations[line.id] = AskCitation(meetingID: meetingID, segmentID: segmentID,
                                                     label: label.string(from: segment.timestamp), kind: .transcript)
        }
        for note in noteLines {
            context.lines.append(AskLine(id: note.id, meeting: title, time: "", speaker: "Your notes", text: note.text))
            context.citations[note.id] = AskCitation(meetingID: meetingID, segmentID: nil, label: "Your notes", kind: .notes)
        }
        return context
    }

    /// The best-matching passages across saved meetings. Only these excerpts are sent.
    public static func allMeetings(question: String, index: MeetingSearchIndex, limit: Int = 24, characterBudget: Int = 14_000,
                                   timeZone: TimeZone = .current, locale: Locale = .current) -> AskContext {
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX"); time.timeZone = timeZone; time.dateFormat = "yyyy-MM-dd HH:mm"
        let day = DateFormatter()
        day.locale = locale; day.timeZone = timeZone; day.setLocalizedDateFormatFromTemplate("MMMd")
        var context = AskContext()
        var used = 0
        for (offset, hit) in index.rankedPassages(for: question, limit: limit).enumerated() {
            let text = String(hit.snippet.prefix(600))
            guard used + text.count + hit.meetingTitle.count <= characterBudget else { break }
            used += text.count + hit.meetingTitle.count
            let id = "m\(offset + 1)"
            context.lines.append(AskLine(id: id, meeting: hit.meetingTitle, time: time.string(from: hit.date),
                                         speaker: hit.kind == .transcript ? "Transcript" : hit.kind.title, text: text))
            context.citations[id] = AskCitation(meetingID: hit.meetingID, segmentID: hit.segmentID,
                                                label: hit.meetingTitle + " · " + day.string(from: hit.date), kind: hit.kind)
        }
        return context
    }

    static func labelFormatter(timeZone: TimeZone, locale: Locale) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale; formatter.timeZone = timeZone
        formatter.dateStyle = .none; formatter.timeStyle = .short
        return formatter
    }
}

/// Request data for Ask. No web.
public struct MeetingChatRequest: Encodable, Sendable {
    public var mode = "meeting_chat"
    public var question: String
    public var scope: String
    public var excerpts: [AskLine]
    public init(question: String, scope: AskScope, context: AskContext) {
        self.question = String(question.prefix(1_000)); self.scope = scope == .thisMeeting ? "this_meeting" : "all_meetings"
        self.excerpts = context.lines
    }
}

public struct MeetingChatReply: Decodable, Sendable {
    public var answer: String
    public var sourceIDs: [String]
    public var notFound: Bool
    enum CodingKeys: String, CodingKey { case answer, sourceIDs = "source_ids", notFound = "not_found" }
    public init(answer: String, sourceIDs: [String], notFound: Bool) {
        self.answer = answer; self.sourceIDs = sourceIDs; self.notFound = notFound
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        answer = try c.decodeIfPresent(String.self, forKey: .answer) ?? ""
        sourceIDs = try c.decodeIfPresent([String].self, forKey: .sourceIDs) ?? []
        notFound = try c.decodeIfPresent(Bool.self, forKey: .notFound) ?? false
    }

    /// Maps cited IDs to clickable sources. An answer without a known source is treated as not found.
    public func exchange(question: String, scope: AskScope, context: AskContext, at date: Date = Date()) -> AskExchange {
        var seen = Set<AskCitation>()
        let citations = sourceIDs.compactMap { context.citations[$0] }.filter { seen.insert($0).inserted }
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !notFound, !text.isEmpty, !citations.isEmpty else {
            return AskExchange(question: question, scope: scope, answer: "", notFound: true, askedAt: date)
        }
        return AskExchange(question: question, scope: scope, answer: text, citations: citations, askedAt: date)
    }
}
