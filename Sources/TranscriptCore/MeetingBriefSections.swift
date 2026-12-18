import Foundation

public enum BriefTab: String, CaseIterable, Sendable {
    // "history" already opens the conversation questions from the assistant menu.
    case people, plan, company, history = "briefHistory"

    fileprivate static func matching(_ key: String) -> Self? {
        if key.hasPrefix("whosintheroom") || key.hasPrefix("personalbackground") { return .people }
        if key.hasPrefix("runthismeeting") || key.hasPrefix("agenda") { return .plan }
        if key.hasPrefix("companyin30seconds") || key.hasPrefix("companysnapshot") || key.hasPrefix("aistrategy") { return .company }
        if key.hasPrefix("verifiedaccountcontext") || key.hasPrefix("lastconversation") { return .history }
        return nil
    }
}

/// The reviewed version for this meeting. Never promote a manual note to automatic prep.
public struct BriefSource: Hashable, Sendable {
    public let url: URL
    private let digest: String

    public init?(prep: MeetingPrep, match: BriefMatch?, today: [BriefCandidate]) {
        // A saved meeting keeps its version even during a later calendar refresh.
        if let saved = prep.documents.first(where: { $0.automaticDigest != nil }), let hash = saved.automaticDigest {
            url = saved.sourceURL
            digest = hash
            return
        }
        let candidate: BriefCandidate
        if case .matched(let matched) = match, prep.declinedAutomaticPrep != true {
            candidate = matched
        } else {
            // A manual choice counts only if the same file has a reviewed calendar row.
            let choices: [BriefCandidate]
            if case .ambiguous(let candidates) = match { choices = candidates } else { choices = today }
            let selected = choices.filter { candidate in
                prep.documents.contains { $0.sourceURL.standardizedFileURL == candidate.sourceURL.standardizedFileURL }
            }
            guard selected.count == 1 else { return nil }
            candidate = selected[0]
        }
        guard let hash = candidate.manifestDigest else { return nil }
        url = candidate.sourceURL
        digest = hash
    }

    public func load(cacheDirectory: URL?) -> MeetingBriefSections? {
        var document = PrepDocument(title: "", sourceURL: url, items: [])
        document.automaticDigest = digest
        guard let bytes = DailyMeetingBriefs.approvedBytes(for: document, cacheDirectory: cacheDirectory),
              let markdown = String(data: bytes, encoding: .utf8) else { return nil }
        return MeetingBriefSections(markdown)
    }
}

public struct BriefCitation: Sendable {
    public let label: String
    public let detail: String
    public let url: URL?

    // Daily notes can include a Markdown link inside the citation brackets.
    private static let pattern = try! NSRegularExpression(pattern: #"(?i)\[source:\s*(\w+)((?:[^\[\]\n]|\[[^\]\n]*\])*)\](?!\()"#)

    fileprivate static func extract(from text: inout String) -> [Self] {
        guard text.localizedCaseInsensitiveContains("[source:") else { return [] }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        let citations = pattern.matches(in: text, range: range).map { match in
            let kind = ns.substring(with: match.range(at: 1)).lowercased()
            let name = ["gmail": "Gmail", "linkedin": "LinkedIn", "crm": "CRM"][kind] ?? kind.capitalized
            let detail = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
            let date = detail.range(of: #"\b\d{4}-\d\d-\d\d\b"#, options: .regularExpression).map { String(detail[$0]) }
            let url = MarkdownNotes.spans(in: detail).compactMap { span -> URL? in
                guard case .link(let target) = span.style, let url = URL(string: target),
                      ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else { return nil }
                return url
            }.first
            return Self(label: date.map { name + " · " + $0 } ?? name, detail: detail, url: url)
        }
        text = pattern.stringByReplacingMatches(in: text, range: range, withTemplate: "").trimmingCharacters(in: .whitespaces)
        return citations
    }
}

public struct BriefBlock: Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        case heading(Int), body, note(title: String, isPrivate: Bool)
    }
    public let id: Int
    public let kind: Kind
    public let text: String
    public let citations: [BriefCitation]
    /// Speech can follow a question, an answer ID and its review status on the same line.
    public let speech: String?
    var spoken: Bool { speech != nil }

    fileprivate init(line: Int, kind: Kind, markdown: String, script: String? = nil, quoted: Bool = false) {
        id = line
        self.kind = kind
        var content = markdown
        citations = BriefCitation.extract(from: &content)
        text = content
        if case .note(let title, let isPrivate) = kind, isPrivate || !title.hasSuffix("?") {
            speech = nil
        } else {
            speech = script.flatMap { Self.wordsToSay(content, heading: $0, quoted: quoted) }
        }
    }

    private static func wordsToSay(_ line: String, heading: String, quoted: Bool) -> String? {
        guard !line.isEmpty, !line.hasPrefix("_"), !line.hasPrefix("*") || line.hasPrefix("**") else { return nil }
        let unnumbered = line.replacingOccurrences(of: #"^(?:\d+[.)]|[-*+])\s+"#, with: "", options: .regularExpression)
        guard !PrepItem(kind: .preparedAnswer, heading: "", text: unnumbered, line: 0).needsInput else { return nil }
        if quoted { return line }
        let lead = unnumbered.range(of: #"^\*\*.+?\*\*\s*(?:\[A\d+\]\s+[^.]*\.\s*)?"#, options: .regularExpression)
        let reply = lead.map { String(unnumbered[$0.upperBound...]) } ?? line
        let planned = ["saythisfirst", "askinthisorder", "closewith", "spokenopening", "howidopen", "questionstoask"].contains(where: heading.hasPrefix)
        let answer = heading.hasPrefix("answersyoullneed") || heading.contains("pushesback") || heading.hasPrefix("preparedanswers")
        guard planned || (answer && lead != nil) || reply.hasPrefix("“") || reply.hasPrefix("\""),
              !reply.isEmpty else { return nil }
        return reply
    }
}

/// Local display only. Keep full sections out of the saved prep budget and assistant requests.
public struct MeetingBriefSections: Sendable {
    private var sections: [BriefTab: [BriefBlock]] = [:]
    public subscript(_ tab: BriefTab) -> [BriefBlock] { sections[tab] ?? [] }

    init(_ markdown: String) {
        let body = markdown.replacingOccurrences(of: #"(?s)<!--.*?-->"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = body.components(separatedBy: "\n")
        var styles: [Int: MarkdownStyle] = [:]
        for span in MarkdownNotes.spans(in: body) {
            switch span.style {
            case .heading, .codeBlock, .rule, .table: styles[span.range.location] = span.style
            default: break
            }
        }
        var active: (tab: BriefTab, level: Int)?
        var heading = ""
        var pending: [BriefBlock] = []
        var columns: [String] = []
        var offset = 0, index = 0
        while index < lines.count {
            let line = index + 1
            let raw = lines[index]
            let style = styles[offset]
            offset += raw.utf16.count + 1
            index += 1
            let text = raw.trimmingCharacters(in: .whitespaces)
            if style != .table { columns = [] }
            if case .heading(let level) = style {
                let title = text.trimmingCharacters(in: CharacterSet(charactersIn: "# \t"))
                heading = title.lowercased().filter { $0.isLetter || $0.isNumber }.drop(while: \.isNumber).description
                if level <= (active?.level ?? 6) {
                    active = BriefTab.matching(heading).map { ($0, level) }
                    pending = []
                }
                if let active {
                    pending.append(BriefBlock(line: line, kind: .heading(level - active.level), markdown: title))
                }
                continue
            }
            guard let active, !text.isEmpty, style != .codeBlock, style != .rule else { continue }
            var content = text
            var kind = BriefBlock.Kind.body
            let quote = text.hasPrefix(">")
            if quote {
                content = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
                if content.hasPrefix("[!"), let end = content.firstIndex(of: "]") {
                    let tag = content[..<end].lowercased()
                    let title = content[content.index(after: end)...].drop(while: { $0 == "-" || $0 == "+" || $0.isWhitespace })
                    kind = .note(title: String(title), isPrivate: tag == "[!private")
                    var note: [String] = []
                    while index < lines.count {
                        let next = lines[index].trimmingCharacters(in: .whitespaces)
                        guard next.hasPrefix(">"), !next.dropFirst().trimmingCharacters(in: .whitespaces).hasPrefix("[!") else { break }
                        note.append(String(next.dropFirst()).trimmingCharacters(in: .whitespaces))
                        offset += lines[index].utf16.count + 1
                        index += 1
                    }
                    content = note.joined(separator: "\n")
                }
            } else if style == .table {
                let cells = text.trimmingCharacters(in: CharacterSet(charactersIn: "|")).components(separatedBy: "|")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                if columns.isEmpty { columns = cells; continue }
                if cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { continue }
                content = cells.enumerated().map { i, value in
                    columns.indices.contains(i) ? "**\(columns[i])**  \(value)" : value
                }.joined(separator: "\n")
            }
            content = content.replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
            sections[active.tab, default: []].append(contentsOf: pending)
            pending.removeAll()
            sections[active.tab, default: []].append(BriefBlock(line: line, kind: kind, markdown: content,
                script: active.tab == .plan && style != .table ? heading : nil, quoted: quote))
        }
    }
}
