import XCTest
@testable import TranscriptCore

final class MeetingSearchTests: XCTestCase {
    func testTrailingStopWordDoesNotReopenAPrefixMatch() {
        let index = MeetingSearchIndex(records: [
            MeetingRecord(title: "Plan for Friday"),
            MeetingRecord(title: "Planet survey")
        ])

        XCTAssertEqual(index.search("plan").count, 2)
        XCTAssertEqual(index.search("plan ").map(\.meetingTitle), ["Plan for Friday"])
        XCTAssertEqual(index.search("plan for").map(\.meetingTitle), ["Plan for Friday"])
    }
}
