import Foundation

public enum PrepKind: String, Codable, Sendable {
    case question, preparedAnswer, reference
}

public struct PrepItem: Identifiable, Codable, Equatable, Sendable {
    public var id = UUID()
    public var kind: PrepKind
    public var heading: String
    public var text: String
    public var line: Int
    public var askedSegment: UUID?
    public var discussedSegment: UUID?
    public var coveredSegment: UUID?
    public var manuallyCovered = false
    public var covered: Bool { manuallyCovered || coveredSegment != nil }
    /// Some entries in the answer bank describe missing information.
    public var needsInput: Bool {
        text.range(of: #"^\s*(?:\*\*.+?\?\*\*\s*)?(?:\[A\d+\]\s+(?:input needed|pending|needs|missing|unconfirmed|unverified)\b|(?:input needed|needs verification|unconfirmed|unverified|tbd|to confirm)(?:[.: ]|$))"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }
    public init(kind: PrepKind, heading: String, text: String, line: Int) {
        self.kind = kind; self.heading = heading; self.text = text; self.line = line
    }
}

public struct PrepDocument: Identifiable, Codable, Sendable {
    public var id = UUID()
    public var title: String
    public var sourceURL: URL
    public var siteURL: URL?
    public var importedAt = Date()
    public var modifiedAt: Date?
    public var items: [PrepItem]
    public var suggestedLibrary: AnswerLibrary?
    /// Only automatically attached documents follow later approved revisions.
    public var automaticDigest: String?
    public var omitted = 0
    public init(title: String, sourceURL: URL, items: [PrepItem], omitted: Int = 0) {
        self.title = title; self.sourceURL = sourceURL; self.items = items; self.omitted = omitted
    }
}

public enum PrepError: Error, LocalizedError {
    case tooLarge, empty, unsupportedLink, missingLocalNote, ambiguousLink
    public var errorDescription: String? {
        switch self {
        case .tooLarge: return "Choose a Markdown or text note smaller than 200 KB."
        case .empty: return "No meeting questions or note passages were found in this file."
        case .unsupportedLink: return "Paste a link from your meeting-prep site, or choose a local Markdown or text file."
        case .missingLocalNote: return "No matching local brief was found. Choose the Markdown file with Add notes."
        case .ambiguousLink: return "More than one local brief matches this link. Choose the intended file with Add notes."
        }
    }
}

/// Extract original source spans. Importing a note never generates or rewrites an answer.
public enum PrepParser {
    // Earlier imports stored the entire numbered entry as a reference.
    static func dailyAnswer(heading: String, text: String) -> (question: String, body: String)? {
        let path = heading.lowercased().replacingOccurrences(of: "’", with: "'")
        guard ["answers you'll need", "backup questions", "anticipated questions", "prepared answers"].contains(where: path.contains),
              text.hasPrefix("**"), let end = text.range(of: "?**") else { return nil }
        let question = String(text.dropFirst(2).prefix(through: end.lowerBound))
        let body = text[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? nil : (question, body)
    }

    public static func parse(_ markdown: String, source: URL) throws -> PrepDocument {
        guard markdown.utf8.count <= 200_000 else { throw PrepError.tooLarge }
        let lines = markdown.components(separatedBy: .newlines)
        var title = source.deletingPathExtension().lastPathComponent
        var headings: [(level: Int, text: String)] = [(0, "Notes")]
        var items: [PrepItem] = [], buffer: [String] = []
        var start = 1, omitted = 0
        var code = false, frontmatter = false, callout = false
        func cleaned(_ line: String) -> String {
            line.replacingOccurrences(of: #"^\s*(?:>\s*|[-*+]\s+|\d+[.)]\s+)"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
        func flush() {
            var text = buffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            buffer = []
            guard !text.isEmpty else { return }
            var path = headings.map(\.text).joined(separator: " / ")
            let lower = path.lowercased()
            if headings.count <= 1 && text.range(of: #"^\*\*[^*]+:\*\*"#, options: .regularExpression) != nil { return }
            // Metadata and source inventories are available through the source link, not answer candidates.
            guard !headings.isEmpty, !lower.contains("evidence and"), !lower.contains("personal background"),
                  !lower.contains("who's in the room"), !lower.contains("the conversation so far") else { return }
            if lower.contains("backup questions") || lower.contains("anticipated questions") {
                guard !["private", "internal", "sensitive"].contains(where: lower.contains) else { return }
            }
            if let daily = dailyAnswer(heading: path, text: text) {
                path += " / " + daily.question
                text = daily.body
                guard text.count <= 4000 else { omitted += 1; return }
                items.append(PrepItem(kind: .preparedAnswer, heading: path, text: text, line: start))
                return
            }
            let prepared = ["questions they may ask", "prepared answers", "backup questions", "anticipated questions", "pre-prepared", "likely questions", "answers to questions", "what they may ask"].contains { lower.contains($0) }
            let planned = !prepared && ["ask in this order", "questions to ask", "what to ask", "discovery tree", "deeper follow-ups", "follow-up questions"].contains { lower.contains($0) }
            let kind: PrepKind = prepared ? .preparedAnswer : planned ? .question : .reference
            // Introductory prose under the prepared-answer heading is context, not an answer.
            let metadata = text.range(of: #"^\*\*[^*]+:\*\*"#, options: .regularExpression) != nil
            let effectiveKind: PrepKind = prepared && (metadata || (!(headings.last?.text.contains("?") ?? false) && !text.hasPrefix("Q:"))) ? .reference : kind
            guard !text.hasPrefix("|"), !text.hasPrefix("**Identity receipt"), !text.hasPrefix("**Prior-contact receipt") else { return }
            guard text.count <= 4000 else { omitted += 1; return }
            if items.contains(where: { $0.kind == effectiveKind && $0.text == text && $0.heading == path }) { return }
            items.append(PrepItem(kind: effectiveKind, heading: path, text: text, line: start))
        }
        for (index, raw) in lines.enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if index == 0 && trimmed == "---" { frontmatter = true; continue }
            if frontmatter { if trimmed == "---" { frontmatter = false }; continue }
            if trimmed.hasPrefix("```") { flush(); code.toggle(); continue }
            if code { continue }
            if trimmed.hasPrefix("> [!") { flush(); callout = true }
            if callout && trimmed.hasPrefix(">") { continue }
            callout = false
            let level = trimmed.prefix(while: { $0 == "#" }).count
            if level > 0 && level <= 6 && trimmed.dropFirst(level).hasPrefix(" ") {
                flush()
                let heading = String(trimmed.dropFirst(level)).trimmingCharacters(in: .whitespaces)
                if level == 1 { title = heading }
                headings.removeAll { $0.level == 0 }
                headings.removeAll { $0.level >= level }; headings.append((level, heading))
                continue
            }
            if trimmed.isEmpty { flush(); continue }
            if trimmed.range(of: #"^(?:[-*+]\s+|\d+[.)]\s+)"#, options: .regularExpression) != nil { flush() }
            if buffer.isEmpty { start = index + 1 }
            buffer.append(cleaned(raw))
        }
        flush()
        guard !items.isEmpty else { throw PrepError.empty }
        // Preserve questions and written answers before filling the budget with background.
        let priority = items.indices.filter { items[$0].kind != .reference } + items.indices.filter { items[$0].kind == .reference }
        var selected: Set<Int> = [], totalCharacters = 0
        for index in priority {
            if selected.count < 40 && totalCharacters + items[index].text.count <= 24_000 {
                selected.insert(index); totalCharacters += items[index].text.count
            } else { omitted += 1 }
        }
        var document = PrepDocument(title: title, sourceURL: source, items: items.enumerated().filter { selected.contains($0.offset) }.map(\.element), omitted: omitted)
        document.suggestedLibrary = AnswerLibrary.suggested(for: markdown)
        return document
    }

    /// The site's display order can change. Match date and remaining filename, never an arbitrary substring.
    public static func matches(siteFragment: String, relativePath: String) -> Bool {
        func normalized(_ value: String) -> String {
            value.lowercased().replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
                .replacingOccurrences(of: #"^([a-z]+-\d+)-\d+-"#, with: "$1-", options: .regularExpression)
        }
        return normalized(siteFragment.removingPercentEncoding ?? siteFragment) == normalized(relativePath)
    }
}

public struct PrepTicket: Sendable {
    public var sessionID: UUID
    public var revision: UUID
    public var segments: [Segment]
    public var items: [PrepItem]
    public init(sessionID: UUID, revision: UUID, segments: [Segment], items: [PrepItem]) {
        self.sessionID = sessionID; self.revision = revision
        self.segments = Array(segments.suffix(6)); self.items = Array(items.prefix(48))
    }
}

public struct PrepJudgment: Sendable {
    public var asked: Set<UUID> = []
    public var discussed: Set<UUID> = []
    public var covered: Set<UUID> = []
    public var relevant: [UUID: Double] = [:]
    public init() {}
}


public struct MeetingPrep: Codable, Sendable {
    // nil follows the brief, "none" is an explicit opt-out for this meeting.
    public var libraryOverride: String?
    public var declinedAutomaticPrep: Bool?
    public var usePastResearch: Bool?
    public var selectedLibrary: AnswerLibrary? {
        if let libraryOverride { return AnswerLibrary(rawValue: libraryOverride) }
        let options = Set(documents.compactMap(\.suggestedLibrary))
        return options.count == 1 ? options.first : nil
    }
    public var sessionID: UUID
    public var documents: [PrepDocument] = []
    public var checkedSegments: Set<UUID> = []
    public var relevant: [UUID: Double] = [:]
    public var matchedSegment: UUID?
    public init(sessionID: UUID) { self.sessionID = sessionID }
    public var items: [PrepItem] { documents.flatMap(\.items) }
    public mutating func apply(_ result: PrepJudgment, ticket: PrepTicket, revision: UUID, enabled: Bool) -> Bool {
        guard enabled, ticket.sessionID == sessionID, ticket.revision == revision, let segment = ticket.segments.last else { return false }
        let ids = Set(ticket.items.map(\.id))
        guard ids.isSubset(of: Set(items.map(\.id))) else { return false }
        for d in documents.indices {
            for i in documents[d].items.indices {
                let id = documents[d].items[i].id
                if result.discussed.contains(id) && ids.contains(id) { documents[d].items[i].discussedSegment = documents[d].items[i].discussedSegment ?? segment.id }
                if result.asked.contains(id) && ids.contains(id) { documents[d].items[i].askedSegment = documents[d].items[i].askedSegment ?? segment.id }
                if result.covered.contains(id) && ids.contains(id) { documents[d].items[i].coveredSegment = documents[d].items[i].coveredSegment ?? segment.id }
            }
        }
        let eligible = Set(items.filter { $0.kind != .question || (!$0.covered && $0.askedSegment == nil && $0.discussedSegment == nil) }.map(\.id))
        let matches = result.relevant.filter { ids.contains($0.key) && eligible.contains($0.key) }
        if !matches.isEmpty { relevant = matches; matchedSegment = segment.id }
        checkedSegments.formUnion(ticket.segments.map(\.id))
        return true
    }
}
