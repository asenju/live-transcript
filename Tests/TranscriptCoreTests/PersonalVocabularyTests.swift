import Foundation
import XCTest
@testable import TranscriptCore

final class PersonalVocabularyTests: XCTestCase {
    private let pair = "mooring permit, berth license"
    private let savedQuestion = "When does the mooring permit expire?"
    private let askedQuestion = "When does the berth license expire?"
    private let savedAnswer = "The mooring permit runs out at the end of June after the harbor inspection."

    private func index(_ question: String, _ answer: String) throws -> PersonalAnswerIndex {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var store = try PersonalAnswerLibrary(url: url)
        let meeting = UUID()
        let draft = PersonalAnswerDraft(question: question, answer: answer, excerpt: answer, title: "Harbor notes",
                                        source: .manual, date: Date(timeIntervalSince1970: 1_750_000_000))
        try store.keep(draft, meetingID: meeting, project: nil)
        return PersonalAnswerIndex(store.answers(for: meeting))
    }

    func testGroupsComeFromPlainTextLines() {
        let vocabulary = PersonalVocabulary("""
        # Harbor office
        mooring permit, Berth License ,  slip pass

        Harbor Hall
        what, how
        invoice, a term that is far too long to be a single entry in any word list
        """)
        XCTAssertEqual(vocabulary.groups, [["mooring permit", "Berth License", "slip pass"], ["Harbor Hall"], ["invoice"]])
        XCTAssertTrue(PersonalVocabulary("").isEmpty)
        XCTAssertTrue(PersonalVocabulary("# only a note\n\n").isEmpty)
    }

    func testEntriesAreReadAsTheFirstOneOnTheLine() {
        let vocabulary = PersonalVocabulary(pair + "\ninvoice, bill\nagency, bureau")
        XCTAssertEqual(vocabulary.rewrite("when does the berth license expire"), "when does the mooring permit expire")
        XCTAssertEqual(vocabulary.rewrite("send both bills and the invoices"), "send both invoice and the invoice")
        XCTAssertEqual(vocabulary.rewrite("two bureaus and three agencies"), "two agency and three agency")
        // Whole words only, and an entry keeps the first line that names it.
        XCTAssertEqual(vocabulary.rewrite("the billing license"), "the billing license")
        XCTAssertEqual(PersonalVocabulary("invoice, bill\nstatement, bill").rewrite("a bill"), "a invoice")
        XCTAssertTrue(vocabulary.equates("Berth license", "mooring permits"))
        XCTAssertFalse(vocabulary.equates("berth", "mooring permit"))
    }

    func testSavedAnswerIsFoundOnlyAfterTheUserPairsTheTerms() throws {
        defer { PersonalVocabulary.current = .empty }
        let before = try index(savedQuestion, savedAnswer).reply(askedQuestion)
        XCTAssertNil(before)
        PersonalVocabulary.current = PersonalVocabulary(pair)
        XCTAssertEqual(try index(savedQuestion, savedAnswer).reply(askedQuestion)?.text, savedAnswer)
        XCTAssertEqual(try index(savedQuestion, savedAnswer).reply(savedQuestion)?.text, savedAnswer)
    }

    func testMeetingNotesMatchThroughTheSameList() throws {
        defer { PersonalVocabulary.current = .empty }
        func match() throws -> LiveNoteMatch? {
            let note = "## Prepared answers\n### \(savedQuestion)\nAt the end of June."
            var prep = MeetingPrep(sessionID: UUID())
            prep.documents = [try PrepParser.parse(note, source: XCTUnwrap(URL(string: "sample:///Harbor.md")))]
            return LiveAnswerIndex(prep: prep, notes: "").match(askedQuestion)
        }
        let before = try match()
        XCTAssertNil(before)
        PersonalVocabulary.current = PersonalVocabulary(pair)
        XCTAssertEqual(try match()?.source.text, "At the end of June.")
    }

    func testSuggestionOffersTheWordsThatDiffer() {
        defer { PersonalVocabulary.current = .empty }
        let saved = [(question: savedQuestion, answer: savedAnswer),
                     (question: "Who signs the lease?", answer: "The harbor director signs the lease after the board vote.")]
        let missed = [(question: askedQuestion, reply: "Sure. The mooring permit runs out at the end of June, after the harbor inspection.")]
        let expected = VocabularySuggestion(heard: "berth license", saved: "mooring permit")
        XCTAssertEqual(PersonalVocabulary.suggestions(missed: missed, saved: saved), [expected])
        // No evidence that the reply came from a saved answer.
        XCTAssertEqual(PersonalVocabulary.suggestions(missed: [(question: askedQuestion, reply: "I will check and come back to you.")], saved: saved), [])
        // A different number is a different fact, never a synonym.
        XCTAssertEqual(PersonalVocabulary.suggestions(
            missed: [(question: "How long is the 30 day permit valid?", reply: "The permit stays valid for ninety days from the stamp date.")],
            saved: [(question: "How long is the 90 day permit valid?", answer: "The permit stays valid for ninety days from the stamp date.")]), [])
        XCTAssertEqual(PersonalVocabulary.suggestions(missed: missed, saved: saved, dismissed: [expected.id]), [])
        PersonalVocabulary.current = PersonalVocabulary(pair)
        XCTAssertEqual(PersonalVocabulary.suggestions(missed: missed, saved: saved), [])
    }

    func testAcceptedSuggestionJoinsTheLineThatAlreadyHasTheSavedTerm() {
        let text = "# Harbor office\nmooring permit, slip pass\ninvoice, bill"
        XCTAssertEqual(PersonalVocabulary.adding("berth license", to: "Mooring permit", in: text),
                       "# Harbor office\nmooring permit, slip pass, berth license\ninvoice, bill")
        XCTAssertEqual(PersonalVocabulary.adding("berth license", to: "mooring permit", in: ""), "mooring permit, berth license")
        XCTAssertEqual(PersonalVocabulary.adding("quay", to: "dock", in: "invoice, bill\n"), "invoice, bill\ndock, quay")
    }

    func testSpeechOnlyTermsAndDismissalsArePrivate() {
        XCTAssertEqual(PersonalVocabulary("Beacon").rewrite("beacons"), "beacons")
        let suggestion = VocabularySuggestion(heard: "berth license", saved: "mooring permit")
        XCTAssertFalse(suggestion.id.contains("berth"))
        XCTAssertFalse(suggestion.id.contains("permit"))
        XCTAssertEqual(PersonalVocabulary.adding("berth license", to: "mooring permit", in: pair), pair)
    }

    func testAmbiguousOrOppositeAnswersDoNotSuggestSynonyms() {
        let answers = [(question: savedQuestion, answer: savedAnswer),
                       (question: "When does the fishing pass expire?", answer: savedAnswer)]
        let heard = [(question: askedQuestion, reply: savedAnswer)]
        XCTAssertTrue(PersonalVocabulary.suggestions(missed: heard, saved: answers).isEmpty)
        let negative = [(question: "When does the berth license not expire?", reply: savedAnswer)]
        XCTAssertTrue(PersonalVocabulary.suggestions(missed: negative, saved: [answers[0]]).isEmpty)
    }

    func testSpeechRecognitionHearsListedTerms() {
        defer { PersonalVocabulary.current = .empty }
        PersonalVocabulary.current = PersonalVocabulary("Harbor Hall\n" + pair)
        let phrases = SpeechVocabulary.phrases(texts: [])
        XCTAssertTrue(phrases.contains("Harbor Hall"))
        XCTAssertTrue(phrases.contains("mooring permit"))
        XCTAssertTrue(phrases.contains("berth license"))
    }
}
