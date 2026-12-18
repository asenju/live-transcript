import Foundation

import CryptoKit
import Darwin

/// One atomic snapshot per local start date. No recursive search or user-supplied file paths.
public enum DailyMeetingNotes {
    private struct Snapshot: Decodable {
        let meetings: [Row]
    }
    private struct Row: Decodable {
        let eventID, title, start, end: String
        let answers: [Answer]
    }
    private struct Answer: Decodable {
        let question, answer, source: String
    }
    private struct Entry {
        let event: ScheduledMeeting
        let row: Row
    }

    public static func filename(on date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = .current
        format.dateFormat = "yyyy-MM-dd"
        return format.string(from: date) + ".json"
    }

    private static func read(_ root: URL, on date: Date) -> (entries: [Entry], digest: String)? {
        guard root.isFileURL, root.path != "/" else { return nil }
        let dir = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard dir >= 0 else { return nil }
        defer { close(dir) }
        let name = filename(on: date)
        guard let text = KnowledgeFolder.contents(dir, name) else { return nil }
        let data = Data(text.utf8)
        guard let day = try? JSONDecoder().decode(Snapshot.self, from: data), day.meetings.count <= 100 else { return nil }
        let iso = ISO8601DateFormatter()
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func parse(_ value: String) -> Date? { iso.date(from: value) ?? precise.date(from: value) }
        var entries = [Entry]()
        for row in day.meetings {
            guard let start = parse(row.start), let end = parse(row.end), end > start,
                  end.timeIntervalSince(start) < 86400, Calendar.current.isDate(start, inSameDayAs: date),
                  !row.eventID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !row.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  row.title.count <= 512, row.eventID.count <= 512, row.answers.count <= 80 else { return nil }
            let id = ScheduledMeeting.stableID(calendarID: "daily-notes", externalID: row.eventID, occurrence: start, recurring: true)
            let event = ScheduledMeeting(id: id, title: row.title, start: start, end: end,
                                         calendarTitle: "Daily Meeting Notes", sourceEventIDs: [row.eventID])
            entries.append(Entry(event: event, row: row))
        }
        guard Set(entries.map { $0.event.id }).count == entries.count else { return nil }
        return (entries, SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }

    public static func schedule(root: URL, now: Date) -> [ScheduledMeeting] {
        (read(root, on: now)?.entries ?? []).map(\.event).filter { $0.end > now }.sorted { $0.start < $1.start }
    }

    static func load(root: URL, event: ScheduledMeeting) -> (references: [LibraryAnswer], digest: String)? {
        guard let day = read(root, on: event.start) else { return nil }
        let matches = day.entries.filter {
            event.sourceEventIDs.contains($0.row.eventID) && event.start == $0.event.start &&
            event.end == $0.event.end && event.title == $0.event.title
        }
        guard matches.count == 1, let row = matches.first?.row else { return nil }
        let name = filename(on: event.start)
        var seen = Set<String>()
        var references = [LibraryAnswer]()
        for answer in row.answers {
            let q = answer.question.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = answer.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            let source = answer.source.trimmingCharacters(in: .whitespacesAndNewlines)
            guard q.hasSuffix("?"), (4...600).contains(q.count), !text.isEmpty, text.count <= 1200,
                  !source.isEmpty, source.count <= 200, !AnswerEvidence.unsafe(source),
                  !AnswerEvidence.unsafe(q), !AnswerEvidence.unsafe(text),
                  !PrepItem(kind: .preparedAnswer, heading: q, text: text, line: 1).needsInput,
                  seen.insert(QuestionSpans.normalized(q)).inserted else { return nil }
            let note = MeetingNoteSource(id: "library-daily-\(references.count)", title: name + " · " + source,
                                         heading: q, text: text, url: root.appendingPathComponent(name))
            references.append(LibraryAnswer(questions: [q], source: note))
        }
        return references.isEmpty ? nil : (references, day.digest)
    }
}

/// One matched brief for one event. Never add it to a record or a service request.
public struct DailyBriefAnswers {
    private let index: LiveAnswerIndex
    private let evidence: AnswerEvidenceIndex
    public let digest: String
    public let count: Int

    public init?(root: URL, event: ScheduledMeeting, sessionID: UUID) {
        let prep = MeetingPrep(sessionID: sessionID)
        guard let loaded = DailyMeetingNotes.load(root: root, event: event) else { return nil }
        digest = loaded.digest
        let references = loaded.references
        count = references.count
        index = LiveAnswerIndex(prep: prep, notes: "", library: references)
        evidence = AnswerEvidenceIndex(prep: prep, notes: "", references: references, history: [])
    }

    public func reply(_ query: String) -> PersonalReply? {
        guard (4...600).contains(query.count), !AnswerEvidence.unsafe(query),
              !PersonalAnswerIndex.requiresDeploymentEvidence(query) else { return nil }
        let match = index.match(query)
        if let result = evidence.guidance(for: query, using: index, match: match),
           result.reply != nil || result.check != nil {
            return PersonalReply(text: result.reply, saved: [], current: result.sources,
                                 gaps: result.unanswered, caveat: result.check)
        }
        guard let match, match.kind != .related else { return nil }
        let ready = match.kind == .prepared
        return PersonalReply(text: ready ? match.source.text : nil, saved: [], current: [match.source],
                             gaps: ready ? [] : [query], caveat: nil)
    }
}

/// Keep the same conflict checks for saved answers, including mixed-source questions.
public struct PrivateMeetingAnswers {
    private let saved: PersonalAnswerIndex
    private let daily: DailyBriefAnswers?
    public init(saved: PersonalAnswerIndex, daily: DailyBriefAnswers?) {
        self.saved = saved
        self.daily = daily
    }

    public var isEmpty: Bool { saved.isEmpty && daily == nil }

    public func reply(_ question: String,
                      current: (String) -> (source: MeetingNoteSource, date: Date?, blocked: Bool)?) -> PersonalReply? {
        let result = saved.reply(question) { part in
            if let typed = current(part) { return typed }
            guard let answer = daily?.reply(part), let source = answer.current.first else { return nil }
            return (source, nil, answer.text == nil || !answer.gaps.isEmpty || answer.caveat != nil)
        }
        if let result { return result }
        guard let answer = daily?.reply(question), current(question) == nil else { return nil }
        return answer
    }
}
