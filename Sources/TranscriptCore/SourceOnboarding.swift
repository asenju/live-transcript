import Foundation

public enum SourceOnboarding {
    public static let completionKey = PreferenceKey.sourceKey("sources.welcomeShown")

    public static func finish(in defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: completionKey)
    }

    public static let questions = ["When can vendors move in?", "Who signs off on the venue?"]

    /// Use the ordinary parser and matcher without opening a file or touching a meeting.
    public static func sampleAnswer(to question: String) -> LiveNoteMatch? {
        let note = """
        ## Prepared answers
        ### \(questions[0])
        Friday after inspection.

        ### \(questions[1])
        The facilities lead signs off after inspection.
        """
        guard let source = URL(string: "sample:///Harbor%20Hall.md"),
              let document = try? PrepParser.parse(note, source: source) else { return nil }
        var prep = MeetingPrep(sessionID: UUID())
        prep.documents = [document]
        return LiveAnswerIndex(prep: prep, notes: "").match(question)
    }
}
