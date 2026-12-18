import Foundation

public struct LibraryAnswer: Sendable {
    /// Matching keys only. The selected source holds the words to show.
    public let questions: [String]
    public let source: MeetingNoteSource
    public let missing: Bool

    public init(questions: [String], source: MeetingNoteSource, missing: Bool = false) {
        self.questions = questions
        self.source = source
        self.missing = missing
    }
}

public enum AnswerLibrary: String, CaseIterable, Codable, Sendable {
    case custom
    public var title: String { "Linked notes" }

    // Personal templates do not apply to user-imported notes.
    public static func suggested(for markdown: String) -> AnswerLibrary? { nil }
}
