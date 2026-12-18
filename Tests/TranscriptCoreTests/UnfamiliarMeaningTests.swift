import Foundation
import CryptoKit
import XCTest
@testable import TranscriptCore

final class UnfamiliarMeaningTests: XCTestCase {
    private let event = "The guide reported a blackout on the display panel."
    private let reason = "The display panel went dark because a cable was loose."
    private let other = "A broken fan caused the ceiling alarm to sound."
    private let permission = "The curator must approve reopening after the electrical inspection."
    private let repair = "I installed a locking connector to secure the loose cable."
    private let unrelated = "I redesigned the gallery entrance to improve wheelchair access."

    private func withBrief(_ test: (AnswerEvidenceIndex, LiveAnswerIndex) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("today/gallery.md")
        let body = [event, reason, other, permission, repair, unrelated].joined(separator: "\n")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(body.utf8).write(to: url)
        var doc = try PrepParser.parse(body, source: url)
        doc.automaticDigest = SHA256.hash(data: Data(body.utf8)).map { String(format: "%02x", $0) }.joined()
        let cards: [[String:Any]] = [
            ["line":1,"answer":event,"intents":["result","status"],"related":[2],
             "questions":["What did the guide notice?", "What was reported?", "What did the guide see?", "Which display failed?"],
             "cues":["guide","blackout","display","panel"]],
            ["line":2,"answer":reason,"intents":["why"],"related":[1],
             "questions":["Why was the panel dark?", "What caused the blackout?", "Why did the display fail?", "What caused the errors?"],
             "cues":["display","panel","cable","blackout"]],
            ["line":3,"answer":other,"intents":["why"],"related":[],
             "questions":["Why did the alarm sound?", "What failed overhead?", "What caused the noise?", "Which fan broke?"],
             "cues":["ceiling","fan","noise","alarm"]],
            ["line":4,"answer":permission,"intents":["who","condition"],"related":[],
             "questions":["Who approves reopening?", "Who signs off?", "Can we reopen?", "What is the prerequisite?"],
             "cues":["inspection","approval","curator","reopen"]],
            ["line":5,"answer":repair,"intents":["how"],"related":[],
             "questions":["What did you install?", "How did you secure the cable?", "Which connector did you choose?", "How did you repair the display?"],
             "cues":["connector","cable","locking","secure"]],
            ["line":6,"answer":unrelated,"intents":["how"],"related":[],
             "questions":["How did you improve access?", "Which door changed?", "What did you redesign?", "How did visitors enter?"],
             "cues":["entrance","wheelchair","access","gallery"]]
        ]
        let sidecar = try XCTUnwrap(SpokenAnswers.fileURL(for:doc))
        try FileManager.default.createDirectory(at:sidecar.deletingLastPathComponent(), withIntermediateDirectories:true)
        try JSONSerialization.data(withJSONObject:["version":1,"digest":doc.automaticDigest!,"cards":cards]).write(to:sidecar)
        var prep = MeetingPrep(sessionID:UUID())
        prep.documents = [doc]
        try test(AnswerEvidenceIndex(prep:prep,notes:"",references:[],history:[]), LiveAnswerIndex(prep:prep,notes:""))
    }

    func testSpokenFollowUpRequiresAnAdjacentVerifiedSubject() throws {
        try withBrief { index, live in
            for why in ["how did that come about", "what brought that on", "what do you attribute it to", "what was the reason for that"] {
                let question = "What did the guide report, " + why + ", and what was the repair cost?"
                let answer = try XCTUnwrap(index.guidance(for:question,using:live,match:live.match(question)))
                XCTAssertEqual(answer.reply, event + "\n" + reason)
                XCTAssertEqual(answer.unanswered, ["what was the repair cost?"])
                let broken = "What did the guide report, what was the repair cost, and " + why + "?"
                let reply = try XCTUnwrap(index.guidance(for:broken,using:live,match:live.match(broken)))
                XCTAssertEqual(reply.reply, event)
                XCTAssertEqual(reply.unanswered, ["what was the repair cost", why + "?"])
            }
        }
    }

    func testUnpunctuatedCausalFollowUpAndUnknownStaySeparate() {
        XCTAssertEqual(AnswerEvidence.parts("What did the guide report how did that come about and who called for help?"),
                       ["What did the guide report","how did that come about","who called for help?"])
        XCTAssertEqual(AnswerEvidence.parts("What did the guide report what brought that on and who called for help?"),
                       ["What did the guide report","what brought that on","who called for help?"])
        XCTAssertNil(AnswerEvidence.parts("Can you explain what brought that on?"))
        XCTAssertNil(AnswerEvidence.parts("Do you know how that came about?"))
    }

    func testConditionsNeedActualSupportAndCostsStaySeparate() throws {
        try withBrief { index, live in
            let prompt = "Who can approve reopening, under what conditions, and at what cost?"
            XCTAssertEqual(AnswerEvidence.parts(prompt), ["Who can approve reopening", "under what conditions", "at what cost?"])
            let supported = try XCTUnwrap(index.guidance(for:prompt,using:live,match:live.match(prompt)))
            XCTAssertEqual(supported.reply, permission)
            XCTAssertEqual(supported.unanswered, ["at what cost?"])
            let question = "What did the guide report, under what conditions, and for how long?"
            let missing = try XCTUnwrap(index.guidance(for:question,using:live,match:live.match(question)))
            XCTAssertEqual(missing.reply, event)
            XCTAssertEqual(missing.unanswered, ["under what conditions", "for how long?"])
        }
        XCTAssertNil(AnswerEvidence.parts("Can you explain under what conditions we reopen?"))
    }

    func testNamedAttributionAndApprovalNeedTheRequestedSubject() throws {
        try withBrief { index, live in
            for prompt in ["What do you attribute the blackout to?", "Where did the blackout stem from?", "What prompted the blackout?"] {
                XCTAssertEqual(index.guidance(for:prompt,using:live,match:live.match(prompt))?.reply, reason)
            }
            let follow = "What did the guide see, and who can approve a new security plan?"
            let result = try XCTUnwrap(index.guidance(for:follow,using:live,match:live.match(follow)))
            XCTAssertEqual(result.reply, event)
            XCTAssertEqual(result.unanswered, ["who can approve a new security plan?"])
            XCTAssertNil(index.guidance(for:"Where did the blackout take place?",using:live,match:nil)?.reply)
        }
    }

    func testPreventiveActionMustMatchTheImmediatelyPrecedingCause() throws {
        try withBrief { index, live in
            for action in ["what did you put in place to prevent that", "what did you personally introduce to stop it",
                           "what steps did you take to address this", "how did you keep it from happening again"] {
                let prompt = "Why was the panel dark, " + action + ", and how much did the repair cost?"
                let result = try XCTUnwrap(index.guidance(for:prompt,using:live,match:live.match(prompt)))
                XCTAssertEqual(result.reply, reason + "\n" + repair)
                XCTAssertEqual(result.unanswered, ["how much did the repair cost?"])
                let wrong = "Why did the alarm sound, and " + action + "?"
                let missing = try XCTUnwrap(index.guidance(for:wrong,using:live,match:live.match(wrong)))
                XCTAssertEqual(missing.reply, other)
                XCTAssertEqual(missing.unanswered, [action + "?"])
                XCTAssertNil(index.guidance(for:action + "?",using:live,match:nil)?.reply)
            }
        }
    }

    func testIndirectObservationAndVagueCauseStayDistinct() throws {
        try withBrief { index, live in
            XCTAssertEqual(index.guidance(for:"What caused the errors?",using:live,match:nil)?.reply, reason)
            XCTAssertNil(index.guidance(for:"What caused those errors?",using:live,match:nil)?.reply)
            for why in ["what caused that problem", "why was this happening", "what triggered the issue", "why did it get so bad"] {
                let prompt = "What caught the guide's eye on the display, and " + why + "?"
                let result = try XCTUnwrap(index.guidance(for:prompt,using:live,match:live.match(prompt)))
                XCTAssertEqual(result.reply, event + "\n" + reason)
                XCTAssertTrue(result.unanswered.isEmpty)
                let wrong = "Who approves reopening, and " + why + "?"
                let missing = try XCTUnwrap(index.guidance(for:wrong,using:live,match:live.match(wrong)))
                XCTAssertEqual(missing.unanswered, [why + "?"])
            }
        }
    }

    func testVagueCauseRefusesCompetingSourcesAndExplicitNewSubjects() throws {
        func row(_ question: String, _ reply: String) throws -> PersonalAnswer {
            let draft = PersonalAnswerDraft(question: question, answer: reply, excerpt: reply, title: "Site", source: .knowledge)
            return try XCTUnwrap(PersonalAnswer.indexed(draft, owner: UUID(), note: "Source"))
        }
        let observation = try row("What happened outside?", "The parking barrier stalled.")
        let cable = try row("What failed at the gate?", "The parking barrier stalled because the cable snapped.")
        let motor = try row("Why did the motor stop?", "The parking barrier stalled because the motor failed.")
        let prompt = "What happened outside, and what caused the errors?"
        XCTAssertEqual(PersonalAnswerIndex([observation,cable]).reply(prompt)?.text, observation.draft.answer + "\n" + cable.draft.answer)
        XCTAssertEqual(PersonalAnswerIndex([observation,cable,motor]).reply(prompt)?.gaps, ["what caused the errors?"])
        XCTAssertFalse(SpokenAnswers.asksPriorCause("what caused the scheduling errors"))
    }
}
