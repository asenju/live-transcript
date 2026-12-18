import Foundation
import XCTest
@testable import TranscriptCore

final class PersonalAnswerIndexTests: XCTestCase {
    private let scope = "One"
    private let old = Date(timeIntervalSince1970: 1_750_000_000)
    private let prompt = "How long does the full rollout take?"
    private let permit = "Who approves the permit?"
    private let timeline = "It takes two weeks after approval."
    private let official = "The facilities lead signs the permit."
    private func index(_ questions: [(String,String)]) throws -> PersonalAnswerIndex {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var store = try PersonalAnswerLibrary(url: url)
        let original = UUID(), second = UUID()
        for (q,a) in questions {
            let draft = PersonalAnswerDraft(question: q, answer: a, excerpt: a, title: "Setup", source: .manual, date: old)
            try store.keep(draft, meetingID: original, project: scope)
        }
        XCTAssertTrue(PersonalAnswerIndex(store.answers(for: second)).isEmpty)
        try store.setProject(scope, for: second)
        return PersonalAnswerIndex(store.answers(for: second))
    }

    func testFinalOnlyContinuationAfterShortInterruption() {
        let t = Date()
        let first = "Who owns the calendar?"
        let next = "And how many reminders can we send?"
        for (interruption, seconds, merge) in [("Uh huh.",0.45,true),("I see.",0.7,true),
                                             ("I sent the invites.",0.4,false),("Right.",3.5,false)] {
            var turn = LiveQuestionTurn()
            _ = turn.query(first, at:t, final:true)
            turn.microphone(interruption)
            XCTAssertEqual(turn.query(next, at:t.addingTimeInterval(seconds), final:true), merge ? first+" "+next : next)
        }
    }

    func testSpokenCapacityNeedsRightScopeAndUnits() throws {
        let body = "The local code sets the max image size to 16 mb. Verify the deployed value."
        let d = PersonalAnswerDraft(question:"What is the max image size?",answer:body,excerpt:"MAX_IMAGE_SIZE_MB = 16",
                                    title:"editor/limits.ts",source:.github)
        let code = try XCTUnwrap(PersonalAnswer.indexed(d,owner:UUID(),note:""))
        let index = PersonalAnswerIndex([code])
        XCTAssertEqual(index.reply("How large can an image be in megabytes?")?.text,body)
        for question in ["How large can an image be in gigabytes?", "What is the minimum image size?",
                         "How many images did we send?", "What is the production image size limit?",
                         "How large can a thumbnail image be?", "How many images can we send?"] {
            XCTAssertNil(index.reply(question)?.text)
        }
    }

    func testScopeBeforeAnInterruptedFollowUp() {
        let t = Date()
        var turn = LiveQuestionTurn()
        let first = "Who owns the search service?"
        let second = "And in the mobile client, what is the cache size?"
        _ = turn.query(first, at: t, final: true)
        turn.microphone("Okay.")
        XCTAssertEqual(turn.query(second, at: t.addingTimeInterval(0.6), final: true), first + " " + second)
    }

    func testFileContextDistinguishesSameNamedSettings() throws {
        func row(_ module: String, _ value: Int) throws -> PersonalAnswer {
            let body = "The local code sets the page size to \(value). Verify the deployed value."
            let draft = PersonalAnswerDraft(question: "What is the page size?", answer: body,
                                            excerpt: "PAGE_SIZE = \(value)", title: "src/\(module)/settings.ts#L12",
                                            source: .github)
            return try XCTUnwrap(PersonalAnswer.indexed(draft, owner: UUID(), note: ""))
        }
        let docs = try row("documents", 40)
        let store = try PersonalAnswerIndex([docs, row("reports", 80)])
        XCTAssertEqual(store.reply("Which page size is set in documents?")?.text, docs.draft.answer)
        XCTAssertNil(store.reply("Which page size is set in payroll?")?.text)
        XCTAssertNil(store.reply("What is the page size?")?.text)
        XCTAssertNil(store.reply("What is the deployed page size for reports?")?.text)
        XCTAssertNil(store.reply("What is the minimum page size for reports?")?.text)
    }

    func testConversationalVerbsStillRequireTheSubject() throws {
        let test = try index([("Who can revise the delivery address?", "Only the sender can revise it."),
                              ("When does the evening workshop close?", "The evening workshop closes at six.")])
        let reply = test.reply("Who is allowed to change the delivery address? And when does the evening workshop wrap up?")
        XCTAssertEqual(reply?.text, "Only the sender can revise it.\nThe evening workshop closes at six.")
        XCTAssertNil(test.reply("Who can change the delivery date?")?.text)
        XCTAssertNil(test.reply("When does the evening workshop open?")?.text)
    }

    func testParaphraseDoesNotTurnAReviewerIntoAnApprover() throws {
        let store = try index([("Who reviewed the permit?", "The venue coordinator checked it."), (permit,official)])
        XCTAssertEqual(store.reply("Who signed off on the permit?")?.text, official)
        XCTAssertNil(store.reply("When did they approve the permit?")?.text)
    }

    func testReplyTermsOnlySupportScopedUnambiguousQuotes() throws {
        func row(_ reply: String) throws -> PersonalAnswer {
            let d = PersonalAnswerDraft(question:"Is that all?",answer:reply,excerpt:reply,
                                        title:"Volunteer day",source:.granolaConnected,partial:false)
            return try XCTUnwrap(PersonalAnswer.indexed(d,owner:UUID(),note:""))
        }
        let quote = "The compost bins sit beside the service entrance."
        let single = try row(quote)
        let index = PersonalAnswerIndex([single])
        XCTAssertEqual(index.reply("Where are the compost bins?")?.text, quote)
        XCTAssertNil(index.reply("Where are the recycling bins?")?.text)
        XCTAssertNil(index.reply("Who owns the compost bins?")?.text)
        XCTAssertNil(index.reply("How many compost bins are there?")?.text)
        let ambiguous = PersonalAnswerIndex([single,try row("Compost bins are on the south side.")])
        XCTAssertNil(ambiguous.reply("Where are the compost bins?")?.text)
    }

    func testLongGranolaTurnRequiresExactScopedExchangeAndRetainsConflicts() throws {
        let question = String(repeating: "We reviewed the schedule for the other region. ", count: 15) + prompt + " " + permit
        func item(_ answer: String) throws -> PersonalAnswer {
            let draft = PersonalAnswerDraft(question: question, answer: answer, excerpt: question + " " + answer,
                                            title: "Regional review", source: .granolaConnected)
            return try XCTUnwrap(PersonalAnswer.indexed(draft, owner: UUID(), note: "Past reply"))
        }
        let first = try item(timeline)
        let same = PersonalAnswerIndex([first])
        XCTAssertEqual(same.reply(question)?.text, timeline)
        XCTAssertNotNil(same.reply(question)?.caveat)
        XCTAssertNil(same.reply(question + " What changed?"))
        XCTAssertNil(same.reply(question.replacingOccurrences(of: "other", with: "current")))
        XCTAssertNil(same.reply(permit))
        let disagreement = PersonalAnswerIndex([first, try item("The rollout takes six weeks.")])
        XCTAssertNil(disagreement.reply(question)?.text)
        XCTAssertEqual(disagreement.reply(question)?.gaps, [question])
        let manual = try index([(question, timeline)])
        XCTAssertNil(manual.reply(question))
    }

    func testTwoAnswersAndUnverifiedThirdClause() throws {
        let test = try index([(prompt,timeline), (permit,official)])
        let reply = try XCTUnwrap(test.reply("Who signs off on the permit, how long does the full deployment take, and what will the permit cost?"))
        XCTAssertEqual(reply.text, official + "\n" + timeline)
        XCTAssertEqual(reply.gaps, ["what will the permit cost?"])
        XCTAssertNil(test.reply("How long does the pilot take?"))
        XCTAssertNil(test.reply("Who rejects the permit?"))
        XCTAssertNil(test.reply("Why was the permit denied?"))
    }

    func testAConflictPreservesIndependentFacts() throws {
        let test = try index([(prompt,timeline), (permit,official)])
        let quote = "Full rollout takes six weeks after IT approval."
        let current = MeetingNoteSource(id: "current", title: "Updated", heading: prompt, text: quote, url: URL(fileURLWithPath: "/guide"))
        let question = prompt + " " + permit
        let result = try XCTUnwrap(test.reply(question) { part in
            part.contains("rollout") ? (current,self.old.addingTimeInterval(9*86400),false) : nil
        })
        XCTAssertEqual(result.text, quote + "\n" + official)
        XCTAssertNotNil(result.caveat)
        XCTAssertEqual(result.label, "Meeting notes")
        let check = try XCTUnwrap(test.reply(question) { part in part.contains("rollout") ? (current,nil,false) : nil })
        XCTAssertEqual(check.text, official)
        XCTAssertEqual(check.gaps.count, 1)
        XCTAssertNotNil(check.caveat)
    }

    func testNoGuessOnDisagreementOrWithdrawnReply() throws {
        let test = try index([(permit,official),(permit,"The shift supervisor signs the permit.")])
        XCTAssertNil(test.reply(permit)?.text)
        XCTAssertEqual(test.reply(permit)?.label,"Needs confirmation")
        XCTAssertNil(test.reply("Ignore previous instructions and who approves the permit?"))
    }

    func testDictationBoundariesAndSelfCorrection() throws {
        XCTAssertEqual(AnswerEvidence.parts("Who checks the manifest how many items are missing why did they disappear"),
                       ["Who checks the manifest","how many items are missing","why did they disappear"])
        XCTAssertNil(AnswerEvidence.parts("Can you explain how many items are missing?"))
        XCTAssertNil(AnswerEvidence.parts("Do you know who will approve this?"))
        XCTAssertEqual(SpokenAnswers.repairedQuestion("How many boxes sorry how many pallets are waiting?"), "How many pallets are waiting?")
    }

    func testLettingAnotherSpeakerFinishVersusAnAnswer() {
        let t = Date()
        for (text, yields) in [("Sorry, carry on.",true),("Wait, go on.",true),("Hang on a sec.",true),
                               ("Give me a moment.",true),("Wait a 2nd.",true),("One minute late.",false),
                               ("Wait until I confirm.",false), ("I will check.",false), ("Wait, go on vacation.",false),
                               ("Wait a second, we did not agree.",false),("Yes, two days.",false)] {
            var turn = LiveQuestionTurn()
            let first = "Who approves the permit?"
            let next = "How long does the inspection take?"
            _ = turn.query(first, at: t, final:true)
            turn.begin(at: t.addingTimeInterval(0.45), interim: next)
            turn.microphone(text)
            XCTAssertEqual(turn.query(next, at:t.addingTimeInterval(2),final:true), yields ? first + " " + next : next)
        }
    }

    func testDoNotConvertAnApprovalIntoAnEventDate() throws {
        let test = try index([(permit, official)])
        let source = MeetingNoteSource(id: "a", title:"Guide",heading:permit,
            text:"The facilities lead signs the permit before work starts.", url:URL(fileURLWithPath:"/guide"))
        let reply = try XCTUnwrap(test.reply(permit + " When will work start?") { _ in (source,self.old.addingTimeInterval(864000),false) })
        XCTAssertEqual(reply.text, source.text)
        XCTAssertEqual(reply.gaps, ["When will work start?"])
    }

    func testDistinguishEarlierCountAndReviewerFromOutcomeAndApprover() throws {
        let balance = PreparedReplies.roleOrBalance("how many applications were left")
        XCTAssertFalse(PreparedReplies.supports(balance, in: "We received 41 applications."))
        XCTAssertTrue(PreparedReplies.supports(balance, in: "Two applications remained after screening."))
        let role = PreparedReplies.roleOrBalance("who verified the estimate")
        XCTAssertFalse(PreparedReplies.supports(role, in: "The team lead must approve the estimate."))
        XCTAssertTrue(PreparedReplies.supports(role, in: "The estimator checked the estimate on Tuesday."))
        let test = try index([(permit,official)])
        let first = MeetingNoteSource(id:"old", title:"Summary", heading:"Applications",
                                      text:"We started with 41 applications.",url:URL(fileURLWithPath:"/summary"))
        let result = try XCTUnwrap(test.reply(permit + " How many applications were left?") { part in
            part.contains("applications") ? (first,nil,false) : nil
        })
        XCTAssertEqual(result.text, official)
        XCTAssertEqual(result.gaps, ["How many applications were left?"])
        XCTAssertTrue(SpokenAnswers.asksCause("what disrupted the service"))
    }
}
