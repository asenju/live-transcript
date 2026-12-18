import AppKit
import TranscriptCore

// Write-ups, Ask and meeting search. State lives in the small observable objects in
// MeetingExtras.swift; saving goes through the model's coalesced `markDirty()`.
extension TranscriptModel {

    // MARK: Lifecycle

    func restoreExtras(from record: MeetingRecord) {
        writeUps.writeUp = record.writeUp
        writeUps.doneCommitments = Set(record.doneCommitments ?? [])
        writeUps.generating = false; writeUps.failure = nil; writeUps.readyNotice = false
        ask.history = record.askHistory ?? []
        ask.asking = false; ask.pendingQuestion = nil; ask.draft = ""; ask.showLatest = true
        overlay.sayNext = nil
    }

    func cancelExtras() {
        writeUps.task?.cancel(); writeUps.task = nil; writeUps.generating = false
        ask.task?.cancel(); ask.task = nil; ask.asking = false; ask.pendingQuestion = nil
        overlay.task?.cancel(); overlay.task = nil; overlay.saying = false
    }

    func showDemoExtras() {
        let now = Date()
        meetingNotes = DemoContent.notes
        writeUps.writeUp = DemoContent.writeUp(for: session, at: now)
        writeUps.doneCommitments = []; writeUps.failure = nil
        ask.history = []
        overlay.sayNext = DemoContent.sayNext(for: session, at: now)
    }

    // MARK: Overlay

    /// "What should I say?": one to three sentences from the last few minutes and your notes.
    func whatShouldISay() {
        guard isLoaded, !overlay.saying else { return }
        if isDemo { overlay.sayNext = DemoContent.sayNext(for: session, at: Date()); return }
        let request = SayNextRequest.make(session: session, notes: meetingNotes, prep: [])
        guard !request.context.isEmpty else {
            overlay.sayNext = SayNextSuggestion(text: "", note: "Nothing has been said yet.")
            return
        }
        overlay.saying = true
        let sessionID = session.id
        overlay.task = Task { [weak self] in
            var suggestion: SayNextSuggestion
            do {
                suggestion = try await QuestionAnswerService.sayNext(request).suggestion(for: request)
            } catch {
                guard !Task.isCancelled else { return }
                suggestion = SayNextSuggestion(text: "", note: error.localizedDescription)
            }
            guard let self, !Task.isCancelled, self.session.id == sessionID else { return }
            self.overlay.saying = false
            self.overlay.task = nil
            self.overlay.sayNext = suggestion
        }
    }

    /// Shows a transcript line in the main view.
    func showSegment(_ id: UUID) {
        documentTab = "transcript"
        selectedSegment = id
    }

    // MARK: Write-up

    var actionItems: [ActionItem] {
        ActionItemList.merged(writeUp: writeUps.writeUp, session: session, doneCommitments: writeUps.doneCommitments)
    }
    var canWriteUp: Bool {
        isLoaded && (!session.segments.isEmpty || !meetingNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    private var currentDigest: String { WriteUpSource.digest(segments: session.segments, notes: meetingNotes) }

    /// Shift-Command-W. Opens the write-up, writing it first when the meeting changed since the last one.
    func showWriteUp() {
        documentTab = "notes"
        writeUps.notesMode = "writeUp"
        writeUps.readyNotice = false
        if isDemo { return }
        if writeUps.writeUp == nil || writeUps.writeUp?.sourceDigest != currentDigest { writeUpNotes() }
    }

    /// Updates the notes. Ticks on action items carry over.
    func writeUpNotes() {
        guard canWriteUp, !writeUps.generating else { return }
        if isDemo { writeUps.writeUp = DemoContent.writeUp(for: session, at: Date()); return }
        let defaults = UserDefaults.standard
        let template = WriteUpTemplate.resolve(
            choice: defaults.string(forKey: PreferenceKey.writeUpTemplate) ?? WriteUpTemplate.general.id,
            customText: defaults.string(forKey: PreferenceKey.customTemplate) ?? WriteUpTemplate.defaultCustomText,
            chooseFromTitle: defaults.bool(forKey: PreferenceKey.templateFromCalendar),
            title: meetingEvent?.title ?? customTitle)
        let readyAnswers = answers.filter { $0.value.isReady }.mapValues(\.answer)
        let (request, excerpt) = WriteUpRequest.make(
            title: displayTitle, date: meetingEvent?.start, template: template,
            includeEmail: defaults.bool(forKey: PreferenceKey.includeFollowUpEmail), notes: meetingNotes, session: session,
            answers: readyAnswers, prep: [])
        let digest = currentDigest, sessionID = session.id
        let previous = writeUps.writeUp, done = writeUps.doneCommitments
        writeUps.generating = true; writeUps.failure = nil
        writeUps.task = Task { [weak self] in
            do {
                let draft = try await QuestionAnswerService.writeUp(request)
                try Task.checkCancellation()
                guard let self, self.session.id == sessionID else { return }
                self.writeUps.writeUp = draft.resolve(excerpt: excerpt, templateName: template.name, generatedAt: Date(), sourceDigest: digest)
                    .carryingDoneState(from: previous, doneCommitments: done)
                self.writeUps.generating = false
                self.writeUps.task = nil
                if !(self.documentTab == "notes" && self.writeUps.notesMode == "writeUp") { self.writeUps.readyNotice = true }
                self.markDirty()
            } catch {
                guard let self, !Task.isCancelled, self.session.id == sessionID else { return }
                self.writeUps.generating = false
                self.writeUps.task = nil
                self.writeUps.failure = error.localizedDescription
            }
        }
    }

    /// After Stop: writes up a long enough meeting that changed since its last write-up (Settings → Notes).
    func writeUpAfterRecording() {
        let defaults = UserDefaults.standard
        let minimum = (defaults.object(forKey: PreferenceKey.writeUpMinimumWords) as? Int) ?? Preferences.defaultWriteUpMinimumWords
        guard defaults.bool(forKey: PreferenceKey.autoWriteUp), !isDemo,
              TranscriptStats.wordCount(session.segments) >= minimum,
              writeUps.writeUp?.sourceDigest != currentDigest else { return }
        writeUpNotes()
    }

    func toggleActionItem(_ id: UUID) {
        if var writeUp = writeUps.writeUp, let index = writeUp.actionItems.firstIndex(where: { $0.id == id }) {
            writeUp.actionItems[index].done.toggle()
            writeUps.writeUp = writeUp
        } else if writeUps.doneCommitments.contains(id) {
            writeUps.doneCommitments.remove(id)
        } else {
            writeUps.doneCommitments.insert(id)
        }
        markDirty()
    }

    func copyWriteUpMarkdown() {
        guard let writeUp = writeUps.writeUp else { return }
        copy(WriteUpMarkdown.render(writeUp, title: displayTitle, actionItems: actionItems))
    }
    func copyFollowUpEmail() {
        guard let email = writeUps.writeUp?.followUpEmail else { return }
        copy(WriteUpMarkdown.followUpEmail(email))
    }
    func copyActionItems() {
        let items = actionItems
        guard !items.isEmpty else { return }
        copy(WriteUpMarkdown.actionItems(items) + "\n")
    }
    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Ask

    var askBoxEnabled: Bool { UserDefaults.standard.bool(forKey: PreferenceKey.askBox) }

    func focusAsk() {
        guard askBoxEnabled else { return }
        ask.focus()
    }

    func ask(_ question: String) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !ask.asking, isLoaded else { return }
        let scope = ask.scope
        ask.draft = ""; ask.showLatest = true
        if isDemo {
            ask.history = AskHistory.appending(DemoContent.askAnswer(question: trimmed, session: session, meetingID: session.id), to: ask.history)
            return
        }
        if scope == .thisMeeting, showPrivateAnswer(trimmed) {
            ask.showLatest = false
            return
        }
        let context: AskContext
        switch scope {
        case .thisMeeting:
            context = AskContext.thisMeeting(meetingID: session.id, title: displayTitle, session: session, notes: meetingNotes)
        case .allMeetings:
            refreshSearchIndex()
            context = AskContext.allMeetings(question: trimmed, index: search.index)
        }
        guard !context.lines.isEmpty else {
            let message = scope == .thisMeeting ? "Nothing to search yet. Record or add notes first." : "No saved meeting mentions this."
            ask.history = AskHistory.appending(AskExchange(question: trimmed, scope: scope, answer: message, notFound: true), to: ask.history)
            markDirty()
            return
        }
        ask.asking = true; ask.pendingQuestion = trimmed
        let sessionID = session.id
        ask.task = Task { [weak self] in
            let exchange: AskExchange
            do {
                let reply = try await QuestionAnswerService.meetingChat(MeetingChatRequest(question: trimmed, scope: scope, context: context))
                exchange = reply.exchange(question: trimmed, scope: scope, context: context)
            } catch {
                guard !Task.isCancelled else { return }
                exchange = AskExchange(question: trimmed, scope: scope, answer: error.localizedDescription, failed: true)
            }
            guard let self, !Task.isCancelled, self.session.id == sessionID else { return }
            self.ask.asking = false; self.ask.pendingQuestion = nil; self.ask.task = nil
            self.ask.history = AskHistory.appending(exchange, to: self.ask.history)
            self.markDirty()
        }
    }

    /// Opens the meeting a citation points to, at its line. Switching meetings waits until recording stops.
    func openCitation(_ citation: AskCitation) {
        open(meetingID: citation.meetingID, kind: citation.kind, segmentID: citation.segmentID)
    }

    // MARK: Meeting search

    func focusSearch() { search.focus() }

    // Archived material must not show up in search results or in Ask citations.
    nonisolated private static func searchableRecord(_ record: MeetingRecord) -> MeetingRecord {
        var searchable = record
        searchable.prep = MeetingPrep(sessionID: record.id)
        searchable.lookups = nil
        return searchable
    }

    func buildSearchIndex(_ snapshot: [MeetingRecord]) {
        search.buildTask?.cancel()
        search.buildTask = Task { [weak self] in
            let built = await Task.detached(priority: .utility) { MeetingSearchIndex(records: snapshot.map(TranscriptModel.searchableRecord)) }.value
            guard let self, !Task.isCancelled, !self.search.indexReady else { return }
            self.search.index = built
            self.search.indexReady = true
            if !self.search.query.isEmpty { self.runSearch() }
        }
    }

    /// Brings saved changes into the index. Builds it now if the background build has not finished.
    func refreshSearchIndex() {
        // A query can arrive before disk load. Leave the index pending so the
        // background build can install all saved meetings and rerun that query.
        guard isLoaded else { return }
        if !search.indexReady {
            search.buildTask?.cancel()
            search.index = MeetingSearchIndex(records: records.values.map(Self.searchableRecord))
            search.indexReady = true
            search.stale = []
            return
        }
        for id in search.stale {
            if let record = records[id] { search.index.update(Self.searchableRecord(record)) } else { search.index.remove(id) }
        }
        search.stale = []
    }

    func runSearch() {
        let query = search.query
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if !search.hits.isEmpty { search.hits = [] }
            return
        }
        refreshSearchIndex()
        search.hits = search.index.search(query)
    }

    func openSearchHit(_ hit: MeetingSearchHit) {
        open(meetingID: hit.meetingID, kind: hit.kind, segmentID: hit.segmentID)
    }

    private func open(meetingID: UUID, kind: MeetingSearchHit.Kind, segmentID: UUID?) {
        if meetingID != session.id {
            guard !recording, !starting else {
                errorMessage = "Stop recording to open another meeting."
                return
            }
            guard records[meetingID] != nil else { return }
            selectSavedMeeting(meetingID)
        }
        guard session.id == meetingID else { return }
        switch kind {
        case .notes:
            documentTab = "notes"; writeUps.notesMode = "notes"
        case .writeUp:
            documentTab = "notes"; writeUps.notesMode = "writeUp"
        case .prep:
            return
        case .title, .transcript:
            if let segmentID, session.segment(withID: segmentID) != nil { showSegment(segmentID) } else { documentTab = "transcript" }
        }
    }
}
