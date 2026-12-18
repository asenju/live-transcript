import Foundation
import XCTest
@testable import TranscriptCore

final class SourceTruthTests: XCTestCase {
    private let old = Date(timeIntervalSince1970: 1_750_000_000)
    private let permit = "Who approves the permit?"
    private let official = "The licensing board approves the permit."
    private let deadline = "How long is the inspection?"
    private let duration = "The inspection takes two days."

    private func row(_ q: String, _ a: String, source: PersonalAnswerSource = .granolaConnected) throws -> PersonalAnswer {
        let draft = PersonalAnswerDraft(question: q, answer: a, excerpt: a, title: "Source",
                                        source: source, date: old, partial: false)
        return try XCTUnwrap(PersonalAnswer.indexed(draft, owner: UUID(), note: "Prior evidence"))
    }

    private func prep(_ q: String, _ a: String) -> MeetingNoteSource {
        MeetingNoteSource(id: "current", title: "Current brief", heading: q, text: a, url: URL(fileURLWithPath: "/brief"))
    }

    func testCheckoutDoesNotEstablishProductionAndDoesNotHideIndependentAnswer() throws {
        let question = "What is the production request timeout?"
        let code = "The local code sets the production request timeout to 30 seconds. Verify the deployed value."
        let index = PersonalAnswerIndex([try row(question, code, source: .github), try row(deadline, duration)])
        let reply = try XCTUnwrap(index.reply(question + " " + deadline))
        XCTAssertEqual(reply.text, duration)
        XCTAssertEqual(reply.gaps, [String(question.dropLast())])
        XCTAssertEqual(reply.saved.count, 2)
        XCTAssertNotNil(reply.caveat)
        let raw = "What is the default request timeout?"
        let local = "The local code sets the default request timeout to 30 seconds. Verify the deployed value."
        let defaults = PersonalAnswerIndex([try row(raw, local, source: .github)])
        XCTAssertEqual(defaults.reply(raw)?.text, local)
    }

    func testPastProductionAnswerNeedsExplicitCurrentEvidence() throws {
        let ask = "What is the request timeout in production?"
        let stale = "The production request timeout is 30 seconds."
        let index = PersonalAnswerIndex([try row(ask, stale)])
        XCTAssertNil(index.reply(ask)?.text)
        for line in [stale, "The default request timeout is 60 seconds. Verify the deployed value.",
                     "We plan to use 60 seconds in production."] {
            let result = index.reply(ask) { _ in (self.prep(ask, line), line == stale ? nil : self.old.addingTimeInterval(3*86400), false) }
            XCTAssertNil(result?.text)
            XCTAssertEqual(result?.gaps, [ask])
        }
        let live = "The production request timeout is 60 seconds."
        let current = index.reply(ask) { _ in (self.prep(ask, live), self.old.addingTimeInterval(3*86400), false) }
        XCTAssertEqual(current?.text, live)
    }

    func testProductionQuestionsStillCheckedWhenOnlyMeetingPrepIsAvailable() throws {
        let index = PersonalAnswerIndex([])
        let q = "What is the deployed API timeout?"
        let code = prep(q, "The default API timeout is 60 seconds. Verify the deployed value.")
        let inspection = prep(deadline, duration)
        XCTAssertNil(index.reply(deadline))
        XCTAssertEqual(index.reply(q)?.gaps, [q])
        let reply = try XCTUnwrap(index.reply(deadline + " " + q) { part in
            (part.contains("inspection") ? inspection : code, self.old, false)
        })
        XCTAssertEqual(reply.text, duration)
        XCTAssertEqual(reply.gaps, [q])
        XCTAssertNotNil(reply.caveat)
        let explicit = prep(q, "The deployed API timeout is 15 seconds.")
        XCTAssertEqual(index.reply(q) { _ in (explicit, self.old, false) }?.text, explicit.text)
    }

    func testWholeConversationCannotDisplaceIndependentPrepOnDeploymentQuestion() throws {
        let deployment = "What is the deployed API timeout?"
        for prefix in ["", String(repeating: "We reviewed the schedule for the region. ", count: 16)] {
            let request = prefix + deadline + " " + deployment
            let past = try row(request, "Two days, and the timeout is 25 seconds.")
            let index = PersonalAnswerIndex([past])
            let result = try XCTUnwrap(index.reply(request) { part in
                part.contains("inspection") ? (self.prep(self.deadline, self.duration), self.old, false) : nil
            })
            XCTAssertEqual(result.text, duration)
            XCTAssertEqual(result.gaps, [deployment])
        }
    }

    func testUnconfirmedDeploymentClaimsAndFutureDatesStayOpen() throws {
        let q = "What is our API rate limit in prod?"
        let value = "Our production API rate limit is 300 requests per minute."
        let index = PersonalAnswerIndex([try row(q, value)])
        for date in [old.addingTimeInterval(-86400), Date().addingTimeInterval(86400)] {
            XCTAssertNil(index.reply(q) { _ in (self.prep(q, value), date, false) }?.text)
        }
        for line in ["We expect production to use 300 requests per minute.",
                     "Last year the production limit was 300 requests per minute.",
                     "The production rate limit is uncertain.",
                     "The rate limit is 300 requests. What about production?",
                     "The team doesn't know what is deployed."] {
            XCTAssertFalse(PersonalAnswerIndex.supportsDeployment(line))
        }
        XCTAssertTrue(PersonalAnswerIndex.supportsDeployment(value))
        let unrelated = prep("Is the API available?", "The API is available in production.")
        XCTAssertNil(PersonalAnswerIndex([]).reply(q) { _ in (unrelated, self.old, false) }?.text)
        XCTAssertTrue(PersonalAnswerIndex.requiresDeploymentEvidence("Is that running in production?"))
        XCTAssertFalse(PersonalAnswerIndex.requiresDeploymentEvidence("How much did production increase?"))
    }

    func testSameDayConflictAndMissingDatesCannotBeOverridden() throws {
        let current = prep(permit, official)
        let unknown = PersonalAnswerDraft(question: permit, answer: "The clerk approves the permit.",
                                          excerpt: "The clerk approves the permit.", title: "Transcript", source: .granolaConnected)
        let undated = try XCTUnwrap(PersonalAnswer.indexed(unknown, owner: UUID(), note: "Past reply"))
        XCTAssertNil(PersonalAnswerIndex([undated]).reply(permit) { _ in (current, self.old, false) }?.text)
        let earlier = try row(permit, "The clerk approves the permit.")
        XCTAssertNil(PersonalAnswerIndex([earlier]).reply(permit) { _ in (current, self.old.addingTimeInterval(1), false) }?.text)
    }

    func testNewerFileCannotOverruleCodeByModificationDate() throws {
        let q = "What is the max upload size?"
        let code = try row(q, "The local code sets the max upload size to 25 MB.", source: .github)
        let current = prep(q, "The max upload size is 100 MB.")
        let index = PersonalAnswerIndex([code])
        let reply = try XCTUnwrap(index.reply(q) { _ in (current, self.old.addingTimeInterval(3*86400), false) })
        XCTAssertNil(reply.text)
        XCTAssertEqual(reply.gaps, [q])
        XCTAssertEqual(reply.current.count, 1)
    }

    func testOnlyNewerDatedPrepResolvesOldConversationConflict() throws {
        let index = PersonalAnswerIndex([try row(permit, "The superintendent approves the permit."),
                                         try row(permit, "The clerk approves the permit.")])
        let source = prep(permit, official)
        let fresh = try XCTUnwrap(index.reply(permit) { _ in (source, self.old.addingTimeInterval(3*86400), false) })
        XCTAssertEqual(fresh.text, official)
        XCTAssertEqual(fresh.saved.count, 2)
        XCTAssertEqual(fresh.current.count, 1)
        XCTAssertNotNil(fresh.caveat)
        XCTAssertNil(index.reply(permit) { _ in (source, nil, false) }?.text)
        XCTAssertNil(index.reply(permit) { _ in (source, self.old, false) }?.text)
        XCTAssertNil(index.reply(permit) { _ in (source, self.old.addingTimeInterval(3*86400), true) }?.text)
    }

    func testParaphraseCannotSuppressConflictingSourceOrSwapScope() throws {
        let single = PersonalAnswerIndex([try row(permit, official)])
        XCTAssertEqual(single.reply("Who has the final say on the permit?")?.text, official)
        XCTAssertNil(single.reply("Who has the final say on the permit renewal?"))
        let q = "What is the max upload size?"
        let code = try row(q, "The local code sets the max upload size to 25 MB.", source: .github)
        let interview = try row("What is the maximum upload size?", "We allow 100 MB.")
        let paired = PersonalAnswerIndex([code, interview])
        for ask in [q, interview.draft.question] {
            let reply = try XCTUnwrap(paired.reply(ask))
            XCTAssertNil(reply.text)
            XCTAssertEqual(reply.saved.count, 2)
            XCTAssertEqual(reply.gaps, [ask])
        }
        XCTAssertNil(paired.reply("What is the minimum upload size?"))
        let prior = try row("Who approves the permit before inspection?", official)
        XCTAssertNil(PersonalAnswerIndex([prior]).reply("Who approves the permit after inspection?"))
    }

    func testUnsourcedDomainCannotCrossIntoNamedExternalAccountByTitle() {
        let title = "Annual compliance briefing"
        let doc = ConnectedAnswers.Document(identifier: "old", updated: old, source: .granolaConnected,
                                             title: title, eventID: "original", drafts: [])
        var event = ScheduledMeeting(id: "other", title: title, start: old, end: old, calendarTitle: "",
                                     attendeeEmails: ["member@different.invalid"])
        XCTAssertFalse(doc.applies(to: UUID(), title: title, event: event, project: title))
        event.sourceEventIDs = ["original"]
        XCTAssertTrue(doc.applies(to: UUID(), title: title, event: event, project: nil))
    }
}
