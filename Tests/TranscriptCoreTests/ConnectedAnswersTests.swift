import XCTest
@testable import TranscriptCore

final class ConnectedAnswersTests: XCTestCase {
    let q = "Who approves the permit?"
    private var automaticStart: Date { Calendar.current.startOfDay(for: Date()).addingTimeInterval(10 * 3600) }
    private func automaticEvent() -> ScheduledMeeting {
        var meeting = event(["venue.invalid"])
        meeting.start = automaticStart
        meeting.end = automaticStart.addingTimeInterval(1800)
        return meeting
    }

    func testGranolaRecurringInviteRequiresTheOriginalGuestsSeriesAndOccurrence() throws {
        let uid = "fixture4321" + "@google.com"
        let original = try XCTUnwrap(ISO8601DateFormatter().date(from: "2025-02-21T18:00:00Z"))
        let audience = event(["venue.invalid", "personal.invalid"]).attendeeEmails
        var next = ScheduledMeeting(id: "next", title: "Design check-in", start: original.addingTimeInterval(604800),
            end: original.addingTimeInterval(608400), calendarTitle: "Work", attendeeEmails: audience,
            sourceEventIDs: [uid + "/RID=123"])
        let prior = ConnectedAnswers.Document(identifier: "record", updated: original, source: .granolaConnected,
            title: next.title, eventID: "fixture4321_20250221T180000Z", drafts: [])
        func matches(_ e: ScheduledMeeting) -> Bool {
            prior.applies(to: UUID(), title: e.title, event: e, project: nil)
        }
        XCTAssertFalse(matches(next))
        next.verifyPriorInvite(external: uid, originalStart: original, name: next.title, guests: [audience[0]])
        next.verifyPriorInvite(external: "other4321" + "@google.com", originalStart: original, name: next.title, guests: audience)
        next.verifyPriorInvite(external: uid, originalStart: original.addingTimeInterval(60), name: next.title, guests: audience)
        next.verifyPriorInvite(external: uid, originalStart: original, name: "Other meeting", guests: audience)
        XCTAssertFalse(matches(next))
        next.verifyPriorInvite(external: uid, originalStart: original, name: next.title, guests: Array(audience.reversed()))
        XCTAssertTrue(matches(next))
        var different = next
        different.attendeeEmails.append("observer@" + "personal.invalid")
        XCTAssertFalse(matches(different))
        different = next
        different.id = "other"
        XCTAssertFalse(matches(different))
    }

    func testDailyNotesRejectSmallTalkAndPreserveSubstantiveFollowUps() throws {
        let aside = "We sent the plans, right? And the city kept them for a week."
        let question = "What changed in the permit rules?"
        XCTAssertTrue(LiveQuestions.isChatter(aside))
        XCTAssertNil(LiveQuestions.latest(in: aside))
        XCTAssertNotNil(LiveQuestions.latest(in: "We sent them, right? What changed in the permit rules?"))
        XCTAssertEqual(DailyAutomation.agenda("How are you?\nHi, how are you?\n" + question), [question])
        let e = automaticEvent()
        var sources = ConnectedAnswers()
        sources.settings.automaticDaily = true
        sources.settings.granolaViaCodex = true
        sources.granolaProgress = .init(account: Data(repeating: 3, count: 32), completed: e.start)
        var d = transcript("The venue manager.")
        for prompt in [aside, "Hi, how are you?"] {
            d.drafts.append(.init(question: prompt, answer: "Thanks for joining us.", excerpt: "Greeting",
                                  title: "Fictional group", source: .granolaConnected))
        }
        sources.documents = [d]
        let plan = DailyAutomation.Schedule(events: [e], questions: [:], now: e.start)
        let notes = try XCTUnwrap(DailyAutomation.prepare(plan, sources: sources, records: [], now: e.start))
        XCTAssertEqual(notes.upcoming.first?.items.map(\.question), [q])
        XCTAssertEqual(notes.recognized("who approves the permit", event: e), q)
        XCTAssertNil(notes.recognized("Who approves the permit renewal?", event: e))
        XCTAssertNil(notes.recognized("Who approves the permit?", event: nil))
    }

    func testFinalOnlyInterruptionRequiresAnImmediateContinuation() {
        let t = Date(), first = "Who approves discounts?", follow = "And when do discounts expire?"
        func recover(_ aside: String, _ question: String, after delay: TimeInterval) -> String {
            var turn = LiveQuestionTurn()
            _ = turn.query(first, at: t, final: true)
            turn.microphone(aside)
            return turn.query(question, at: t.addingTimeInterval(delay), final: true)
        }
        for aside in ["Sorry, can I jump in?", "I cut you off.", "Let me interrupt.", "Could you repeat that?"] {
            XCTAssertEqual(recover(aside, follow, after: 0.8), first + " " + follow)
            XCTAssertEqual(recover(aside, follow, after: 4), follow)
            let unrelated = "Where are our backups stored?"
            XCTAssertEqual(recover(aside, unrelated, after: 0.8), unrelated)
        }
        XCTAssertEqual(recover("Let me interrupt. The director approved.", follow, after: 0.8), follow)
    }

    func testInterruptedFollowUpKeepsResponsibilityAndFlagsMissingFacts() throws {
        var sources = ConnectedAnswers()
        let first = "Who owns the renewal?"
        let second = "When does the renewal close?"
        let rows = [(first, "The partnership director owns the renewal."), (second, "The renewal closes on July 22.")]
        let drafts = rows.map { PersonalAnswerDraft(question: $0.0, answer: $0.1, excerpt: $0.1, title: "Service terms", source: .knowledge) }
        let now = Date()
        sources.documents = [.init(identifier: "terms", updated: now, source: .knowledge, title: "Service terms", drafts: drafts)]
        let index = PersonalAnswerIndex(sources.rows(for: UUID(), title: "Review", event: nil, project: nil))
        var turn = LiveQuestionTurn()
        _ = turn.query("Who is responsible for the renewal?", at: now, final: true)
        turn.microphone("Sorry, go ahead.")
        let question = turn.query("And when does the renewal close?", at: now.addingTimeInterval(0.9), final: true)
        let reply = try XCTUnwrap(index.reply(question))
        XCTAssertTrue(reply.text?.contains("partnership director") == true)
        XCTAssertTrue(reply.text?.contains("July 22") == true)
        XCTAssertTrue(reply.gaps.isEmpty)
        let partial = try XCTUnwrap(index.reply(first + " And how much does the renewal cost?"))
        XCTAssertEqual(partial.gaps.count, 1)
        XCTAssertFalse(partial.text?.contains("July 22") == true)
    }

    func testRepositoryNameAloneCannotFillDailyAnswers() throws {
        var e = automaticEvent()
        var sources = ConnectedAnswers()
        sources.settings.automaticDaily = true
        let title = "Pavilion · main"
        let draft = PersonalAnswerDraft(question: "What is the invoice timeout?", answer: "The invoice timeout is 30 seconds.",
                                       excerpt: "invoice_timeout = 30", title: title, source: .github)
        sources.documents = [.init(identifier: "code", updated: e.start, source: .github, title: title, drafts: [draft])]
        func items(_ meeting: ScheduledMeeting) throws -> [String] {
            let plan = DailyAutomation.Schedule(events: [meeting], questions: [:], now: meeting.start)
            let notes = try XCTUnwrap(DailyAutomation.prepare(plan, sources: sources, records: [], now: meeting.start))
            return notes.upcoming.flatMap(\.items).map(\.question)
        }
        e.title = "Pavilion weekly review"
        XCTAssertEqual(try items(e), [])
        e.title = "Pavilion invoice review"
        XCTAssertEqual(try items(e), [draft.question])
    }

    func testGranolaProgressOnlyCountsVerifiedDocuments() {
        var sources = ConnectedAnswers()
        sources.settings.granolaViaCodex = true
        sources.documents = [transcript("The venue manager.")]
        sources.granolaProgress = .init(account: Data(repeating: 5, count: 32), pending: 8, failed: ["missing"])
        XCTAssertNil(sources.granolaCounts)
        sources.granolaProgress?.completed = Date()
        XCTAssertEqual(sources.granolaCounts?.synced, 1)
        XCTAssertEqual(sources.granolaCounts?.total, 10)
        XCTAssertEqual(sources.granolaCounts?.failed, 1)
        sources.granolaProgress?.unavailable = true
        XCTAssertNil(sources.granolaCounts)
    }

    func testDailyAutomationClockAndCalendarChanges() {
        let e = automaticEvent()
        let day = Calendar.current.startOfDay(for: e.start)
        func at(_ hour: Int) -> DailyAutomation.Schedule {
            let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
            return DailyAutomation.Schedule(events: [e], questions: [:], now: date)
        }
        XCTAssertEqual(at(7), at(8))
        XCTAssertFalse(at(6) == at(7))
        XCTAssertFalse(at(11) == at(12))
        XCTAssertFalse(at(17) == at(18))
        XCTAssertTrue(at(18).finished.contains(e.id))
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        XCTAssertTrue(DailyAutomation.Schedule(events: [e], questions: [:], now: tomorrow).events.isEmpty)
        XCTAssertTrue(DailyAutomation.Schedule(events: [e,e], questions: [:], now: day).events.isEmpty)
        XCTAssertEqual(DailyAutomation.agenda("Join: https://www.apple.com/?\nPasscode: 888?\n- Who approves the permit?\nDo not share this?"), [q])
    }

    func testDailyAutomationScopesSourceAccessAndDropsUnverifiedAccounts() throws {
        var sources = ConnectedAnswers()
        sources.settings.automaticDaily = true
        sources.settings.granolaViaCodex = true
        sources.documents = [transcript("The venue manager.")]
        let e = automaticEvent()
        var other = e
        other.id = "other"; other.attendeeEmails = event(["other.invalid"]).attendeeEmails
        let schedule = DailyAutomation.Schedule(events: [e,other], questions: [:], now: e.start)
        func prepare() throws -> DailyAutomation {
            try XCTUnwrap(DailyAutomation.prepare(schedule, sources: sources, records: [], now: e.start))
        }
        let unverified = try prepare()
        XCTAssertNil(unverified.answer(q, event: e))
        sources.granolaProgress = .init(account: Data(repeating: 1, count: 32), completed: e.start)
        let plan = try prepare()
        XCTAssertEqual(plan.answer(q, event: e)?.text, "The venue manager.")
        XCTAssertNil(plan.answer(q, event: other))
        var changed = e
        changed.start.addTimeInterval(60)
        XCTAssertNil(plan.answer(q, event: changed))
        sources.granolaProgress?.unavailable = true
        let disconnected = try prepare()
        XCTAssertNil(disconnected.answer(q, event: e))
        let data = try JSONEncoder().encode(sources.settings)
        let restored = try JSONDecoder().decode(ConnectedAnswers.Settings.self, from: data)
        XCTAssertTrue(restored.automaticDaily == true)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("venue"))
    }

    func testDailyAutomationFlagsConflictsAndReviewsUnansweredQuestions() throws {
        let e = automaticEvent()
        let doc = transcript("The venue manager.")
        let code = PersonalAnswerDraft(question: q, answer: "The city clerk approves the permit.",
                                        excerpt: "approver = clerk", title: "rules", source: .github)
        var sources = ConnectedAnswers()
        sources.settings.automaticDaily = true
        sources.documents = [doc, .init(identifier: "git", updated: e.start, source: .github, title: "rules", drafts: [code])]
        let before = DailyAutomation.Schedule(events: [e], questions: [e.id: [q]], now: e.start)
        let plan = try XCTUnwrap(DailyAutomation.prepare(before, sources: sources, records: [], now: e.start))
        XCTAssertEqual(plan.brief(for: e)?.count, 0)
        XCTAssertNil(plan.answer(q, event: e))
        XCTAssertNotNil(plan.brief(for: e)?.items.first?.result?.caveat)
        var record = MeetingRecord(title: e.title, event: e)
        let unknown = "Who will collect the keys?"
        let line = Segment(text: unknown, timestamp: e.start, source: SpeakerSide.other.sourceLabel)
        _ = record.session.append(line)
        _ = record.session.recordQuestion(unknown, in: line)
        let after = DailyAutomation.Schedule(events: [e], questions: [:], now: e.end)
        let off = try XCTUnwrap(DailyAutomation.prepare(after, sources: sources, records: [record], now: e.end))
        XCTAssertTrue(off.reviews[0].items.isEmpty)
        sources.settings.history = true
        let on = try XCTUnwrap(DailyAutomation.prepare(after, sources: sources, records: [record], now: e.end))
        XCTAssertEqual(on.reviews[0].items.first?.question, unknown)
        XCTAssertEqual(on.reviews[0].count, 0)
        XCTAssertTrue(on.upcoming.isEmpty)
    }

    func testDailyNotesRequireSeparateFolders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var settings = ConnectedAnswers.Settings()
        XCTAssertFalse(settings.enabled)
        settings.dailyNotes = root.appendingPathComponent("Meetings")
        XCTAssertTrue(settings.enabled)
        settings.notes = root
        XCTAssertFalse(settings.separateDailyFolder)
        settings.notes = root.appendingPathComponent("Reference")
        settings.repository = settings.dailyNotes?.appendingPathComponent("repo")
        XCTAssertFalse(settings.separateDailyFolder)
        settings.repository = root.appendingPathComponent("Code")
        XCTAssertTrue(settings.separateDailyFolder)
        XCTAssertEqual(try JSONDecoder().decode(ConnectedAnswers.Settings.self, from: JSONEncoder().encode(settings)), settings)
    }

    func testDailyNotesMatchTheOccurrenceAndFailClosed() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(36000)
        let url = root.appendingPathComponent(DailyMeetingNotes.filename(on: start))
        let iso = ISO8601DateFormatter()
        func entry(_ date: Date, _ text: String) -> [String: Any] {
            ["eventID": "recurring", "title": "Venue check", "start": iso.string(from: date),
             "end": iso.string(from: date.addingTimeInterval(1800)),
             "answers": [["question": q, "answer": text, "source": "Inspection log"]]]
        }
        func write(_ rows: [[String: Any]]) throws {
            try JSONSerialization.data(withJSONObject: ["meetings": rows]).write(to: url, options: .atomic)
        }
        func lookup(_ event: ScheduledMeeting) -> PersonalReply? {
            DailyBriefAnswers(root: root, event: event, sessionID: UUID())?.reply(q)
        }
        let first = entry(start, "The harbor director approves the permit.")
        let second = entry(start.addingTimeInterval(3600), "The city clerk approves the permit.")
        try write([second, first])
        let meetings = DailyMeetingNotes.schedule(root: root, now: start)
        XCTAssertEqual(meetings.count, 2)
        let event = try XCTUnwrap(meetings.first)
        XCTAssertEqual(lookup(event)?.text, "The harbor director approves the permit.")
        XCTAssertTrue(lookup(event)?.current.first?.title.contains("Inspection log") == true)
        XCTAssertEqual(lookup(meetings[1])?.text, "The city clerk approves the permit.")
        var unrelated = event
        unrelated.sourceEventIDs = ["different"]
        XCTAssertNil(lookup(unrelated))
        unrelated = event
        unrelated.end.addTimeInterval(60)
        XCTAssertNil(lookup(unrelated))
        unrelated = event
        unrelated.title = "Different meeting"
        XCTAssertNil(lookup(unrelated))
        try write([first, first])
        XCTAssertNil(lookup(event))
        try write([entry(start, "Input needed")])
        XCTAssertNil(lookup(event))
        try write([second])
        XCTAssertNil(lookup(event))
        try Data("{".utf8).write(to: url)
        XCTAssertNil(lookup(event))
        try write([first])
        let target = root.appendingPathComponent("other.json")
        try fm.moveItem(at: url, to: target)
        try fm.createSymbolicLink(at: url, withDestinationURL: target)
        XCTAssertNil(lookup(event))
    }

    private func event(_ domains: [String]) -> ScheduledMeeting {
        ScheduledMeeting(id: "2", title: "Quarterly check", start: Date(), end: Date(), calendarTitle: "",
                         attendeeEmails: domains.map { "guest@" + $0 })
    }
    private func transcript(_ reply: String) -> ConnectedAnswers.Document {
        .transcript(id: "example", updated: Date(), date: Date(), source: .granolaConnected,
                    title: "Fictional group", domains: ["venue.invalid"], eventID: nil, text: "Host: \(q)\nGuest: \(reply)")
    }
    func testDomainBoundaryAndNoAmbiguousMeeting() {
        let doc = transcript("The venue manager.")
        XCTAssertEqual(doc.drafts.count, 1)
        for d in [[], ["other.invalid"], ["venue.invalid","other.invalid"]] {
            XCTAssertFalse(doc.applies(to: UUID(), title: doc.title, event: event(d), project: nil))
        }
        XCTAssertTrue(doc.applies(to: UUID(), title: "New follow up", event: event(["venue.invalid"]), project: nil))
        XCTAssertTrue(transcript("I'll check.").drafts.isEmpty)
    }
    func testCrossCheckWithholdsContradictoryCodeEvenWhenPhrasedDifferently() {
        var store = ConnectedAnswers()
        let ask = "What is the upload limit?"
        let doc = ConnectedAnswers.Document.transcript(id: "brief", updated: Date(), date: Date(), source: .granolaConnected,
            title: "Brief", domains: ["venue.invalid"], eventID: nil, text: "Visitor: \(ask)\nHost: Ten megabytes per file.")
        let code = PersonalAnswerDraft(question: "What is the file size limit?", answer: "Twenty megabytes per file.",
                                       excerpt: "upload_limit = 20", title: "lib", source: .github)
        let file = ConnectedAnswers.Document(identifier: "code", updated: Date(), source: .github, title: "lib", drafts: [code])
        store.documents = [doc, file]
        store.links = [[doc.drafts[0].id, code.id]]
        let result = PersonalAnswerIndex(store.rows(for: UUID(), title: "", event: event(["venue.invalid"]), project: nil)).reply(ask)
        XCTAssertNil(result?.text)
        XCTAssertEqual(result?.saved.count, 2)
        XCTAssertFalse(result?.gaps.isEmpty ?? true)
        XCTAssertEqual(store.rows(for: UUID(), title: "", event: event(["unknown.invalid"]), project: nil).count, 1)
    }
    func testCodexRequiresAccountRecheckAfterRestartAndDropsOldDataOnSwitch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("test.json")
        var store = ConnectedAnswers()
        var config = ConnectedAnswers.Settings()
        XCTAssertFalse(config.usesConnector)
        config.granolaViaCodex = true
        config.history = true
        store.configure(config)
        store.documents = [transcript("The municipal office.")]
        func count(_ library: ConnectedAnswers) -> Int {
            library.rows(for: UUID(), title: "", event: event(["venue.invalid"]), project: nil).count
        }
        XCTAssertEqual(count(store), 0)
        store.granolaProgress = .init(account: Data(), completed: Date())
        XCTAssertEqual(count(store), 0)
        store.granolaProgress = .init(account: Data(repeating: 1, count: 32), completed: Date())
        XCTAssertEqual(count(store), 1)
        try store.save(file)
        var restored = try ConnectedAnswers.read(file)
        XCTAssertTrue(restored.settings.usesConnector)
        XCTAssertEqual(count(restored), 0)
        XCTAssertEqual(restored.count, 0)
        XCTAssertTrue(restored.visibleDocuments.isEmpty)
        XCTAssertEqual(restored.granolaProgress?.account, store.granolaProgress?.account)
        restored.granolaProgress?.unavailable = false
        XCTAssertEqual(count(restored), 1)
        config.granolaViaCodex = nil
        config.granola = UUID()
        restored.configure(config)
        XCTAssertTrue(restored.documents.isEmpty)
        XCTAssertNil(restored.granolaProgress)
        config.disconnectGranola()
        store.configure(config)
        try store.save(file)
        let disconnected = try ConnectedAnswers.read(file)
        XCTAssertTrue(disconnected.settings.history)
        XCTAssertFalse(disconnected.settings.usesConnector)
        XCTAssertTrue(disconnected.documents.isEmpty)
        XCTAssertNil(disconnected.granolaProgress)
    }

    func testUnverifiedConnectionCannotEnrollTheNextDesktopLogin() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("cache.json")
        for digest in [nil, Data(), Data([1])] as [Data?] {
            var store = ConnectedAnswers()
            store.settings.history = true
            store.settings.granolaViaCodex = true
            store.granolaProgress = digest.map { .init(account: $0) }
            store.documents = [transcript("The municipal office.")]
            try store.save(file)
            let loaded = try ConnectedAnswers.read(file)
            XCTAssertTrue(loaded.settings.history)
            XCTAssertFalse(loaded.settings.usesConnector)
            XCTAssertNil(loaded.granolaProgress)
            XCTAssertTrue(loaded.documents.isEmpty)
        }
    }
    func testAutoIndexExclusionsPersistAndDisconnectDropsAnswers() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("test.json")
        var old = ConnectedAnswers()
        var config = ConnectedAnswers.Settings()
        config.granola = UUID()
        old.configure(config)
        let doc = transcript("The municipal office.")
        old.documents = [doc]
        old.exclude(doc.drafts[0])
        try old.save(file)
        var snapshot = try ConnectedAnswers.read(file)
        XCTAssertEqual(snapshot.count, 0)
        snapshot.documents = [transcript("The municipal office."), transcript("The property owner.")]
        snapshot.filterExcluded()
        XCTAssertEqual(snapshot.count, 1)
        snapshot.configure(ConnectedAnswers.Settings())
        XCTAssertTrue(snapshot.documents.isEmpty)
    }
    func testNotesSupportHeadingsAndExplicitQuestionsButSkipLinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let sub = root.appendingPathComponent("Reference")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let file = sub.appendingPathComponent("reference.md")
        try "## Who approves the permit?\n\nThe building manager.\n\n## Which policy applies?\n\nInput needed".write(to: file, atomically: true, encoding: .utf8)
        try "Q: Where is the pass?\nA: At the front desk.".write(to: sub.appendingPathComponent("more.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.md"), withDestinationURL: file)
        let result = try KnowledgeFolder.read(root)
        XCTAssertEqual(result.files, 2)
        XCTAssertEqual(Set(result.drafts.map(\.answer)), Set(["The building manager.", "At the front desk."]))
    }
    func testRepeatedSectionNamesKeepTheSubjectOfTheNote() {
        let rows = KnowledgeFolder.extract("# Transit passes\n## Definition\nA pass is a card used to enter a station.\n## Key points\nEach city is responsible for its own transit fees.",
            url: URL(fileURLWithPath: "/note.md"), title: "note", date: nil)
        XCTAssertEqual(rows.map(\.question), ["What is Transit passes?"])
    }
    func testSavedAnswersNeverUseARepeatedTitleOrProjectToOverrideDifferentGuests() throws {
        let title = "Blue River rollout"
        let original = event(["venue.invalid"])
        var record = MeetingRecord(title: title, event: original)
        record.session.append(Segment(text: q, source: "playback"))
        record.session.append(Segment(text: "The venue owner approves it.", source: "microphone"))
        let stored = try JSONEncoder().encode(ConnectedAnswers.Document.saved(record))
        XCTAssertFalse(String(decoding: stored, as: UTF8.self).contains("venue.invalid"))
        let saved = try JSONDecoder().decode(ConnectedAnswers.Document.self, from: stored)
        func allowed(_ other: ScheduledMeeting?) -> Bool {
            saved.applies(to: UUID(), title: title, event: other, project: title)
        }
        XCTAssertTrue(allowed(original))
        XCTAssertFalse(allowed(nil))
        XCTAssertFalse(allowed(event(["other.invalid"])))
        XCTAssertFalse(allowed(event(["venue.invalid","other.invalid"])))
        let guest = ScheduledMeeting(id: original.id, title: title, start: Date(), end: Date(),
                                     calendarTitle: "", attendeeEmails: ["another@" + "venue.invalid"])
        XCTAssertFalse(allowed(guest))
        let legacy = ConnectedAnswers.Document(identifier: "old", updated: Date(), source: .savedMeeting,
                                               title: title, drafts: saved.drafts)
        XCTAssertFalse(legacy.applies(to: UUID(), title: title, event: original, project: title))
    }
    func testHistoryRequiresMicReplyAndSpecificContext() {
        var record = MeetingRecord(title: "Meeting")
        record.session.append(Segment(text: q, source: "playback"))
        record.session.append(Segment(text: "The venue owner approves it.", source: "microphone"))
        let doc = ConnectedAnswers.Document.saved(record)
        XCTAssertEqual(doc.drafts.count, 1)
        XCTAssertFalse(doc.applies(to: UUID(), title: "Meeting", event: nil, project: nil))
        record.title = "Blue River rollout"
        let named = ConnectedAnswers.Document.saved(record)
        XCTAssertTrue(named.applies(to: UUID(), title: record.title, event: nil, project: nil))
        XCTAssertFalse(named.applies(to: record.id, title: record.title, event: nil, project: nil))
    }
}
