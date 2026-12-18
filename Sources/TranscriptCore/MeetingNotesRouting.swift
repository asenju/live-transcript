import Foundation

public struct MeetingNoteSource: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let heading: String
    public let text: String
    public let url: URL
    public let line: Int?

    public init(id: String, title: String, heading: String, text: String, url: URL, line: Int? = nil) {
        self.id = id; self.title = title; self.heading = heading
        self.text = text; self.url = url; self.line = line
    }

    public static func candidates(prep: MeetingPrep, notes: String) -> [MeetingNoteSource] {
        let passages = prep.documents.flatMap { document in
            document.items.filter { $0.kind != .question && !$0.needsInput && !$0.heading.localizedCaseInsensitiveContains("the conversation so far") }.map { item in
                (item.kind, MeetingNoteSource(id: item.id.uuidString, title: document.title, heading: item.heading,
                    text: item.text, url: document.sourceURL, line: item.line))
            }
        }
        var candidates = passages.filter { $0.0 == .preparedAnswer }.map(\.1)
            + passages.filter { $0.0 == .reference }.map(\.1)
        candidates.insert(contentsOf: notePassages(String(notes.prefix(8000))), at: 0)
        var characters = 0
        return Array(candidates.filter { item in
            guard !item.text.isEmpty, characters + item.text.count <= 32_000 else { return false }
            characters += item.text.count
            return true
        }.prefix(48))
    }

    /// True for a passage taken from this meeting's typed notes rather than from prep files.
    public var isMeetingNotes: Bool { id == "meeting-notes" || id.hasPrefix("meeting-notes-") }

    /// Typed notes as separate passages, one per line, so an answer drawn from them is the line that fits
    /// rather than the whole notepad. A line ending in a colon, or a Markdown heading, labels the lines below it.
    /// Long notepads are grouped into at most 24 passages so prep files keep their share of the budget.
    static func notePassages(_ notes: String) -> [MeetingNoteSource] {
        var heading = "Notes"
        var lines: [(heading: String, text: String, line: Int)] = []
        for (index, raw) in notes.components(separatedBy: .newlines).enumerated() {
            let text = raw.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            if text.hasPrefix("#") || (text.hasSuffix(":") && text.count <= 80) {
                heading = text.trimmingCharacters(in: CharacterSet(charactersIn: "#: ")).nonEmpty ?? "Notes"
                continue
            }
            lines.append((heading, text, index + 1))
        }
        let size = max(1, Int((Double(lines.count) / 24).rounded(.up)))
        return stride(from: 0, to: lines.count, by: size).enumerated().map { number, start in
            let group = lines[start..<min(start + size, lines.count)]
            return MeetingNoteSource(id: number == 0 ? "meeting-notes" : "meeting-notes-\(number + 1)",
                                     title: "This meeting’s notes", heading: group.first!.heading,
                                     text: group.map(\.text).joined(separator: "\n"),
                                     url: URL(string: "livetranscript://notes")!, line: group.first!.line)
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// Jev selects existing evidence; it never writes or invents an answer.
public struct MeetingNotesTicket: Sendable {
    public let question: String
    public let context: String
    public let sources: [MeetingNoteSource]
    public init(question: String, context: String, sources: [MeetingNoteSource]) {
        self.question = String(question.prefix(3000)); self.context = String(context.suffix(6000))
        self.sources = Array(sources.prefix(48))
    }
}

