import XCTest
@testable import TranscriptCore

final class TranscriptRevisionTests: XCTestCase {
    private func extract(_ text: String) throws -> PersonalAnswerDraft {
        let items = PersonalAnswerLibrary.extract(text, title: "Visit", source: .granolaConnected)
        XCTAssertEqual(items.count, 1)
        return try XCTUnwrap(items.first)
    }

    func testCorrectionAsStandaloneSentencePreservesScope() throws {
        let result = try extract("""
        System audio: How many places are available?
        Microphone: There are twelve places.
        System audio: Right.
        Microphone: Correction. There are seven places until the gate opens.
        """)
        XCTAssertEqual(result.answer, "There are seven places until the gate opens.")
        XCTAssertEqual(result.lines, [1, 2, 4])
        let incomplete = try extract("Visitor: When can we start?\nHost: In May if approved.\nHost: Correction. In July.")
        XCTAssertTrue(incomplete.isOpen)
    }

    func testRetractionAfterStatementReplacesObsoleteTime() throws {
        let result = try extract("""
        System audio: When does the shop open?
        Microphone: It opens at eight.
        System audio: My copy is out of date.
        Microphone: That was the old schedule.
        Microphone: The new opening time is nine starting in May.
        """)
        XCTAssertEqual(result.question, "When does the shop open?")
        XCTAssertEqual(result.lines, [1, 2, 3, 4, 5])
        XCTAssertEqual(result.answer, "The new opening time is nine starting in May.")
        let withdrawn = try extract("Visitor: When do we open?\nGuide: At eight.\nVisitor: I see a different time.\nGuide: That was the old schedule.")
        XCTAssertTrue(withdrawn.isOpen)
    }

    func testUnconfirmedAnswerAfterObjectionIsWithheld() throws {
        for reply in ["I cannot tell which one applies yet.", "I haven’t verified the setting.", "We have not checked it."] {
            let text = "Visitor: What is the confirmed limit?\nHost: The example says twenty.\nVisitor: The account shows ten.\nHost: " + reply
            let result = try extract(text)
            XCTAssertTrue(result.isOpen)
            XCTAssertEqual(result.answer, "")
            XCTAssertEqual(result.lines, [1, 2, 3, 4])
        }
    }

    func testUnrelatedStatementDoesNotAttachAnotherTopic() throws {
        let result = try extract("Visitor: How many rooms are open?\nGuide: All four are open.\nVisitor: Moving on to the kitchen.\nGuide: We have not checked it.")
        XCTAssertEqual(result.answer, "All four are open.")
        XCTAssertEqual(result.lines, [1, 2])
    }

    func testCorrectionAcrossLineBreaksDoesNotRemoveAnExpiry() throws {
        let original = "Visitor: How many visitors?\nHost: Ten per day.\nHost: Correction."
        let unresolved = try extract(original)
        XCTAssertTrue(unresolved.isOpen)
        let amended = try extract(original + "\nHost: Five per day.")
        XCTAssertEqual(amended.answer, "Five per day.")
        let dropped = try extract("Visitor: What is the limit?\nHost: Five until June.\nHost: Correction. Ten.")
        XCTAssertTrue(dropped.isOpen)
    }

    func testExplicitChangeAcrossDifferentKindsOfEvidence() throws {
        let excerpt = """
        Guest: What is the current speed?
        Guide: The belt runs at ten metres per minute.
        Guest: I have a different reading.
        Guide: That was our initial calibration.
        Guide: The revised speed is seven metres per minute.
        """
        let item = try extract(excerpt)
        XCTAssertEqual(item.answer, "The revised speed is seven metres per minute.")
        XCTAssertEqual(item.excerpt, excerpt)
    }
}
