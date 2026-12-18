import XCTest
@testable import TranscriptCore

final class AssistantUpdateInboxTests: XCTestCase {
    func testDuplicateReceiptKeepsOriginalTimestamp() {
        let firstDate = Date(timeIntervalSince1970: 100)
        var inbox = AssistantUpdateInbox()

        XCTAssertTrue(inbox.receive(itemID: "q1", kind: .answer, at: firstDate))
        XCTAssertFalse(inbox.receive(itemID: "q1", kind: .answer, at: Date(timeIntervalSince1970: 200)))

        XCTAssertEqual(inbox.items, [AssistantUpdate(itemID: "q1", kind: .answer, createdAt: firstDate)])
    }

    func testSameItemCanHaveIndependentKinds() {
        var inbox = AssistantUpdateInbox()
        let date = Date(timeIntervalSince1970: 100)

        XCTAssertTrue(inbox.receive(itemID: "q1", kind: .answer, at: date))
        XCTAssertTrue(inbox.receive(itemID: "q1", kind: .followUp, at: date.addingTimeInterval(1)))
        XCTAssertEqual(inbox.count(for: .answer), 1)
        XCTAssertEqual(inbox.count(for: .followUp), 1)
        XCTAssertTrue(inbox.contains(itemID: "q1", kind: .answer))
        XCTAssertTrue(inbox.contains(itemID: "q1", kind: .followUp))
    }

    func testMarkingOneUpdateReadLeavesOthersUnread() {
        var inbox = AssistantUpdateInbox()
        _ = inbox.receive(itemID: "q1", kind: .answer, at: Date(timeIntervalSince1970: 1))
        _ = inbox.receive(itemID: "q2", kind: .answer, at: Date(timeIntervalSince1970: 2))
        _ = inbox.receive(itemID: "q1", kind: .followUp, at: Date(timeIntervalSince1970: 3))

        inbox.markRead(itemID: "q1", kind: .answer)

        XCTAssertFalse(inbox.contains(itemID: "q1", kind: .answer))
        XCTAssertTrue(inbox.contains(itemID: "q2", kind: .answer))
        XCTAssertTrue(inbox.contains(itemID: "q1", kind: .followUp))
        XCTAssertEqual(inbox.items.count, 2)
    }

    func testItemsAreNewestFirstWithStableIDTieBreakAndDuplicateNormalization() {
        let sameDate = Date(timeIntervalSince1970: 10)
        let laterDate = Date(timeIntervalSince1970: 20)
        let inbox = AssistantUpdateInbox(items: [
            AssistantUpdate(itemID: "z", kind: .answer, createdAt: sameDate),
            AssistantUpdate(itemID: "b", kind: .followUp, createdAt: laterDate),
            AssistantUpdate(itemID: "a", kind: .answer, createdAt: sameDate),
            AssistantUpdate(itemID: "z", kind: .answer, createdAt: laterDate)
        ])

        XCTAssertEqual(inbox.items.map(\.id), ["followUp:b", "answer:a", "answer:z"])
        XCTAssertEqual(inbox.items.last?.createdAt, sameDate)
        XCTAssertEqual(inbox.newest?.id, "followUp:b")
    }

    func testRetainPrunesRecordsOutsideTheirKindSpecificSets() {
        var inbox = AssistantUpdateInbox(items: [
            AssistantUpdate(itemID: "keep-answer", kind: .answer, createdAt: Date(timeIntervalSince1970: 1)),
            AssistantUpdate(itemID: "remove-answer", kind: .answer, createdAt: Date(timeIntervalSince1970: 2)),
            AssistantUpdate(itemID: "keep-follow-up", kind: .followUp, createdAt: Date(timeIntervalSince1970: 3)),
            AssistantUpdate(itemID: "remove-follow-up", kind: .followUp, createdAt: Date(timeIntervalSince1970: 4))
        ])

        inbox.retain(answerIDs: ["keep-answer"], followUpIDs: ["keep-follow-up"])

        XCTAssertEqual(Set(inbox.items.map(\.id)), ["answer:keep-answer", "followUp:keep-follow-up"])
        XCTAssertEqual(inbox.count(for: .answer), 1)
        XCTAssertEqual(inbox.count(for: .followUp), 1)
    }

    func testCodableRoundTripPreservesInbox() throws {
        let inbox = AssistantUpdateInbox(items: [
            AssistantUpdate(itemID: "q1", kind: .answer, createdAt: Date(timeIntervalSince1970: 12.5)),
            AssistantUpdate(itemID: "q1", kind: .followUp, createdAt: Date(timeIntervalSince1970: 15.5))
        ])

        let data = try JSONEncoder().encode(inbox)
        let decoded = try JSONDecoder().decode(AssistantUpdateInbox.self, from: data)

        XCTAssertEqual(decoded, inbox)
    }

    func testEmptyInboxIsSafe() {
        let inbox = AssistantUpdateInbox()

        XCTAssertNil(inbox.newest)
        XCTAssertEqual(inbox.count(for: .answer), 0)
        XCTAssertEqual(inbox.count(for: .followUp), 0)
        XCTAssertFalse(inbox.contains(itemID: "missing", kind: .answer))
    }
}
