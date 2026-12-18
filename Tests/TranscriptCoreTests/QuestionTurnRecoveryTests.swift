import XCTest
@testable import TranscriptCore

final class QuestionTurnRecoveryTests: XCTestCase {
    func testIncompletePreviewDoesNotDeclareAnUnknown() {
        let parts = ["which", "how many"]
        XCTAssertTrue(LiveQuestions.visibleGaps(parts, prompt: "Who approved it and which", interim: true).isEmpty)
        let complete = ["where can I submit the form?"]
        XCTAssertEqual(LiveQuestions.visibleGaps(complete, prompt: "Who approved it and where can I submit the form?", interim: true), complete)
        XCTAssertEqual(LiveQuestions.visibleGaps(complete, prompt: "Where can I submit the form", interim: false), complete)
    }
    func testPauseRequestsPendingWordOnlyAfterQuietOnCallerChannel() {
        let clipped = "What delayed the build and who can approve the"
        XCTAssertFalse(LiveQuestions.shouldRequestFinal(clipped, silentFor: 0.13))
        XCTAssertTrue(LiveQuestions.shouldRequestFinal(clipped, silentFor: 0.46))
        XCTAssertFalse(LiveQuestions.shouldRequestFinal("What if the", silentFor: 0.46))
        XCTAssertFalse(LiveQuestions.shouldRequestFinal("That was a great presentation and I enjoyed the", silentFor: 0.46))
        XCTAssertFalse(LiveQuestions.shouldRequestFinal("What delayed the build and how", silentFor: 0.46))
        XCTAssertFalse(LiveQuestions.shouldRequestFinal(clipped, silentFor: 2))
        XCTAssertTrue(LiveQuestions.shouldRequestFinal("How many packages were damaged", silentFor: 0.32))
    }
    func testMicCommitsBetweenFirstAndSecondWordOfCallerContinuation() {
        let t = Date()
        let first = "How many requests were waiting?"
        let second = "What did you build, and which vendor supported it?"
        for committed in [true, false] {
            for mic in ["Let me think back.", "Do you mean now?", "I resolved thirty.", "Let me think back to March."] {
                var turn = LiveQuestionTurn()
                turn.begin(at: t, interim: first)
                _ = turn.query(first, at: t, final: committed)
                turn.begin(at: t.addingTimeInterval(0.01), interim: "What")
                turn.microphone(mic)
                turn.begin(at: t.addingTimeInterval(0.9), interim:"What did you build")
                let expected = mic == "Let me think back." || mic == "Do you mean now?"
                XCTAssertEqual(turn.query(second, at:t.addingTimeInterval(3), final:true),
                               expected ? first + " " + second : second)
            }
        }
    }

    func testBriefClarificationDuringContinuedQuestionKeepsVerifiedFirstClause() {
        let t = Date()
        let cause = "Why did the load fail?"
        let follow = "Who can restart it, and how much does it cost?"
        for (mic, keepsPrior) in [("Do you mean now?", true), ("Sorry, you mean right now?", true),
                                  ("Let me think back.", true), ("Do you mean next week?", false),
                                  ("Let me think back to March.", false), ("I fixed it.", false)] {
            var turn = LiveQuestionTurn()
            _ = turn.query(cause, at: t, final: true)
            turn.begin(at: t.addingTimeInterval(0.1), interim: "Who can restart it")
            let preview = turn.query("Who can restart it", at: t.addingTimeInterval(0.7), final: false)
            XCTAssertTrue(preview.hasPrefix(cause))
            turn.microphone(mic)
            XCTAssertEqual(turn.query(follow, at: t.addingTimeInterval(2.8), final: true),
                           keepsPrior ? cause + " " + follow : follow)
        }
    }

    func testInterruptedFinalNeverArrivedButCallerStartedAnotherClause() {
        let t = Date()
        let first = "How many requests were pending?"
        let next = "What did you change, and which tool did you use?"
        func replay(_ mic: String?, gap: Double = 0.1, prompt: String, follow: String) -> String {
            var turn = LiveQuestionTurn()
            turn.begin(at: t, interim: "How many requests")
            turn.begin(at: t.addingTimeInterval(1.4), interim: prompt)
            _ = turn.query(prompt, at: t.addingTimeInterval(1.45), final: false)
            // There is no commit event for the first clause.
            let start = t.addingTimeInterval(1.4 + gap)
            turn.begin(at: start, interim: "What")
            turn.begin(at: start.addingTimeInterval(0.05), interim: "What did you change")
            if let mic { turn.microphone(mic) }
            let interim = turn.query("What did you change", at: start.addingTimeInterval(0.15), final: false)
            if prompt == first, gap < 0.5, mic == "Let me think back.", follow == next {
                XCTAssertEqual(interim, first)
            }
            turn.begin(at: start.addingTimeInterval(2.1), interim: follow)
            return turn.query(follow, at: start.addingTimeInterval(2.2), final: true, utterance: follow)
        }
        for mic in ["Let me think back.", "I’m following.", "Let me think it through."] {
            XCTAssertEqual(replay(mic, prompt: first, follow: next), first + " " + next)
        }
        for mic in [nil, "We had thirty requests.", "I disagree.", "What time is it?", "Wait, that's wrong."] {
            XCTAssertEqual(replay(mic, prompt: first, follow: next), next)
        }
        XCTAssertEqual(replay("Let me think back.", gap: 2, prompt: first, follow: next), next)
        XCTAssertEqual(replay("Let me think back.", prompt: "How many requests", follow: next), next)
        XCTAssertEqual(replay("Let me think back.", prompt: "How was your weekend?", follow: next), next)
        for other in ["Actually, what was the original price?", "What is your travel policy?"] {
            XCTAssertEqual(replay("Let me think back.", prompt: first, follow: other), other)
        }
    }

    func testExplicitTopicSwitchInUtteranceSurvivesQuestionSpanSelection() {
        var turn = LiveQuestionTurn()
        let t = Date()
        _ = turn.query("Who wrote the report?", at: t, final: true)
        let question = "How long is the demo, and what will it cost?"
        turn.begin(at: t.addingTimeInterval(0.2), interim: "New question, how long")
        turn.microphone("Do you mean now?")
        XCTAssertEqual(turn.query(question, at: t.addingTimeInterval(3), final: true,
                                  utterance: "New question, " + question), question)
    }

    func testOverlappingMicRequestCannotEraseQuestionAlreadyBeingContinued() {
        let first = "How did the queue grow?"
        let second = "Who fixed it, and when was service restored?"
        let t = Date()
        for interruption in ["Could you repeat that?", "Let me start with that.", "I can take that.",
                             "Sorry, I interrupted.", "I thought you were finished.", "I'll wait."] {
            for overlapping in [true, false] {
                var turn = LiveQuestionTurn()
                _ = turn.query(first, at: t, final: true)
                if overlapping { turn.begin(at: t.addingTimeInterval(0.08), interim: "Who") }
                turn.microphone(interruption)
                turn.begin(at: t.addingTimeInterval(0.25), interim: "Who fixed it")
                let result = turn.query(second, at: t.addingTimeInterval(2), final: true)
                XCTAssertEqual(result, overlapping ? first + " " + second : second)
            }
        }
    }

    func testOverlapDoesNotMergeSubstantiveRepliesOrNewTopics() {
        let first = "When does the trial begin?"
        let next = "Who is responsible for the repairs?"
        let t = Date()
        for mic in ["Let me start with the price.", "I can take that on Monday.", "I will check.",
                    "Could you repeat the quote?", "We should wait.", "Not this quarter.", "Two days.",
                    "Yes, after approval.", "Right, it expired.", "Sure, except refunds."] {
            var turn = LiveQuestionTurn()
            _ = turn.query(first, at: t, final: true)
            turn.begin(at: t.addingTimeInterval(0.25), interim: "Who is responsible")
            turn.microphone(mic)
            XCTAssertEqual(turn.query(next, at: t.addingTimeInterval(2), final: true), next)
        }
        var turn = LiveQuestionTurn()
        _ = turn.query(first, at: t, final: true)
        turn.begin(at: t.addingTimeInterval(0.35), interim: "Actually, who")
        turn.microphone("Could you repeat that?")
        let correction = "Actually, who is responsible for the repairs?"
        XCTAssertEqual(turn.query(correction, at: t.addingTimeInterval(2), final: true), correction)
    }

    func testRestoreClippedVerbOnlyOnAlignedMultipartPreview() {
        let full = "When did the audit conclude, and what did the inspector find?"
        let final = "When did the audit conclude, and what did the inspector,"
        var turn = LiveQuestionTurn()
        turn.begin(at: Date(), interim: full)
        XCTAssertEqual(turn.query(final, at: Date(), final: true), full)
        XCTAssertEqual(turn.query(final, at: Date(), final: true), final)
        for other in ["When did the audit conclude, and what did the inspector?",
                      "When did the audit conclude, and what did the manager,",
                      "When did the audit conclude, and what did the inspector sign?",
                      "When did the audit conclude, and what did the inspector not,"] {
            XCTAssertFalse(LiveQuestions.preservesMoreOfQuestion(full, than: other))
        }
        XCTAssertFalse(LiveQuestions.preservesMoreOfQuestion(
            "Who signed off, and when did they arrive yesterday?", than: "Who signed off, and when did they arrive,"))
    }

    func testFinalRepeatingOnlyLastClauseKeepsEarlierRequestsInSameRecognition() {
        let full = "Why was the statement late, and who changed the deposit amount?"
        let tail = "Who changed the deposit amount?"
        var turn = LiveQuestionTurn()
        turn.begin(at: Date(), interim: full)
        turn.begin(at: Date(), interim: tail)
        XCTAssertEqual(turn.query(tail, at: Date(), final: true), full)
        XCTAssertEqual(turn.query(tail, at: Date(), final: true), tail)
        turn = LiveQuestionTurn()
        turn.begin(at: Date(), interim: full)
        let other = "Who changed the refund amount?"
        XCTAssertEqual(turn.query(other, at: Date(), final: true), other)
    }

    func testQuantifierAtBoundaryOnlyJoinsTheImmediateContinuation() {
        let t = Date()
        let first = "Why was the order delayed?"
        let raw = "Packages were damaged and who inspected them?"
        for delay in [0.45, 3.5] {
            var turn = LiveQuestionTurn()
            _ = turn.query(first, at: t, final: true)
            turn.begin(at: t.addingTimeInterval(0.1), interim: "How")
            turn.microphone("May I jump in?")
            XCTAssertTrue(turn.captureOpener("How many?", at: t.addingTimeInterval(0.25)))
            turn.begin(at: t.addingTimeInterval(delay), interim: "Packages")
            let now = t.addingTimeInterval(delay + 2)
            XCTAssertEqual(turn.searchText("Actually, what did you mean?", at: now), "Actually, what did you mean?")
            let query = turn.searchText(raw, at: now)
            XCTAssertEqual(query, delay < 1 ? "how many " + raw : raw)
            let answer = turn.query(query, at: now, final: true)
            XCTAssertEqual(answer, delay < 1 ? first + " " + query : raw)
            XCTAssertEqual(turn.searchText(raw, at: now), raw)
        }
    }

    func testOverlappingAcknowledgmentMayNotRemoveAnEarlierPart() {
        let t = Date()
        let first = "Why was the service suspended?"
        let next = "Who can restore it, and when do they return?"
        for mic in ["Oh, that is right.", "I can pull that up.", "Let me see.", "Right, on Monday.", "I can find that in ten minutes."] {
            var turn = LiveQuestionTurn()
            _ = turn.query(first, at: t, final: true)
            turn.begin(at: t.addingTimeInterval(0.3), interim: next)
            let preview = turn.query(next, at: t.addingTimeInterval(2), final: false)
            turn.microphone(mic)
            let result = turn.query(next, at: t.addingTimeInterval(3), final: true)
            let substantive = mic.contains("Monday") || mic.contains("ten")
            XCTAssertEqual(preview, first + " " + next)
            XCTAssertEqual(result, substantive ? next : preview)
        }
        XCTAssertNil(LiveQuestions.latest(in: "Are you wearing new headphones?"))
        XCTAssertNotNil(LiveQuestions.latest(in: "Did you change your headphones policy?"))
    }
}

extension QuestionTurnRecoveryTests {
    func testRetainAlignedQuestionAcrossBrokenOpeningOrClippedWord() {
        let original = "How many people signed up, and who can authorize the renewal?"
        XCTAssertTrue(LiveQuestions.preservesMoreOfQuestion(original, than: "How many people signed up and who can authorize the re."))
        XCTAssertTrue(LiveQuestions.preservesMoreOfQuestion(original, than: "you. and who can authorize the renewal?"))
        let next = "And what did the auditor fi in that folder?"
        XCTAssertTrue(LiveQuestions.preservesMoreOfQuestion(next, than: "you. the auditor find in that folder?"))
        for different in ["Who can authorize the renewal?", "you. and who can authorize the refund?", "How many people signed up and who can authorize the fee.", "you. and who cannot authorize the renewal?", "Actually, who can authorize the renewal?"] {
            XCTAssertFalse(LiveQuestions.preservesMoreOfQuestion(original, than: different))
        }
        XCTAssertFalse(LiveQuestions.preservesMoreOfQuestion("How many people signed up before May, and who can authorize the renewal?", than: "you. and who can authorize the renewal?"))
    }

    func testOverlappingPauseDuringFollowUpKeepsPriorButRefusesAnswers() {
        let first = "What caused the breakage?"
        let follow = "Who can schedule the repair, and which day is free?"
        let t = Date()
        for (mic, keep) in [("Let me take a look.", true), ("I remember that.", true), ("Sorry, 12nd.", true), ("Sorry, twelve.", false), ("Sorry, 12th.", false), ("I remember it was March.", false), ("Let me take a look tomorrow.", false)] {
            var turn = LiveQuestionTurn()
            _ = turn.query(first, at: t, final: true)
            turn.begin(at: t.addingTimeInterval(0.3), interim: "Who can schedule the repair")
            turn.microphone(mic)
            XCTAssertEqual(turn.query(follow, at:t.addingTimeInterval(2), final:true),keep ? first+" "+follow : follow)
        }
    }
    func testShortRepeatedQuestionOpeningWithoutEvidenceIsQuiet() {
        XCTAssertTrue(LiveQuestions.quietWithoutEvidence("Is it rain is it raining outside today?"))
        XCTAssertFalse(LiveQuestions.quietWithoutEvidence("Is it safe, is it safe to sign the contract?"))
    }
}

extension QuestionTurnRecoveryTests {
    func testAcknowledgingMeaningDoesNotEraseTheFirstRequest() {
        let t = Date()
        let first = "How many tickets sold?"
        let second = "Who handles returns, and can we give a refund?"
        for (reply, keep) in [("I see what you mean.", true), ("Okay, I know what you mean.", true), ("I see what you mean, but that's wrong.", false), ("I don't know what you mean.", false)] {
            var turn = LiveQuestionTurn()
            _ = turn.query(first, at:t, final:true)
            turn.microphone(reply)
            turn.begin(at:t.addingTimeInterval(0.65), interim:"Who")
            XCTAssertEqual(turn.query(second,at:t.addingTimeInterval(3),final:true),keep ? first+" "+second : second)
        }
    }
    func testTruncatedFinalAfterDeterminerRequiresTheSameClauseAndSubject() {
        let preview = "When will the airport open, and what explains the problem with the gates?"
        XCTAssertTrue(LiveQuestions.preservesMoreOfQuestion(preview, than: "in.. When will the airport open and what explains the problem with the"))
        XCTAssertFalse(LiveQuestions.preservesMoreOfQuestion(preview, than: "When will the station open and what explains the problem with the"))
        XCTAssertFalse(LiveQuestions.preservesMoreOfQuestion(preview, than: "When will the airport open and what explains the problem with the roads?"))
        XCTAssertFalse(LiveQuestions.preservesMoreOfQuestion(preview, than: "No, when will the airport open and what explains the problem with the"))
    }
}
