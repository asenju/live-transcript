import Foundation
import XCTest
@testable import TranscriptCore

final class AnswerPrivacyTests: XCTestCase {
    func testRevealIsForOneActiveCardAndNeverForOverlay() {
        var privacy = AnswerPrivacy()
        let first = UUID(), second = UUID()
        XCTAssertFalse(privacy.canShow(first, active: true, overlay: false))
        privacy.reveal(first)
        XCTAssertTrue(privacy.canShow(first, active: true, overlay: false))
        XCTAssertFalse(privacy.canShow(first, active: false, overlay: false))
        XCTAssertFalse(privacy.canShow(first, active: true, overlay: true))
        XCTAssertFalse(privacy.canShow(second, active: true, overlay: false))
        XCTAssertFalse(AnswerPrivacy().canShow(first, active: true, overlay: false))
        privacy.hide()
        XCTAssertFalse(privacy.canShow(first, active: true, overlay: false))
    }

    func testProtectPersonalAndLinkedEvidenceIncludingPendingAndMixedSources() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        defer { try? FileManager.default.removeItem(at: file) }
        try "## Prepared answers\n### When can vendors move in?\nFriday after inspection."
            .write(to: file, atomically: true, encoding: .utf8)
        let source = try LocalNoteSource(reading: file)
        let linked = try XCTUnwrap(source.answers.first?.source)
        let prep = MeetingNoteSource(id: "meeting-notes", title: "Agenda", heading: "", text: "Setup", url: file)
        XCTAssertFalse(AnswerPrivacy.requiresReveal(personal: false, match: prep, evidence: [prep], local: [], pending: []))
        XCTAssertTrue(AnswerPrivacy.requiresReveal(personal: true, match: nil, evidence: [], local: [], pending: []))
        XCTAssertTrue(AnswerPrivacy.requiresReveal(personal: false, match: linked, evidence: [], local: [], pending: []))
        XCTAssertTrue(AnswerPrivacy.requiresReveal(personal: false, match: prep, evidence: [prep, linked], local: [], pending: []))
        XCTAssertTrue(AnswerPrivacy.requiresReveal(personal: false, match: nil, evidence: [], local: [linked], pending: []))
        XCTAssertTrue(AnswerPrivacy.requiresReveal(personal: false, match: nil, evidence: [], local: [], pending: [linked]))
    }
}
