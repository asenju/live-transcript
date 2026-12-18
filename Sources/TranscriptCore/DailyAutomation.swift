import Foundation

/// Temporary daily notes. Only the connection preference is persisted.
public struct DailyAutomation: Sendable {
    public struct Schedule: Equatable, Sendable {
        public let events: [ScheduledMeeting]
        public let questions: [String: [String]]
        public let day: Date
        public let checkpoint: Int
        public let finished: Set<String>

        public init(events: [ScheduledMeeting], questions: [String: [String]], now: Date, calendar: Calendar = .current) {
            day = calendar.startOfDay(for: now)
            let hour = calendar.component(.hour, from: now)
            checkpoint = hour >= 18 ? 18 : hour >= 12 ? 12 : hour >= 7 ? 7 : 0
            let today = events.filter { calendar.isDate($0.start, inSameDayAs: now) }
            let counts = Dictionary(grouping: today, by: \.id)
            self.events = today.filter { counts[$0.id]?.count == 1 }.sorted { $0.start < $1.start }
            self.finished = Set(self.events.filter { $0.end <= now }.map(\.id))
            self.questions = questions.filter { counts[$0.key]?.count == 1 }
        }
    }

    public struct Item: Sendable {
        public let question: String
        public let result: PersonalReply?
        public var ready: Bool { result?.text != nil && result?.gaps.isEmpty == true && result?.caveat == nil }
    }
    public struct Brief: Sendable {
        public let event: ScheduledMeeting
        public let review: Bool
        public let items: [Item]
        public var count: Int { items.filter(\.ready).count }
    }
    public let generated: Date
    public let briefs: [Brief]
    public var upcoming: [Brief] { briefs.filter { !$0.review } }
    public var reviews: [Brief] { briefs.filter(\.review) }

    /// Keep explicit questions only. Calendar descriptions can also contain join URLs and credentials.
    public static func agenda(_ notes: String) -> [String] {
        notes.prefix(8000).split(whereSeparator: \.isNewline).compactMap { raw -> String? in
            let text = raw.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-•*")))
            return usable(text) && text.hasSuffix("?") ? text : nil
        }.prefix(12).map { $0 }
    }
    private static func usable(_ text: String) -> Bool {
        (5...400).contains(text.count) && !LiveQuestions.isChatter(text) &&
            !AnswerEvidence.unsafe(text) && !text.contains("://")
            && !text.lowercased().contains("passcode") && !text.lowercased().contains("meeting id")
    }
    private static func topics(_ text: String) -> Set<String> {
        let stop: Set<String> = ["about","which","should","would","could","does","what","when","from","this","with",
                                 "where","your","team","meeting","sync","review","daily","weekly","call","update","check","project"]
        let words = PersonalVocabulary.current.rewrite(QuestionSpans.normalized(text)).split(separator: " ").map(String.init)
        return Set(words.filter { $0.count >= 4 || ["api", "sso", "sla", "sdk"].contains($0) })
            .subtracting(stop).subtracting(["have", "will", "that", "there", "they", "main", "github", "company", "with", "name", "code"])
    }

    public static func prepare(_ schedule: Schedule, sources: ConnectedAnswers,
                               records: [MeetingRecord], now: Date) -> Self? {
        guard sources.settings.automaticDaily == true else { return nil }
        var briefs = [Brief]()
        for event in schedule.events {
            guard !Task.isCancelled else { return nil }
            let review = schedule.finished.contains(event.id)
            let local = records.filter { $0.event?.id == event.id && $0.event?.start == event.start }
            // A review includes what was actually said on this call. A live brief
            // excludes the meeting's own transcript, like the live answer index.
            let owner = review ? UUID() : local.first?.id ?? UUID()
            let rows = sources.rows(for: owner, title: event.title, event: event, project: nil)
            let agenda = schedule.questions[event.id] ?? []
            let topics = topics(([event.title] + agenda).joined(separator: " "))
            var prompts = [String](), seen = Set<String>()
            func add(_ text: String) {
                guard prompts.count < 12, usable(text), seen.insert(QuestionSpans.normalized(text)).inserted else { return }
                prompts.append(text)
            }
            if review, sources.settings.history {
                for meeting in local {
                    for q in meeting.session.questions where !q.resolved { add(q.text) }
                    for row in rows where row.draft.source == .savedMeeting && row.meetingID == meeting.id {
                        add(row.draft.question)
                    }
                }
            }
            if review {
                // Only compare a completed call with excerpts tied to that occurrence.
                for row in rows where [.granola, .granolaConnected].contains(row.draft.source) {
                    guard let stamp = row.draft.date, stamp >= event.start.addingTimeInterval(-300),
                          stamp <= event.end, row.draft.title == event.title else { continue }
                    add(row.draft.question)
                }
            }
            for q in agenda { add(q) }
            if !review {
                // Scope history first, then favor earlier questions on the same topic.
                var candidates = [(Int, Date, String)]()
                for row in rows {
                    let draft = row.draft
                    let prior = [.savedMeeting, .granolaConnected, .granola].contains(draft.source)
                    // Scope history by audience. A repository or document name is never
                    // evidence that all of its questions are on this meeting's agenda.
                    let scope = Self.topics(draft.title)
                    let subject = Self.topics(draft.question)
                    let overlap = topics.intersection(prior ? subject.union(scope) : subject.subtracting(scope)).count
                    guard prior || overlap > 0 else { continue }
                    candidates.append((overlap + (prior ? 2 : 0), draft.date ?? .distantPast, draft.question))
                }
                candidates.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 > $1.1 }
                for candidate in candidates where prompts.count < 12 { add(candidate.2) }
            }
            var items = [Item]()
            if !prompts.isEmpty {
                let index = PersonalAnswerIndex(rows, monitoringCode: sources.settings.repository != nil)
                for prompt in prompts {
                    guard !Task.isCancelled else { return nil }
                    items.append(Item(question: prompt, result: index.reply(prompt)))
                }
            }
            briefs.append(Brief(event: event, review: review, items: items))
        }
        return Self(generated: now, briefs: briefs)
    }

    public func brief(for event: ScheduledMeeting?) -> Brief? {
        guard let event else { return nil }
        return briefs.first { !$0.review && $0.event == event }
    }

    // Allow harmless dictation differences, preserving numbers, paths and internal clauses.
    private static func spokenKey(_ text: String) -> String {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "?!.")))
            .split(whereSeparator: \.isWhitespace)
        return words.map { $0.contains("/") ? String($0) : $0.lowercased() }.joined(separator: " ")
    }

    private func match(_ question: String, event: ScheduledMeeting?) -> Item? {
        guard question.count <= 420, let brief = brief(for: event) else { return nil }
        let key = Self.spokenKey(question)
        return brief.items.first { $0.ready && Self.spokenKey($0.question) == key }
    }

    public func answer(_ question: String, event: ScheduledMeeting?) -> PersonalReply? {
        match(question, event: event)?.result
    }

    /// Recover a prepared question when dictation drops its question mark or
    /// the general detector takes only its last clause. Never match a fragment.
    public func recognized(_ text: String, event: ScheduledMeeting?) -> String? {
        guard let item = match(text, event: event), item.question.hasSuffix("?"),
              !LiveQuestions.isChatter(text), !AnswerEvidence.unsafe(text) else { return nil }
        return item.question
    }
}
