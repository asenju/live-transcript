import XCTest
@testable import TranscriptCore

final class TranscriptExportTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_000_000)

    private func sampleSession() -> TranscriptSession {
        var session = TranscriptSession()
        session.append(Segment(text: "Hello there everyone welcome", timestamp: base.addingTimeInterval(10), source: "You · microphone"))
        session.append(Segment(text: "Thanks", timestamp: base.addingTimeInterval(15), source: "Other side · Mac audio"))
        return session
    }

    /// The same medium time style the export uses, so the test does not depend on ICU spacing.
    private func time(_ offset: TimeInterval) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(identifier: "UTC")!
        formatter.dateStyle = .none; formatter.timeStyle = .medium
        return formatter.string(from: base.addingTimeInterval(offset))
    }

    private func export(_ session: TranscriptSession, notes: String = "", answers: [UUID: ExportAnswer] = [:], include: Bool = true) -> TranscriptExport {
        TranscriptExport(title: "Weekly sync", meetingStart: nil, session: session, notes: notes, answers: answers,
                         includeNotesAndAnswers: include, timeZone: TimeZone(identifier: "UTC")!,
                         locale: Locale(identifier: "en_US_POSIX"))
    }

    func testPlainTextMatchesTheOriginalExport() throws {
        let session = sampleSession()
        XCTAssertEqual(try export(session).render(.plainText), session.plainText)
    }
    func testSRTEstimatesCueTimesAndLabelsSpeakers() throws {
        let expected = """
        1
        00:00:00,000 --> 00:00:01,600
        You: Hello there everyone welcome

        2
        00:00:05,600 --> 00:00:06,600
        Other side: Thanks

        """
        XCTAssertEqual(try export(sampleSession()).render(.srt), expected)
    }
    func testWebVTTUsesVoiceTagsAndEscapesText() throws {
        var session = sampleSession()
        session.append(Segment(text: "Is a < b & c?", timestamp: base.addingTimeInterval(20)))
        let vtt = try export(session).render(.webVTT)
        XCTAssertTrue(vtt.hasPrefix("WEBVTT\n\n1\n00:00:00.000 --> 00:00:01.600\n<v You>Hello there everyone welcome\n"))
        XCTAssertTrue(vtt.contains("<v Unknown speaker>Is a &lt; b &amp; c?"))
    }
    func testCuesNeverOverlapWhenSegmentsShareACommitTime() {
        let times = TranscriptExport.cueTimes(for: [
            Segment(text: "One two three four five", timestamp: base),
            Segment(text: "Six seven eight nine ten", timestamp: base)
        ])
        XCTAssertEqual(times.count, 2)
        XCTAssertEqual(times[0].start, 0)
        XCTAssertEqual(times[1].start, times[0].end)
        XCTAssertTrue(times[1].end > times[1].start)
    }
    func testMarkdownIncludesBookmarksQuestionsAnswersAndNotes() throws {
        var session = sampleSession()
        let question = Segment(text: "What does onboarding cost?", timestamp: base.addingTimeInterval(30), source: "Other side · Mac audio")
        let previous = session.segments
        session.append(question)
        let ticket = AnalysisTicket(sessionID: session.id, revision: UUID(), current: question, previous: previous)
        session.apply(Judgment(probabilities: [.question: 0.95, .decision: 0.9], questions: [
            QuestionJudgment(text: question.text, category: .meetingNotes, probability: 0.95)
        ]), ticket: ticket, activeRevision: ticket.revision, enabled: true)
        session.toggleBookmark(at: base.addingTimeInterval(16), anchoredTo: session.segments[1].id)
        let questionID = try XCTUnwrap(session.questions.first?.id)
        let answers = [questionID: ExportAnswer(text: "It is included.", sources: [ExportSource(title: "Brief", url: "https://example.com/brief")])]
        let markdown = try export(session, notes: "Follow up Friday.", answers: answers).render(.markdown)
        XCTAssertTrue(markdown.hasPrefix("# Weekly sync\n"))
        XCTAssertTrue(markdown.contains("**\(time(15)) · Other side · Bookmark**\nThanks"))
        XCTAssertTrue(markdown.contains("**\(time(30)) · Other side · Decision · Open question**"))
        XCTAssertTrue(markdown.contains("## Bookmarks\n\n- \(time(15)) · Thanks"))
        XCTAssertTrue(markdown.contains("### What does onboarding cost?"))
        XCTAssertTrue(markdown.contains("It is included.\n\nSources: [Brief](https://example.com/brief)"))
        XCTAssertTrue(markdown.contains("## Notes\n\nFollow up Friday."))
        let lean = try export(session, notes: "Follow up Friday.", answers: answers, include: false).render(.markdown)
        XCTAssertFalse(lean.contains("## Notes"))
        XCTAssertFalse(lean.contains("Questions and answers"))
        XCTAssertFalse(lean.contains("Decision"))
        XCTAssertTrue(lean.contains("## Bookmarks"))
    }
    func testJSONExportCarriesTranscriptBookmarksAndOptionalAssistantContent() throws {
        var session = sampleSession()
        session.toggleBookmark(at: base, anchoredTo: session.segments[0].id)
        let json = try export(session, notes: "Notes").render(.json, exportedAt: base)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(object["formatVersion"] as? Int, 1)
        XCTAssertEqual(object["title"] as? String, "Weekly sync")
        XCTAssertEqual((object["segments"] as? [[String: Any]])?.count, 2)
        XCTAssertEqual((object["segments"] as? [[String: Any]])?.first?["speaker"] as? String, "You")
        XCTAssertEqual((object["segments"] as? [[String: Any]])?.first?["bookmarked"] as? Bool, true)
        XCTAssertEqual((object["bookmarks"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual(object["notes"] as? String, "Notes")
        XCTAssertEqual(object["exportedAt"] as? String, "1970-01-12T13:46:40Z")
        let lean = try export(session, notes: "Notes", include: false).render(.json, exportedAt: base)
        let leanObject = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lean.utf8)) as? [String: Any])
        XCTAssertNil(leanObject["notes"])
        XCTAssertNil(leanObject["questions"])
    }
    func testEveryFormatHasItsExtension() {
        XCTAssertEqual(TranscriptExportFormat.allCases.map(\.fileExtension), ["txt", "md", "srt", "vtt", "json"])
    }
}
