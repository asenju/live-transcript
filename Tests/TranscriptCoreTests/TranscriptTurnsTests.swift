import XCTest
@testable import TranscriptCore

final class TranscriptTurnsTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000)
    private func line(_ seconds: TimeInterval, _ source: String?) -> Segment {
        Segment(text: "Line", timestamp: start.addingTimeInterval(seconds), source: source)
    }

    func testLabelsOnlySpeakerChanges() {
        let lines = [line(0, "You · microphone"), line(5, "You · microphone"),
                     line(9, "Other side · Mac audio"), line(14, "Other side · Mac audio"), line(20, "You · microphone")]
        XCTAssertEqual(TranscriptTurns.starts(in: lines), [lines[0].id, lines[2].id, lines[4].id])
    }

    func testLongTurnIsLabeledAgainAfterTheInterval() {
        let lines = [0, 60, 119, 120, 200, 240].map { line($0, "You · microphone") }
        XCTAssertEqual(TranscriptTurns.starts(in: lines), [lines[0].id, lines[3].id, lines[5].id])
    }

    func testOlderSourceLabelsCountAsTheSameSide() {
        let lines = [line(0, "Microphone"), line(5, "You · microphone"), line(8, nil)]
        XCTAssertEqual(TranscriptTurns.starts(in: lines), [lines[0].id, lines[2].id])
        XCTAssertTrue(TranscriptTurns.starts(in: []).isEmpty)
    }
}
