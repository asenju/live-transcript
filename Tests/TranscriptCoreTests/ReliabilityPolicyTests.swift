import XCTest
@testable import TranscriptCore

final class ReliabilityPolicyTests: XCTestCase {
    func testBackoffDoublesCapsAndResets() {
        var backoff = RetryBackoff(base: 2, maximum: 60)
        XCTAssertEqual([backoff.failed(), backoff.failed(), backoff.failed(), backoff.failed(), backoff.failed(), backoff.failed(), backoff.failed()],
                       [2, 4, 8, 16, 32, 60, 60])
        backoff.succeeded()
        XCTAssertEqual(backoff.failed(), 2)
    }
    func testSaveCoalescingAllowsOneSavePerInterval() {
        let start = Date(timeIntervalSince1970: 1_000)
        var policy = SaveCoalescingPolicy(interval: 1.5)
        XCTAssertEqual(policy.changeRequested(at: start), 0)
        XCTAssertNil(policy.changeRequested(at: start))
        policy.saved(at: start)
        XCTAssertEqual(policy.changeRequested(at: start.addingTimeInterval(0.5)), 1)
        XCTAssertNil(policy.changeRequested(at: start.addingTimeInterval(0.9)))
        XCTAssertNil(policy.changeRequested(at: start.addingTimeInterval(1.4)))
        policy.saved(at: start.addingTimeInterval(1.5))
        XCTAssertEqual(policy.changeRequested(at: start.addingTimeInterval(20)), 0)
        XCTAssertTrue(policy.isScheduled)
    }
    func testSaveIntervalHasAFloor() {
        XCTAssertEqual(SaveCoalescingPolicy(interval: 0).interval, 0.2)
        XCTAssertEqual(SaveCoalescingPolicy(interval: 5).interval, 5)
    }
    func testBacklogCountsOverflowInsteadOfDroppingSilently() {
        var backlog = AnalysisBacklog(capacity: 3)
        let segments = (0..<5).map { Segment(text: "Segment \($0)") }
        segments.forEach { backlog.enqueue($0) }
        backlog.enqueue(segments[4])
        XCTAssertEqual(backlog.count, 3)
        XCTAssertEqual(backlog.skipped, 2)
        XCTAssertEqual(backlog.popFirst()?.id, segments[2].id)
        backlog.clearSkipped()
        XCTAssertEqual(backlog.skipped, 0)
    }
    func testFailedSegmentsRetryAtTheFrontThenCountAsSkipped() {
        var backlog = AnalysisBacklog()
        let first = Segment(text: "First"), second = Segment(text: "Second")
        backlog.enqueue(first); backlog.enqueue(second)
        let taken = backlog.popFirst()!
        XCTAssertTrue(backlog.retryLater(taken, maxAttempts: 2))
        XCTAssertEqual(backlog.popFirst()?.id, first.id)
        XCTAssertFalse(backlog.retryLater(first, maxAttempts: 2))
        XCTAssertEqual(backlog.skipped, 1)
        XCTAssertEqual(backlog.popFirst()?.id, second.id)
        XCTAssertNil(backlog.popFirst())
    }
    func testBacklogRunsInParallelOnlyWhenItBuildsUp() {
        var backlog = AnalysisBacklog()
        for index in 0..<3 { backlog.enqueue(Segment(text: "Line \(index)")) }
        XCTAssertEqual(backlog.parallelism(), 1)
        backlog.enqueue(Segment(text: "Line 4"))
        XCTAssertEqual(backlog.parallelism(), 3)
        backlog.removeAll()
        XCTAssertTrue(backlog.isEmpty)
    }
}
