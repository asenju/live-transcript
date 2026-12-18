import Foundation

/// Where a write-up bullet came from. Your own notes render in primary ink; additions in secondary ink.
public enum NoteOrigin: String, Codable, Sendable {
    case yourNotes, transcript
}

public struct WriteUpItem: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var text: String
    public var origin: NoteOrigin
    public var segmentIDs: [UUID]
    public init(id: UUID = UUID(), text: String, origin: NoteOrigin, segmentIDs: [UUID] = []) {
        self.id = id; self.text = text; self.origin = origin; self.segmentIDs = segmentIDs
    }
}

public struct WriteUpSection: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var items: [WriteUpItem]
    public init(id: UUID = UUID(), title: String, items: [WriteUpItem]) {
        self.id = id; self.title = title; self.items = items
    }
}

public struct ActionItem: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var text: String
    public var owner: String?
    public var due: String?
    public var done: Bool
    public var origin: NoteOrigin
    public var segmentIDs: [UUID]
    /// A commitment detected during the meeting that the write-up does not cover. Not saved in the write-up.
    public var detectedLive: Bool?
    public init(id: UUID = UUID(), text: String, owner: String? = nil, due: String? = nil, done: Bool = false,
                origin: NoteOrigin = .transcript, segmentIDs: [UUID] = [], detectedLive: Bool? = nil) {
        self.id = id; self.text = text; self.owner = owner; self.due = due; self.done = done
        self.origin = origin; self.segmentIDs = segmentIDs; self.detectedLive = detectedLive
    }
}

public struct FollowUpEmail: Codable, Equatable, Sendable {
    public var subject: String
    public var body: String
    public init(subject: String, body: String) { self.subject = subject; self.body = body }
}

/// Finished notes for one meeting. Saved with the meeting; older files have none.
public struct MeetingWriteUp: Codable, Equatable, Sendable {
    public var summary: String
    public var summarySegmentIDs: [UUID]
    public var sections: [WriteUpSection]
    public var decisions: [WriteUpItem]
    public var actionItems: [ActionItem]
    public var openQuestions: [WriteUpItem]
    public var followUpEmail: FollowUpEmail?
    public var templateName: String
    public var generatedAt: Date
    /// Transcript and notes the write-up was based on, from `WriteUpSource.digest`.
    public var sourceDigest: String?
    public init(summary: String, summarySegmentIDs: [UUID] = [], sections: [WriteUpSection] = [], decisions: [WriteUpItem] = [],
                actionItems: [ActionItem] = [], openQuestions: [WriteUpItem] = [], followUpEmail: FollowUpEmail? = nil,
                templateName: String, generatedAt: Date, sourceDigest: String? = nil) {
        self.summary = summary; self.summarySegmentIDs = summarySegmentIDs; self.sections = sections
        self.decisions = decisions; self.actionItems = actionItems; self.openQuestions = openQuestions
        self.followUpEmail = followUpEmail; self.templateName = templateName; self.generatedAt = generatedAt
        self.sourceDigest = sourceDigest
    }

    /// A new write-up keeps the ticks of the one it replaces: same cited line, same text, or a ticked live commitment.
    public func carryingDoneState(from previous: MeetingWriteUp?, doneCommitments: Set<UUID>) -> MeetingWriteUp {
        let previousDone = (previous?.actionItems ?? []).filter(\.done)
        let doneSegments = Set(previousDone.flatMap(\.segmentIDs)).union(doneCommitments)
        let doneTexts = Set(previousDone.map { WriteUpSource.normalized($0.text) })
        var result = self
        for index in result.actionItems.indices {
            let item = result.actionItems[index]
            if !doneSegments.isDisjoint(with: item.segmentIDs) || doneTexts.contains(WriteUpSource.normalized(item.text)) {
                result.actionItems[index].done = true
            }
        }
        return result
    }
}

public enum WriteUpSource {
    /// Changes when the transcript or your notes change, so an unchanged meeting is not written up twice.
    public static func digest(segments: [Segment], notes: String) -> String {
        "\(segments.count):\(segments.last?.id.uuidString.prefix(8) ?? "none"):\(TranscriptStats.fingerprint(notes.trimmingCharacters(in: .whitespacesAndNewlines)))"
    }
    static func normalized(_ text: String) -> String {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// One line of your notes, with a short ID such as `n3`.
public struct NoteLine: Codable, Equatable, Sendable {
    public var id: String
    public var text: String
    public init(id: String, text: String) { self.id = id; self.text = text }
}

public enum WriteUpNotes {
    /// Non-empty lines without list markers. Long notes are bounded.
    public static func lines(from notes: String, limit: Int = 80, lineLimit: Int = 400) -> [NoteLine] {
        var result: [NoteLine] = []
        for raw in notes.components(separatedBy: .newlines) {
            let text = raw.replacingOccurrences(of: #"^\s*(?:[-*+•]\s+|\d+[.)]\s+|#+\s+|\[[ xX]\]\s+)"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            result.append(NoteLine(id: "n\(result.count + 1)", text: String(text.prefix(lineLimit))))
            if result.count == limit { break }
        }
        return result
    }
}

// MARK: Templates

public struct WriteUpTemplate: Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var sections: [String]
    public var guidance: String
    public init(id: String, name: String, sections: [String], guidance: String) {
        self.id = id; self.name = name; self.sections = sections; self.guidance = guidance
    }

    public static let general = WriteUpTemplate(id: "general", name: "General",
        sections: ["Key points", "Context and details"],
        guidance: "Capture the main points, the reasoning behind them and what happens next.")
    public static let sales = WriteUpTemplate(id: "sales", name: "Sales or discovery",
        sections: ["Their situation", "Needs and pain points", "Current tools and process", "Budget, timeline and decision process", "Concerns and objections", "Fit and interest"],
        guidance: "Write from the seller's side: the other company's situation, needs, buying process and fit. Keep their own words for pain points.")
    public static let projectReview = WriteUpTemplate(id: "projectReview", name: "Project review",
        sections: ["Progress", "Open questions", "Blockers", "Next milestones"],
        guidance: "Record what changed, what is blocked and who agreed to do what by when.")
    public static let oneOnOne = WriteUpTemplate(id: "oneOnOne", name: "One-on-one",
        sections: ["Updates", "Blockers", "Feedback", "Goals and growth"],
        guidance: "Capture updates, blockers, feedback in both directions and agreed goals.")
    public static let interview = WriteUpTemplate(id: "interview", name: "Interview",
        sections: ["Background", "Strengths", "Concerns", "Fit for the role", "Overall impression"],
        guidance: "Capture the candidate's background and the evidence for and against fit. Stick to what was said.")
    public static let builtIn: [WriteUpTemplate] = [general, sales, projectReview, oneOnOne, interview]
    public static let customID = "custom"
    public static let defaultCustomText = "Key points\nRisks and concerns\nNext steps"
    /// For pickers: every built-in template, then Custom.
    public static var choices: [(id: String, name: String)] { builtIn.map { ($0.id, $0.name) } + [(customID, "Custom")] }

    /// One section per line. List markers and heading marks are ignored; at most eight sections.
    public static func custom(_ text: String) -> WriteUpTemplate {
        var seen = Set<String>()
        let sections = text.components(separatedBy: .newlines).map {
            $0.replacingOccurrences(of: #"^\s*(?:#+|[-*+•]|\d+[.)])\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }.map { String($0.prefix(60)) }
        return WriteUpTemplate(id: customID, name: "Custom", sections: sections.isEmpty ? general.sections : Array(sections.prefix(8)),
                               guidance: "Follow the user's own sections.")
    }

    public static func named(_ id: String, customText: String) -> WriteUpTemplate {
        id == customID ? custom(customText) : builtIn.first { $0.id == id } ?? general
    }

    /// A template suggested by a calendar title, or nil when nothing specific fits.
    public static func suggested(forTitle title: String) -> WriteUpTemplate? {
        let lower = " " + title.lowercased().replacingOccurrences(of: #"[^a-z0-9:&+\-]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #":(?= |$)"#, with: " ", options: .regularExpression) + " "
        func has(_ words: [String]) -> Bool { words.contains { lower.contains(" " + $0 + " ") || ($0.contains(" ") && lower.contains($0)) } }
        if has(["1:1", "1-1", "1on1", "1 on 1", "one-on-one", "one on one", "check-in", "checkin"]) { return oneOnOne }
        if has(["interview", "interviews", "candidate", "screening", "phone screen", "hiring"]) { return interview }
        if has(["project review", "project update", "status meeting", "sprint review", "retrospective"]) { return projectReview }
        if has(["discovery", "demo", "sales", "pilot", "pricing", "proposal", "procurement", "rfp"]) { return sales }
        return nil
    }

    public static func resolve(choice: String, customText: String, chooseFromTitle: Bool, title: String?) -> WriteUpTemplate {
        if chooseFromTitle, let title, let suggested = suggested(forTitle: title) { return suggested }
        return named(choice, customText: customText)
    }
}

// MARK: Action items

public enum ActionItemList {
    /// The write-up's action items, then live commitments it did not cover, each with saved ticks.
    public static func merged(writeUp: MeetingWriteUp?, session: TranscriptSession, doneCommitments: Set<UUID>) -> [ActionItem] {
        let base = writeUp?.actionItems ?? []
        let cited = Set(base.flatMap(\.segmentIDs))
        let commitments = Set(session.moments.filter { $0.kind == .commitment }.map(\.segmentID))
        let live = session.segments.filter { commitments.contains($0.id) && !cited.contains($0.id) }.map { segment in
            let flat = segment.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            return ActionItem(id: segment.id, text: flat.count > 220 ? String(flat.prefix(219)) + "…" : flat,
                              owner: SpeakerSide.from(source: segment.source) == .you && firstPerson(flat) ? "You" : nil,
                              done: doneCommitments.contains(segment.id), origin: .transcript,
                              segmentIDs: [segment.id], detectedLive: true)
        }
        return base + live
    }
    private static func firstPerson(_ text: String) -> Bool {
        text.range(of: #"^(?:i|i'll|i’ll|i'm|i’m|let me)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

// MARK: Helper request and reply

/// Request data for a write-up. Transcript lines use short IDs.
public struct WriteUpRequest: Encodable, Sendable {
    public struct Template: Encodable, Sendable { public var name: String; public var sections: [String]; public var guidance: String }
    public struct Marker: Encodable, Equatable, Sendable { public var kind: String; public var id: String }
    public struct Question: Encodable, Equatable, Sendable { public var id: String; public var text: String; public var answer: String }
    public struct PrepPassage: Encodable, Equatable, Sendable { public var title: String; public var heading: String; public var text: String }
    public var mode = "write_up"
    public var title: String
    public var date: String
    public var template: Template
    public var includeEmail: Bool
    public var notes: [NoteLine]
    public var segments: [ExcerptLine]
    public var omittedSegments: Int
    public var markers: [Marker]
    public var questions: [Question]
    public var prep: [PrepPassage]
    enum CodingKeys: String, CodingKey {
        case mode, title, date, template, notes, segments, markers, questions, prep
        case includeEmail = "include_email", omittedSegments = "omitted_segments"
    }

    public static let characterBudget = 48_000

    /// Builds the request and the excerpt needed to map cited IDs back to segments.
    public static func make(title: String, date: Date?, template: WriteUpTemplate, includeEmail: Bool, notes: String,
                            session: TranscriptSession, answers: [UUID: String] = [:], prep: [MeetingNoteSource] = [],
                            characterBudget: Int = WriteUpRequest.characterBudget, timeZone: TimeZone = .current) -> (WriteUpRequest, TranscriptExcerpt) {
        let marked = Set(session.moments.map(\.segmentID)).union(session.bookmarkedSegmentIDs).union(session.questions.map(\.segmentID))
        let excerpt = TranscriptExcerpt.make(session.segments, characterBudget: characterBudget, priority: marked, timeZone: timeZone)
        let ordered = session.moments.sorted { (session.index(ofSegment: $0.segmentID) ?? 0) < (session.index(ofSegment: $1.segmentID) ?? 0) }
        var markers = ordered.compactMap { moment in excerpt.shortID(for: moment.segmentID).map { Marker(kind: moment.kind.rawValue, id: $0) } }
        markers += session.bookmarks.compactMap { session.resolvedSegmentID(for: $0).flatMap(excerpt.shortID(for:)) }.map { Marker(kind: "bookmark", id: $0) }
        let questions = session.questions.compactMap { question -> Question? in
            guard let id = excerpt.shortID(for: question.segmentID) else { return nil }
            return Question(id: id, text: String(question.text.prefix(400)), answer: String((answers[question.id] ?? "").prefix(700)))
        }
        var prepBudget = 8_000
        var passages: [PrepPassage] = []
        for source in prep where !source.isMeetingNotes {
            let text = String(source.text.prefix(min(1_500, prepBudget)))
            guard !text.isEmpty, passages.count < 10 else { break }
            prepBudget -= text.count
            passages.append(PrepPassage(title: String(source.title.prefix(200)), heading: String(source.heading.prefix(200)), text: text))
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = timeZone; formatter.dateFormat = "yyyy-MM-dd"
        let request = WriteUpRequest(title: String(title.prefix(200)),
            date: formatter.string(from: date ?? session.segments.first?.timestamp ?? Date()),
            template: Template(name: template.name, sections: template.sections, guidance: template.guidance),
            includeEmail: includeEmail, notes: WriteUpNotes.lines(from: notes), segments: excerpt.lines,
            omittedSegments: excerpt.omitted, markers: markers, questions: questions, prep: passages)
        return (request, excerpt)
    }
}

/// The helper's validated write-up, before IDs are mapped back to segments.
public struct WriteUpDraft: Decodable, Sendable {
    public struct Item: Decodable, Sendable {
        public var text: String
        public var origin: String?
        public var sourceIDs: [String]
        public var noteIDs: [String]
        enum CodingKeys: String, CodingKey { case text, origin, sourceIDs = "source_ids", noteIDs = "note_ids" }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = try c.decode(String.self, forKey: .text)
            origin = try c.decodeIfPresent(String.self, forKey: .origin)
            sourceIDs = try c.decodeIfPresent([String].self, forKey: .sourceIDs) ?? []
            noteIDs = try c.decodeIfPresent([String].self, forKey: .noteIDs) ?? []
        }
        var noteOrigin: NoteOrigin { origin == "your_notes" || !noteIDs.isEmpty ? .yourNotes : .transcript }
    }
    public struct Action: Decodable, Sendable {
        public var item: Item
        public var owner: String?
        public var due: String?
        enum CodingKeys: String, CodingKey { case owner, due }
        public init(from decoder: Decoder) throws {
            item = try Item(from: decoder)
            let c = try decoder.container(keyedBy: CodingKeys.self)
            owner = try c.decodeIfPresent(String.self, forKey: .owner)
            due = try c.decodeIfPresent(String.self, forKey: .due)
        }
    }
    public struct Section: Decodable, Sendable { public var title: String; public var items: [Item] }
    public struct Email: Decodable, Sendable { public var subject: String; public var body: String }
    public var summary: String
    public var summarySourceIDs: [String]
    public var sections: [Section]
    public var decisions: [Item]
    public var actionItems: [Action]
    public var openQuestions: [Item]
    public var followUpEmail: Email?
    enum CodingKeys: String, CodingKey {
        case summary, sections, decisions
        case summarySourceIDs = "summary_source_ids", actionItems = "action_items"
        case openQuestions = "open_questions", followUpEmail = "follow_up_email"
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        summary = try c.decode(String.self, forKey: .summary)
        summarySourceIDs = try c.decodeIfPresent([String].self, forKey: .summarySourceIDs) ?? []
        sections = try c.decodeIfPresent([Section].self, forKey: .sections) ?? []
        decisions = try c.decodeIfPresent([Item].self, forKey: .decisions) ?? []
        actionItems = try c.decodeIfPresent([Action].self, forKey: .actionItems) ?? []
        openQuestions = try c.decodeIfPresent([Item].self, forKey: .openQuestions) ?? []
        followUpEmail = try c.decodeIfPresent(Email.self, forKey: .followUpEmail)
    }

    public func resolve(excerpt: TranscriptExcerpt, templateName: String, generatedAt: Date, sourceDigest: String? = nil) -> MeetingWriteUp {
        func item(_ raw: Item) -> WriteUpItem? {
            let text = raw.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : WriteUpItem(text: text, origin: raw.noteOrigin, segmentIDs: excerpt.resolve(raw.sourceIDs))
        }
        func optional(_ value: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        let email = followUpEmail.flatMap { email -> FollowUpEmail? in
            let subject = email.subject.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = email.body.trimmingCharacters(in: .whitespacesAndNewlines)
            return subject.isEmpty && body.isEmpty ? nil : FollowUpEmail(subject: subject, body: body)
        }
        return MeetingWriteUp(
            summary: summary.trimmingCharacters(in: .whitespacesAndNewlines),
            summarySegmentIDs: excerpt.resolve(summarySourceIDs),
            sections: sections.compactMap { section in
                let items = section.items.compactMap(item)
                return items.isEmpty ? nil : WriteUpSection(title: section.title, items: items)
            },
            decisions: decisions.compactMap(item),
            actionItems: actionItems.compactMap { action in
                guard let base = item(action.item) else { return nil }
                return ActionItem(text: base.text, owner: optional(action.owner), due: optional(action.due),
                                  origin: base.origin, segmentIDs: base.segmentIDs)
            },
            openQuestions: openQuestions.compactMap(item),
            followUpEmail: email, templateName: templateName, generatedAt: generatedAt, sourceDigest: sourceDigest)
    }
}

// MARK: Markdown

public enum WriteUpMarkdown {
    /// The write-up as Markdown. `actionItems` replaces the write-up's own list (for example, merged with live commitments).
    public static func render(_ writeUp: MeetingWriteUp, title: String? = nil, actionItems: [ActionItem]? = nil,
                              includeEmail: Bool = false, headingLevel: Int = 2) -> String {
        let mark = String(repeating: "#", count: max(1, min(5, headingLevel)))
        var lines: [String] = []
        if let title, !title.trimmingCharacters(in: .whitespaces).isEmpty {
            lines += [String(repeating: "#", count: max(1, headingLevel - 1)) + " " + flat(title), ""]
        }
        if !writeUp.summary.isEmpty { lines += [writeUp.summary, ""] }
        func list(_ heading: String, _ items: [WriteUpItem]) {
            guard !items.isEmpty else { return }
            lines += [mark + " " + heading, ""] + items.map { "- " + flat($0.text) } + [""]
        }
        for section in writeUp.sections { list(flat(section.title), section.items) }
        list("Decisions", writeUp.decisions)
        let actions = actionItems ?? writeUp.actionItems
        if !actions.isEmpty { lines += [mark + " Action items", "", Self.actionItems(actions), ""] }
        list("Open questions", writeUp.openQuestions)
        if includeEmail, let email = writeUp.followUpEmail {
            lines += [mark + " Follow-up email", "", "**Subject:** " + flat(email.subject), "", email.body, ""]
        }
        while lines.last == "" { lines.removeLast() }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Task-list lines: "- [ ] Send the pilot plan (Sarah, by Friday)".
    public static func actionItems(_ items: [ActionItem]) -> String {
        items.map { item in
            var detail: [String] = []
            if let owner = item.owner, !owner.isEmpty { detail.append(flat(owner)) }
            if let due = item.due, !due.isEmpty {
                let trimmed = flat(due).replacingOccurrences(of: #"^(?i:by|due)\s+"#, with: "", options: .regularExpression)
                detail.append("by " + trimmed)
            }
            return "- [\(item.done ? "x" : " ")] " + flat(item.text) + (detail.isEmpty ? "" : " (" + detail.joined(separator: ", ") + ")")
        }.joined(separator: "\n")
    }

    public static func followUpEmail(_ email: FollowUpEmail) -> String {
        "Subject: " + flat(email.subject) + "\n\n" + email.body.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    private static func flat(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }
}
