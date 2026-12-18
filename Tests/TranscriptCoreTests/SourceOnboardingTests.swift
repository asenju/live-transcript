import Foundation
import XCTest
@testable import TranscriptCore

final class SourceOnboardingTests: XCTestCase {
    func testPreviousSourcePreferencesDoNotGrantNewAccess() {
        guard !AppProfile.privateSetup else { return }
        let name = "source-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "calendar.connected")
        defaults.set(["old"], forKey: "meetingCalendarIDs")
        defaults.set(true, forKey: "sources.welcomeShown")
        defaults.set("/fictional/notes", forKey: "prep.dailyFolder")
        XCTAssertNil(defaults.object(forKey: PreferenceKey.calendarIDs))
        XCTAssertNil(defaults.object(forKey: PreferenceKey.dailyFolder))
        XCTAssertFalse(defaults.bool(forKey: PreferenceKey.calendarConnected))
        XCTAssertFalse(defaults.bool(forKey: SourceOnboarding.completionKey))
        SourceOnboarding.finish(in: defaults)
        XCTAssertTrue(defaults.bool(forKey: SourceOnboarding.completionKey))
        XCTAssertFalse(defaults.bool(forKey: PreferenceKey.calendarConnected))
        XCTAssertNil(defaults.object(forKey: PreferenceKey.dailyFolder))
    }

    func testExampleUsesFictionalNotesAndExactLines() throws {
        let questions = SourceOnboarding.questions
        XCTAssertEqual(questions.count, 2)
        let first = try XCTUnwrap(SourceOnboarding.sampleAnswer(to: questions[0]))
        XCTAssertEqual(first.source.title, "Harbor Hall")
        XCTAssertEqual(first.source.line, 3)
        XCTAssertEqual(first.source.text, "Friday after inspection.")
        XCTAssertEqual(first.source.url.scheme, "sample")
        let second = try XCTUnwrap(SourceOnboarding.sampleAnswer(to: questions[1]))
        XCTAssertEqual(second.source.title, first.source.title)
        XCTAssertEqual(second.source.line, 6)
        XCTAssertEqual(second.source.text, "The facilities lead signs off after inspection.")
        XCTAssertNil(SourceOnboarding.sampleAnswer(to: "Which color are the napkins?"))
    }

    func testDismissalPersistsWithoutConnectingAnySource() throws {
        let suite = "test.onboarding.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(defaults.bool(forKey: SourceOnboarding.completionKey))
        SourceOnboarding.finish(in: defaults)
        let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertTrue(reopened.bool(forKey: SourceOnboarding.completionKey))
        XCTAssertEqual(reopened.persistentDomain(forName: suite)?.count, 1)
        XCTAssertFalse(ConnectedAnswers.Settings().enabled)
    }
}
