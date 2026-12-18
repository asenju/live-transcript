import AppKit
import SwiftUI
import UniformTypeIdentifiers
import TranscriptCore

@MainActor final class TranscriptModel: ObservableObject {
    @Published private(set) var session = TranscriptSession()
    /// Sidebar rows. Full records stay in `records` so saves do not redraw the sidebar.
    @Published private(set) var meetings: [MeetingSummary] = []
    private(set) var records: [UUID: MeetingRecord] = [:]
    private var trashedMeetings: Set<UUID> = []
    @Published private(set) var meetingTitle = "Untitled meeting"
    @Published private(set) var customTitle: String?
    var displayTitle: String { customTitle ?? meetingTitle }
    @Published private(set) var meetingEvent: ScheduledMeeting?
    @Published var meetingNotes = "" { didSet { if !restoringMeeting { answerIndex = nil; refreshTypedEvidence(); markDirty(); scheduleNotesRecovery() } } }
    @Published private(set) var scheduledMeetings: [ScheduledMeeting] = []
    @Published var documentTab = "transcript"
    let calendar = MeetingCalendar()
    private var restoringMeeting = false
    private var manualMeetingSelection = false
    private var didAutoSelect = false
    private var library: MeetingLibrary { MeetingLibrary(directory: fileURL.deletingLastPathComponent().appendingPathComponent("meetings")) }
    @Published var captureMode: SpeechCaptureMode = .meetingAndMicrophone {
        didSet { UserDefaults.standard.set(captureMode.rawValue, forKey: PreferenceKey.captureMode) }
    }
    @Published private(set) var captureSource = "Mac audio · on this Mac"
    @Published private(set) var followUps: [SuggestedFollowUp] = []
    @Published private(set) var suggestionStatus = ""
    @Published private(set) var suggesting = false
    private var suggestionWorker: Task<Void, Never>?
    private var suggestionRevision = UUID()
    private var lastSuggestionAt = Date.distantPast
    private var suggestionSegmentCount = 0
    private var answerIndex: LiveAnswerIndex?
    @Published private(set) var personalAnswers: [PersonalAnswer] = []
    @Published private(set) var personalProject: String?
    @Published private(set) var personalProjects: [String] = []
    @Published private(set) var personalIssue: String?
    private var personalIndex = PersonalAnswerIndex([])
    @Published private(set) var vocabularyText = ""
    @Published private(set) var vocabularySuggestions: [VocabularySuggestion] = []
    private var vocabularyWorker: Task<Void, Never>?
    private var vocabularyReviewID: UUID?
    @Published private(set) var vocabularyReadError = false
    @Published private(set) var connected = ConnectedAnswers() {
        didSet { dailySourcesChanged = true }
    }
    private var dailySourcesChanged = true
    @Published private(set) var availableSources = 0
    @Published private(set) var syncStatus: String?
    @Published private(set) var syncing = false
    @Published var showSources = false
    private var sourceWorker: Task<Void, Never>?
    private var sourceGeneration = UUID()
    private var indexWorker: Task<Void, Never>?
    private var indexGeneration = UUID()
    private var nextRefresh = Date.distantPast
    var gitHub = GitHubMain()
    private var gitHubWorker: Task<Void, Never>?
    private var gitHubGeneration = UUID()
    private var nextGitHubCheck = Date.distantPast
    private var cacheUnreadable = false
    private var noteLinks: LocalNoteLinks {
        LocalNoteLinks(directory: fileURL.deletingLastPathComponent().appendingPathComponent("LocalNoteLinks"))
    }
    @Published private(set) var performance = MeetingPerformance()
    private var answerClock = AnswerClock()
    private var previewReadyAt: TimeInterval?
    private var finalizingPreview: (text: String, missing: [String], at: TimeInterval)?
    private func finishTiming(_ id: UUID, at now: TimeInterval, partial: Bool) {
        var updated = performance
        if answerClock.finish(id, readyAt: now, partial: partial, into: &updated) {
            performance = updated
            markDirty()
        }
    }
    @Published private(set) var liveHint: LiveHint? {
        didSet {
            if oldValue?.id != liveHint?.id { draftTask?.cancel(); draftTask = nil }
            guard recording, let hint = liveHint, !hint.requested, let text = hint.readyText else {
                previewReadyAt = nil
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            let kept = oldValue?.interim == true && oldValue?.readyText == text && oldValue?.unanswered == hint.unanswered
            let start: TimeInterval
            if let preview = finalizingPreview, preview.text == text, preview.missing == hint.unanswered {
                start = preview.at
            } else { start = kept ? (previewReadyAt ?? now) : now }
            previewReadyAt = hint.interim ? start : nil
            if !hint.interim, let id = hint.segmentID {
                finishTiming(id, at: start, partial: !hint.unanswered.isEmpty)
            }
        }
    }
    private var evidenceIndex: AnswerEvidenceIndex? {
        didSet {
            previewSelection = nil
            callerTurn = LiveQuestionTurn()
        }
    }
    private var draftTask: Task<Void, Never>?
    private var lastPreviewSelection = -Double.infinity
    private var callerTurn = LiveQuestionTurn()
    private var previewSelection: (query: String, result: AnswerEvidence)?
    private var notesIndexTask: Task<Void, Never>?
    @Published private(set) var automaticAnswers = (UserDefaults.standard.object(forKey: PreferenceKey.automaticAnswers) as? Bool)
        ?? (UserDefaults.standard.object(forKey: "assistant.answers") as? Bool) ?? true
    private var requestedAnswers: Set<UUID> = []
    private var automaticQuestions: Set<UUID> = []
    private var answerStarts: [Date] = []
    private var answerResume: Task<Void, Never>?
    private var answerRetries = AnswerRetryTracker()
    private var contextRetryWake: Task<Void, Never>?
    private var notesRecovery: Task<Void, Never>?
    private var answerDetails: [UUID: String] = [:]
    var answering: Bool { answerWorker != nil }
    var queuedQuestions: [MeetingQuestion] {
        QuestionQueue.ordered(in: session, excluding: Set(answers.keys).union(answerStatus.keys.filter { $0 != activeQuestion }), requested: requestedAnswers).filter { automaticQuestions.contains($0.id) || requestedAnswers.contains($0.id) }
    }
    var currentQuestion: MeetingQuestion? {
        let latestReady = session.questions.reversed().first { answers[$0.id]?.isReady == true && session.speaker(for: $0) != .you }
        if !recording && automaticQuestions.isEmpty { return latestReady }
        let ordered = QuestionQueue.ordered(in: session).filter {
            (automaticQuestions.contains($0.id) || requestedAnswers.contains($0.id)) &&
            (answers[$0.id]?.isReady == true || (answers[$0.id] == nil && (answerStatus[$0.id] == nil || activeQuestion == $0.id)))
        }
        return ordered.first ?? latestReady
    }
    var currentFollowUp: SuggestedFollowUp? {
        followUps.last.flatMap { item in session.segments.suffix(20).contains(where: { $0.id == item.segmentID }) ? item : nil }
    }
    @Published private(set) var selectedFollowUpID: String?
    var displayedFollowUp: SuggestedFollowUp? {
        followUps.first { $0.id == selectedFollowUpID } ?? currentFollowUp
    }
    var speakingLabel: String {
        if !recording { return "" }
        let mic = live.microphoneLevel > 0.035, playback = live.playbackLevel > 0.035
        if mic && playback { return "Both inputs active" }
        if mic { return "You · microphone active" }
        if playback { return "Other side · Mac audio active" }
        return "Listening"
    }
    @Published private(set) var answersEnabled = false
    @Published private(set) var answers: [UUID: SuggestedAnswer] = [:]
    @Published private(set) var answerStatus: [UUID: String] = [:]
    @Published var selectedQuestion: UUID?
    @Published var sidebar = "answers"
    @Published var assistantNavigationID = UUID()
    private var dailyAnswers: DailyBriefAnswers?
    private var dailyEvent: ScheduledMeeting?
    private(set) var dailyTask: Task<Void, Never>?
    private(set) var dailyScheduleTask: Task<Void, Never>?
    @Published private(set) var dailyCount = 0
    @Published private(set) var automaticNotes: DailyAutomation?
    private var dailyInput: DailyAutomation.Schedule?
    private(set) var dailyWorker: Task<Void, Never>?
    private var nextDailyCheck = Date.distantPast
    private var dailyRoot: URL? { connected.settings.dailyNotes }
    // Round-trip existing records without using old attachments or lookups for Q&A.
    private var archivedPrep = MeetingPrep(sessionID: UUID())
    private var archivedLookups: [Lookup]?
    private var notesContext: MeetingPrep { MeetingPrep(sessionID: session.id) }
    @Published var assistantUpdates = AssistantUpdateInbox()
    var unreadAnswers: Set<UUID> {
        Set(assistantUpdates.items.filter { $0.kind == .answer }.compactMap { UUID(uuidString: $0.itemID) })
    }
    @Published private(set) var pingsEnabled = true
    @Published private(set) var notificationStatus: String?
    @Published private(set) var activeQuestion: UUID?
    let notifications = AnswerNotifications()
    private var answerWorker: Task<Void, Never>?
    private var answerRevision = UUID()
    private var answerRequests = 0
    private var notesCheckedQuestions: Set<UUID> = []
    private var manualAnswerSources: Set<UUID> = []
    /// Partial speech and input levels; observed only by the views that show them.
    let live = LiveAudioState()
    let saveStatus = SaveStatus()
    let find = FindState()
    /// Write-up, Ask, and meeting search. Separate objects so their updates redraw only their views.
    let writeUps = WriteUpState()
    let ask = AskState()
    let search = MeetingSearchState()
    let overlay = OverlayState()
    @Published private(set) var recording = false {
        didSet {
            if !recording {
                callerTurn = LiveQuestionTurn(); answerClock = AnswerClock(); previewReadyAt = nil
                playbackStatus = nil
                playbackUnavailable = false
            }
        }
    }
    @Published private(set) var starting = false {
        didSet { if starting { cancelSourceRefresh(); checkGitHubIfDue(force: true) } }
    }
    @Published private(set) var captureStatus = "Ready"
    /// A problem that does not stop recording, such as a silent microphone.
    @Published private(set) var captureWarning: String?
    @Published private(set) var playbackStatus: PlaybackMonitor.Status?
    @Published private(set) var playbackUnavailable = false
    func retryMacAudio() {
        guard recording, captureMode.includesMeetingAudio else { return }
        speech.retryMacAudio()
    }
    @Published private(set) var recordingStartedAt: Date?
    /// False until saved meetings finish loading off the main thread.
    @Published private(set) var isLoaded = false
    /// Shown in Q&A when Jev is unreachable or segments could not be checked.
    @Published private(set) var assistantNotice: String?
    @Published private(set) var meetingStartOffer: ScheduledMeeting?
    private var offeredMeetings: Set<String> = []
    private var offerTimer: Timer?
    private var awakeActivity: NSObjectProtocol?
    private var captureGeneration = UUID()
    private var startupTimeout: Task<Void, Never>?
    @Published private(set) var insightsEnabled = false
    @Published private(set) var analyzing = false
    @Published private(set) var isDemo = false
    @Published var errorMessage: String?
    @Published private(set) var recoverySettings: RecordingSettings?
    @Published var insightStatus = "Cloud insights are off"
    @Published var selectedSegment: UUID?
    private let speech = SpeechCapture()
    private var revision = UUID()
    private var backlog = AnalysisBacklog()
    private var analysisTasks: [UUID: Task<Void, Never>] = [:]
    private var analysisResume: Task<Void, Never>?
    private var keyLoad: Task<Void, Never>?
    private var analysisBackoff = RetryBackoff(base: 2, maximum: 60)
    private var savePolicy = SaveCoalescingPolicy()
    private var saveTimer: Task<Void, Never>?
    private var saveRetry: Task<Void, Never>?
    private var saveBackoff = RetryBackoff(base: 2, maximum: 60)
    private let saveQueue = DispatchQueue(label: "LiveTranscript.save", qos: .utility)
    private let fileURL: URL
    private let automaticallyAssist: Bool
    private var apiKey = ""
    private var initialized = false

    private func assistantPreference(_ name: String) -> Bool {
        UserDefaults.standard.object(forKey: "assistant." + name) as? Bool ?? true
    }
    private func restoreAssistantPreferences() {
        pingsEnabled = AppProfile.privateSetup && assistantPreference("notifications")
        enableInsights(AppProfile.privateSetup && assistantPreference("insights"), remember: false)
    }

    init(storageDirectory: URL? = nil, automaticallyAssist: Bool = true) {
        UserDefaults.standard.register(defaults: Preferences.defaults)
        self.automaticallyAssist = automaticallyAssist
        fileURL = (storageDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppProfile.directoryName)).appendingPathComponent("session.json")
        captureMode = UserDefaults.standard.string(forKey: PreferenceKey.captureMode).flatMap(SpeechCaptureMode.init(rawValue:)) ?? .meetingAndMicrophone
        loadVocabulary()
        notifications.onOpen = { [weak self] itemID, kind, sessionID in
            guard kind != .lookup, let self else { return }
            if self.session.id != sessionID {
                guard !self.recording, !self.starting else { return }
                self.selectSavedMeeting(sessionID)
            }
            guard self.session.id == sessionID else { return }
            let resolvedID = kind == .followUp
                ? self.followUps.first(where: { AnswerNotifications.token(for: $0.id) == itemID })?.id ?? itemID : itemID
            self.openAssistantUpdate(itemID: resolvedID, kind: kind)
        }
        speech.earlyQuestionResults = { [weak self] in self?.automaticAnswers == true }
        speech.onPlaybackChange = { [weak self] recovered in
            guard let self, self.recording else { return }
            self.playbackUnavailable = !recovered
            if recovered { self.performance.recovered() } else { self.performance.interrupted() }
            self.markDirty()
        }
        speech.onSignalStatus = { [weak self] status in
            guard let self, self.recording, self.playbackStatus != status else { return }
            if self.playbackStatus == nil || status == nil {
                self.performance.signalChanged(restored: status == nil)
                self.markDirty()
            }
            self.playbackStatus = status
        }
        speech.onSourceSelected = { [weak self] name in self?.captureSource = name }
        speech.onStatus = { [weak self] status in self?.captureStatus = status }
        speech.onLevels = { [weak self] mic, playback in
            guard let live = self?.live else { return }
            if live.microphoneLevel != mic { live.microphoneLevel = mic }
            if live.playbackLevel != playback { live.playbackLevel = playback }
        }
        speech.onInterim = { [weak self] text, side in
            guard let self else { return }
            if self.live.interim != text { self.live.interim = text }
            self.previewQuestion(text, side: side)
        }
        speech.onWarning = { [weak self] warning in
            guard let self, self.captureWarning != warning else { return }
            self.captureWarning = warning
        }
        speech.onFinalWithSource = { [weak self] text, source in self?.append(text, source: source) }
        speech.vocabulary = { [weak self] in self?.speechVocabulary() ?? [] }
        speech.onError = { [weak self] failure in
            guard let self else { return }
            self.captureGeneration = UUID()
            self.startupTimeout?.cancel()
            self.recording = false
            self.starting = false
            self.recordingStartedAt = nil
            self.endKeepAwake()
            self.captureStatus = "Recording stopped: \(failure.message)"
            self.recoverySettings = failure.settings
            self.errorMessage = failure.message
            self.flushSave()
        }
        if automaticallyAssist { calendar.didRefresh = { [weak self] in self?.calendarChanged() } }
        initialized = true
        if automaticallyAssist { restoreAssistantPreferences() }
        else { insightStatus = "Preview · cloud assistance off" }
        offerTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.checkMeetingStartOffer(); self?.refreshDueSources() }
        }
        let directory = fileURL.deletingLastPathComponent()
        if storageDirectory != nil {
            // Offline fixtures pass a directory and expect a restored model immediately.
            applyLoaded(Self.loadFromDisk(directory: directory))
        } else {
            Task { [weak self] in
                let loaded = await Task.detached(priority: .userInitiated) { Self.loadFromDisk(directory: directory) }.value
                self?.applyLoaded(loaded)
            }
        }
    }

    private struct LoadedLibrary: Sendable {
        var records: [MeetingRecord] = []
        var unreadable = 0
        var error: String?
        var legacySession: TranscriptSession?
        var legacyPrep: MeetingPrep?
        var legacyAnswers: SavedAnswers?
    }

    /// Reads every saved meeting and the pre-library files. Runs off the main thread.
    nonisolated private static func loadFromDisk(directory: URL) -> LoadedLibrary {
        var loaded = LoadedLibrary()
        let decoder = JSONDecoder()
        if let data = try? Data(contentsOf: directory.appendingPathComponent("session.json")) {
            loaded.legacySession = try? decoder.decode(TranscriptSession.self, from: data)
        }
        if let data = try? Data(contentsOf: directory.appendingPathComponent("prep.json")) {
            loaded.legacyPrep = try? decoder.decode(MeetingPrep.self, from: data)
        }
        if let data = try? Data(contentsOf: directory.appendingPathComponent("answers.json")) {
            loaded.legacyAnswers = try? decoder.decode(SavedAnswers.self, from: data)
        }
        do {
            let result = try MeetingLibrary(directory: directory.appendingPathComponent("meetings")).load()
            loaded.records = result.records
            loaded.unreadable = result.unreadable
        } catch { loaded.error = error.localizedDescription }
        return loaded
    }

    private func applyLoaded(_ loaded: LoadedLibrary) {
        if let legacy = loaded.legacySession { session = legacy }
        archivedPrep = loaded.legacyPrep.flatMap { $0.sessionID == session.id ? $0 : nil } ?? notesContext
        if let saved = loaded.legacyAnswers, saved.sessionID == session.id {
            answers = saved.answers
            followUps = saved.followUps ?? []
            selectedFollowUpID = currentFollowUp?.id
            restoreUpdates(saved)
            answerRequests = saved.requests ?? saved.answers.count
            answerDetails = saved.details ?? [:]
        }
        selectedQuestion = session.questions.last?.id
        records = Dictionary(loaded.records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        meetings = loaded.records.map(\.summary)
        buildSearchIndex(loaded.records)
        isLoaded = true
        do { connected = try ConnectedAnswers.read(connectedFile) }
        catch { cacheUnreadable = true; syncStatus = "Couldn’t read the source index. The file has been left untouched." }
        calendar.collectDaily = connected.settings.automaticDaily == true
        calendar.matchGranolaInvites = connected.settings.usesConnector
        if let error = loaded.error {
            errorMessage = "Saved meetings could not be opened: \(error)"
        } else {
            if let record = loaded.records.first(where: { $0.id.uuidString == UserDefaults.standard.string(forKey: "activeMeetingID") }) ?? loaded.records.first {
                restore(record)
            } else if loaded.unreadable == 0 {
                meetingTitle = session.segments.isEmpty ? "Untitled meeting" : "Previous conversation"
                flushSave()
            }
            if loaded.unreadable > 0 { errorMessage = "\(loaded.unreadable) saved meeting file(s) could not be read. They have been left untouched." }
        }
        if loaded.records.isEmpty { reloadPersonalAnswers() }
        if automaticallyAssist {
            if calendar.collectDaily { calendar.refresh() } else { calendarChanged() }
            if !cacheUnreadable && !connected.settings.enabled && !UserDefaults.standard.bool(forKey: SourceOnboarding.completionKey) {
                showSources = true
            }
            refreshDueSources()
        }
    }
    func toggleRecording() async {
        if recording || starting {
            captureGeneration = UUID(); startupTimeout?.cancel()
            let wasRecording = recording
            speech.stop(); recording = false; starting = false; captureStatus = "Stopped"
            recordingStartedAt = nil; endKeepAwake()
            flushSave()
            if wasRecording {
                writeUpAfterRecording()
                if connected.settings.enabled { refreshSources() }
                refreshVocabularySuggestions()
            }
            return
        }
        guard isLoaded else { return }
        if isDemo { exitDemo() }
        clearVocabularyReview()
        if automaticallyAssist {
            calendarChanged()
            // Once capture starts the calendar cannot switch sessions.
            await dailyScheduleTask?.value
            guard !isDemo, !Task.isCancelled else { return }
            guard !starting, !recording else { return }
        }
        liveHint = nil
        meetingStartOffer = nil
        starting = true
        captureStatus = "Starting…"
        let generation = UUID()
        captureGeneration = generation
        startupTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard let self, self.captureGeneration == generation, self.starting else { return }
            self.captureGeneration = UUID(); self.speech.stop(); self.starting = false; self.recording = false
            self.captureStatus = "Audio could not start. Check any open macOS permission prompt, then start recording again."
            self.errorMessage = self.captureStatus
        }
        defer {
            if captureGeneration == generation { startupTimeout?.cancel(); starting = false }
        }
        do {
            dismissError()
            try await speech.start(mode: captureMode, tuning: SpeechTuning.current())
            guard captureGeneration == generation else { return }
            recording = true
            recordingStartedAt = Date()
            beginKeepAwake()
        } catch is CancellationError {
            if captureGeneration == generation { recording = false; captureStatus = "Stopped" }
        } catch {
            guard captureGeneration == generation else { return }
            recording = false
            captureStatus = "Recording stopped: \(error.localizedDescription)"
            recoverySettings = (error as? SpeechCaptureFailure)?.settings
            errorMessage = error.localizedDescription
        }
    }
    func dismissError() {
        errorMessage = nil
        recoverySettings = nil
    }
    func openRecordingSettings(_ settings: RecordingSettings) {
        let instructions = errorMessage
        dismissError()
        if !NSWorkspace.shared.open(settings.url) {
            errorMessage = instructions ?? "Open System Settings to change recording permissions."
        }
    }
    func enableInsights(_ enabled: Bool, remember: Bool = true) {
        if remember { UserDefaults.standard.set(enabled, forKey: "assistant.insights") }
        cancelAnalysis()
        cancelAnswerWork(); cancelSuggestions()
        insightsEnabled = false; answersEnabled = false
        apiKey = ""
        keyLoad?.cancel(); keyLoad = nil
        guard AppProfile.privateSetup && enabled else {
            insightStatus = "Cloud insights are off"
            enableAnswers(false, remember: false)
            return
        }
    }
    func credentialsChanged() {
        restoreAssistantPreferences()
    }
    // MARK: Live answers

    struct LiveHint {
        let id = UUID()
        var localQuery: String?
        var segmentID: UUID?
        var readyText: String? { draft ?? (match?.kind == .prepared ? match?.source.text : nil) }
        var extracted = false
        var unanswered: [String] {
            LiveQuestions.visibleGaps(personal?.gaps ?? localEvidence?.unanswered ?? [], prompt: text, interim: interim)
        }
        var personal: PersonalReply?
        var pendingDecision: AnswerEvidence?
        var localEvidence: AnswerEvidence?

        mutating func apply(_ result: AnswerEvidence) {
            if result.check != nil || match?.source.id != result.sources.first?.id { match = result.preview }
            message = result.check
            localEvidence = result
            pendingDecision = result.decision == nil ? nil : result
            if let reply = result.reply {
                draft = reply
                extracted = true
                evidence = result.sources
            }
        }
        var draft: String?
        var drafting = false
        var evidence: [MeetingNoteSource] = []
        let text: String
        var questionID: UUID?
        var match: LiveNoteMatch?
        var requested = false
        var interim = false
        var message: String?
        var waitingForSpeech = false
    }

    func setAutomaticAnswers(_ enabled: Bool) {
        automaticAnswers = enabled
        UserDefaults.standard.set(enabled, forKey: PreferenceKey.automaticAnswers)
        if !enabled {
            callerTurn = LiveQuestionTurn()
            automaticQuestions.removeAll()
            if liveHint?.requested == false { liveHint = nil }
            if let id = activeQuestion, !requestedAnswers.contains(id) { cancelAnswerWork(); drainAnswers() }
        }
    }

    private func clearNoteEvidence() {
        notesIndexTask?.cancel(); draftTask?.cancel()
        previewSelection = nil; evidenceIndex = nil
        if #available(macOS 26, *) { Task { await LocalDraftWriter.shared.release() } }
    }

    private func refreshTypedEvidence() {
        evidenceIndex = nil
        notesIndexTask?.cancel()
        if liveHint?.drafting == true || liveHint?.draft != nil { liveHint = nil }
        guard !meetingNotes.isEmpty else { return }
        let current = notesContext, notes = meetingNotes
        notesIndexTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            let next = await Task.detached {
                AnswerEvidenceIndex(prep: current, notes: notes, references: [], history: [])
            }.value
            guard let self, !Task.isCancelled, self.session.id == current.sessionID else { return }
            self.evidenceIndex = next
            self.resumeLocalDraft()
        }
    }

    private func resumeLocalDraft() {
        guard let hint = liveHint, hint.personal == nil, !hint.waitingForSpeech, !hint.drafting, hint.draft == nil || hint.pendingDecision != nil,
              hint.requested || automaticAnswers, !isDemo, hint.match?.kind != .prepared, hint.match?.kind != .missing,
              hint.questionID.flatMap({ answers[$0]?.isReady }) != true,
              let evidenceIndex else { return }
        let query = hint.localQuery ?? hint.text
        if hint.interim {
            // Recognition can take the whole second to commit a turn. Only
            // consider a bounded source selection on a developed second part.
            guard recording, hint.draft != nil, let choice = hint.pendingDecision?.decision,
                  choice.question.split(separator: " ").count >= 5,
                  ProcessInfo.processInfo.systemUptime - lastPreviewSelection > 3 else { return }
        }
        guard let evidence = hint.pendingDecision ?? guidance(query, match: hint.match, line: hint.segmentID.flatMap { session.segment(withID: $0) })
                ?? evidenceIndex.lookup(query, preferred: hint.match) else {
            if hint.match?.kind == .related && !hint.requested {
                liveHint?.match = nil
                liveHint?.message = "No supported answer in your notes or connected sources."
            }
            return
        }
        var pending = hint
        pending.apply(evidence)
        liveHint = pending
        // Never let a generator fill a missing clause from the other clause.
        guard evidence.decision != nil || (pending.draft == nil && pending.unanswered.isEmpty && evidence.check == nil) else { return }
        guard !recording || hint.requested || ProcessInfo.processInfo.thermalState == .nominal,
              ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue,
              !ProcessInfo.processInfo.isLowPowerModeEnabled || hint.requested else { return }
        guard #available(macOS 26, *) else { return }
        // Subtract time already spent waiting for recognition. Never queue
        // another generation or delay an answer that has already been verified.
        let now = ProcessInfo.processInfo.systemUptime
        let signal = !hint.requested && recording ? (speech.lastPlaybackSignal ?? now) : now
        let budget = min(0.67, 0.88 - max(0, now - signal))
        guard budget > 0.12 else { return }
        if hint.interim { lastPreviewSelection = now }
        pending.drafting = true
        pending.pendingDecision = nil
        liveHint = pending
        let meeting = session.id
        draftTask = Task { [weak self] in
            let timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(budget)) } catch { return }
                guard let self, self.session.id == meeting, self.liveHint?.id == hint.id else { return }
                self.draftTask?.cancel()
                self.liveHint?.drafting = false
            }
            defer { timeout.cancel() }
            let selected: AnswerEvidence?
            let draft: String?
            if evidence.decision != nil {
                selected = await LocalDraftWriter.shared.resolve(evidence)
                draft = nil
            } else {
                selected = nil
                draft = await LocalDraftWriter.shared.compose(query, evidence: evidence)
            }
            guard let self, !Task.isCancelled, self.session.id == meeting, self.liveHint?.id == hint.id else { return }
            self.liveHint?.drafting = false
            guard ProcessInfo.processInfo.systemUptime - now < budget else { return }
            if let selected {
                if hint.interim { self.previewSelection = (query, selected) }
                self.liveHint?.apply(selected)
            } else if let draft {
                self.liveHint?.draft = draft
                self.liveHint?.evidence = evidence.sources
            }
        }
    }

    private func localQuery(_ text: String, line: Segment) -> String {
        let index = session.index(ofSegment: line.id) ?? 0
        return LiveQuestions.localQuery(text, line: line, previous: precedingCaller(at: index))
    }

    private func precedingCaller(at index: Int) -> Segment? {
        guard var prior = priorTurn(at: index), SpeakerSide.from(source: prior.source) == .other else { return nil }
        // A setup, a first question and a follow-up may be three separate results.
        // Only enrich a temporary copy used for retrieval.
        if let first = LiveQuestions.latest(in: prior.text), let pos = session.index(ofSegment: prior.id),
           let setup = priorTurn(at: pos) {
            let joined = LiveQuestions.localQuery(first, line: prior, previous: setup)
            if joined.count > prior.text.count { prior.text = joined }
        }
        return prior
    }

    // Pass over one brief microphone acknowledgment, never a substantive reply.
    private func priorTurn(at index: Int) -> Segment? {
        guard index > 0 else { return nil }
        let previous = session.segments[index - 1]
        if index > 1, SpeakerSide.from(source: previous.source) == .you,
           LiveQuestions.isBriefAcknowledgment(previous.text) {
            return session.segments[index - 2]
        }
        return previous
    }

    private func localMatch(_ text: String, line: Segment? = nil) -> LiveNoteMatch? {
        if answerIndex == nil { answerIndex = LiveAnswerIndex(prep: notesContext, notes: meetingNotes) }
        let direct = answerIndex?.match(text)
        // On-device punctuation can split a setup and a short follow-up into
        // separate results. Use the setup for retrieval only, never as a new quote.
        guard direct?.kind != .prepared, direct?.kind != .missing,
              text.split(whereSeparator: \.isWhitespace).count <= 9,
              line == nil || SpeakerSide.from(source: line?.source) == .other else { return direct }
        let previous: Segment?
        if let line, let index = session.index(ofSegment: line.id), index > 0 {
            previous = session.segments[index - 1]
        } else { previous = line == nil ? session.segments.last : nil }
        guard let previous, SpeakerSide.from(source: previous.source) == .other,
              (line?.timestamp ?? Date()).timeIntervalSince(previous.timestamp) <= 5,
              previous.text.count <= 200,
              !previous.text.hasSuffix("?") || text.lowercased().hasPrefix("or "),
              let combined = answerIndex?.match(previous.text + " " + text),
              combined.kind == .related else { return direct }
        return combined
    }

    private func guidance(_ query: String, match: LiveNoteMatch?, line: Segment? = nil) -> AnswerEvidence? {
        guard let index = answerIndex else { return nil }
        if match?.kind != .missing, query.localizedCaseInsensitiveContains("who") {
            let end = line.flatMap { session.index(ofSegment: $0.id) } ?? session.segments.count
            if let recap = AnswerEvidence.outreachRecap(query, before: session.segments[..<end], at: line?.timestamp ?? Date()) {
                return recap
            }
        }
        // Reuse a preview only when final recognition preserved the entire
        // question and the current evidence index. A correction invalidates it.
        if let previewSelection {
            if liveHint?.interim == true, match?.kind != .missing, match?.kind != .prepared,
               previewSelection.query.trimmingCharacters(in: CharacterSet(charactersIn: "?.!"))
                .caseInsensitiveCompare(query.trimmingCharacters(in: CharacterSet(charactersIn: "?.!"))) == .orderedSame {
                return previewSelection.result
            }
            self.previewSelection = nil
        }
        if let evidenceIndex {
            let prior = liveHint.flatMap { $0.requested ? nil : $0.localEvidence }
            return evidenceIndex.guidance(for: query, using: index, match: match, retaining: prior)
        }
        return nil
    }

    private var pendingPreview: Task<Void, Never>?

    /// Transient only. Never save, ping, or send an interim transcript to a service.
    func previewQuestion(_ text: String, side: SpeakerSide) {
        // A handoff must not erase the passage while the listener starts replying.
        guard !text.isEmpty, side != .you, side != .mixed else { return }
        guard automaticAnswers, !isDemo, side == .other else { return }
        let now = Date()
        callerTurn.begin(at: now, interim: text)
        let lookupText = callerTurn.searchText(text, at: now)
        // Speech can deliver many revisions in one run-loop turn. Process
        // the newest once per burst. Final results bypass the delay entirely.
        pendingPreview?.cancel()
        let generation = revision
        pendingPreview = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            guard let self, self.revision == generation, self.automaticAnswers, self.recording else { return }
            self.displayPreview(lookupText, side: side)
        }
    }

    private func automaticQuery(_ text: String, line: Segment, index: Int, final: Bool) -> String {
        let previous = precedingCaller(at: index)
        // The turn owns preceding questions. localQuery can still supply
        // a descriptive setup or repair an explicitly corrected clause.
        let correction = line.text.range(of: #"(?i)^(?:sorry|i mean|rather|no[,]? i meant|actually)\b"#, options: .regularExpression) != nil
        let setup = previous.flatMap { correction || LiveQuestions.latest(in: $0.text) == nil ? $0 : nil }
        let piece = LiveQuestions.localQuery(text, line: line, previous: setup)
        return callerTurn.query(piece, at: line.timestamp, final: final, utterance: line.text)
    }

    private func detectedQuestion(_ text: String, side: SpeakerSide) -> String? {
        if side == .other, !dailySourcesChanged, let prepared = automaticNotes?.recognized(text, event: meetingEvent) {
            return prepared
        }
        return LiveQuestions.latest(in: text)
    }

    private func displayPreview(_ text: String, side: SpeakerSide) {
        if side == .other, LiveQuestions.readingMessage(text, before: session.segments.suffix(2), at: Date()) { return }
        let question = detectedQuestion(text, side: side)
        // The first few words of a follow-up often aren't a question
        // yet. Never clear an on-screen fact for that incomplete fragment.
        if question == nil, liveHint?.readyText != nil || LiveQuestions.isChatter(text) { return }
        let prompt = question ?? text
        let query = question.map {
            let line = Segment(text: text, source: side.sourceLabel)
            return automaticQuery($0, line: line, index: session.segments.count, final: false)
        } ?? prompt
        if let last = liveHint, last.interim, last.text == prompt, last.localQuery == query { return }
        // An incomplete request can still lack a subject. Some final
        // prepositions already have their object earlier in the question.
        if question != nil, !prompt.hasSuffix("?"),
           !LiveQuestions.hasCompleteEnding(prompt),
           prompt.range(of: #"(?i)\b(?:the|to|on|in|about|of|for|from|what|where|when|can|would|could|did|do|does|will|ask|tell|give|and|or)(?: (?:you|we|they|it))?$"#, options: .regularExpression) != nil { return }
        if answerIndex == nil { answerIndex = LiveAnswerIndex(prep: notesContext, notes: meetingNotes) }
        if question != nil, let saved = personalHint(query, prompt: prompt, requested: false) {
            liveHint = saved
            return
        }
        var passage = question == nil ? answerIndex?.context(for: prompt) : answerIndex?.match(query)
        if question != nil, let guidance = guidance(query, match: passage) {
            var hint = LiveHint(localQuery: query, text: prompt, interim: true)
            hint.apply(guidance)
            liveHint = hint
            if hint.pendingDecision != nil { resumeLocalDraft() }
            return
        }
        var evidence: AnswerEvidence?
        // A partial like "how do you handle" is easily mistaken for a question
        // about team responsibilities. Wait for an actual subject before showing it.
        if question != nil, passage?.kind != .prepared, passage?.kind != .missing, let index = evidenceIndex {
            let preview = index.previewQuery(query)
            evidence = index.lookup(preview, preferred: passage)
            if preview != query && evidence?.reply == nil {
                evidence = index.lookup(query, preferred: passage)
            }
            passage = evidence?.preview
        }
        // Short, incomplete prompts are often revised in the next partial.
        // Keep exact matches immediate and wait for context before showing a guess.
        let enoughContext = prompt.hasSuffix("?") || question == nil ||
            prompt.split(whereSeparator: \.isWhitespace).count >= 5
        guard let match = passage, match.kind != .related || enoughContext else {
            if LiveQuestions.quietWithoutEvidence(query) { return }
            if liveHint?.interim == true || (question != nil && liveHint?.requested == false) { liveHint = nil }
            return
        }
        var hint = LiveHint(localQuery: query, text: prompt, match: match, interim: true)
        if let evidence { hint.apply(evidence) }
        liveHint = hint
    }

    func answerNow() {
        guard isLoaded else { return }
        sidebar = "answers"
        if isDemo {
            if let question = session.questions.last {
                liveHint = LiveHint(text: question.text, questionID: question.id, requested: true)
                openQuestion(question.id)
            }
            return
        }
        if recording && !live.interim.isEmpty { speech.finishCurrentLine() }
        let selected = recording ? nil : find.currentID ?? selectedSegment
        guard let (line, question) = LiveQuestions.target(in: session, selected: selected) else {
            liveHint = LiveHint(text: "Waiting for speech", requested: true,
                                message: "Click Answer now once a question appears in the transcript.", waitingForSpeech: true)
            return
        }
        showAnswer(for: question, line: line, requested: true)
    }

    func answerQuestion(_ question: MeetingQuestion) {
        guard isLoaded, let current = session.questions.first(where: { $0.id == question.id }),
              let line = session.segment(withID: current.segmentID) else { return }
        openQuestion(current.id)
        showAnswer(for: current.text, line: line, requested: true)
    }

    // Keep the original question available when a local hint is replaced.
    // Personal replies bypass this path and remain entirely transient.
    private func showLocalHint(_ hint: LiveHint, for line: Segment) {
        var card = hint
        // The classifier owns question detection and routing when enabled.
        if !insightsEnabled {
            card.questionID = session.recordQuestion(hint.text, in: line)?.id
            if hint.requested, let id = card.questionID, selectedQuestion != id { openQuestion(id) }
        } else {
            card.questionID = session.questions.last { $0.segmentID == line.id && $0.text == hint.text }?.id
        }
        liveHint = card
    }

    private func showAnswer(for text: String, line: Segment, requested: Bool) {
        defer { if liveHint?.text == text { resumeLocalDraft() } }
        let query: String
        if !requested, SpeakerSide.from(source: line.source) == .other, let pos = session.index(ofSegment: line.id) {
            query = automaticQuery(text, line: line, index: pos, final: true)
        } else {
            query = localQuery(text, line: line)
        }
        if let saved = personalHint(query, prompt: text, requested: requested, line: line) {
            liveHint = saved
            return
        }
        if requested, let question = session.questions.last(where: { $0.segmentID == line.id && $0.text == text }),
           answers[question.id]?.isReady == true {
            let match = localMatch(query, line: line)
            liveHint = LiveHint(text: text, questionID: question.id,
                                match: match?.source.text == answers[question.id]?.answer ? match : nil, requested: true)
            if selectedQuestion != question.id || unreadAnswers.contains(question.id) { openQuestion(question.id) }
            return
        }
        let match = localMatch(query, line: line)
        var hint = LiveHint(localQuery: query, segmentID: line.id, text: text, match: match, requested: requested)
        if let guidance = guidance(query, match: match, line: line) {
            hint.apply(guidance)
            showLocalHint(hint, for: line)
            return
        }
        // Related passages are previews. Let the classifier check the final question
        // before doing more work unless the listener explicitly asked for an answer.
        if match?.kind == .missing || match?.isLibrary == true {
            showLocalHint(hint, for: line)
            return
        }
        if match?.kind != .prepared && !requested {
            if match != nil { showLocalHint(hint, for: line) }
            else {
                if LiveQuestions.quietWithoutEvidence(query) {
                    // No related material at all. Leave the last verified card
                    // in place, but don't attach this aside to the next turn.
                    callerTurn = LiveQuestionTurn()
                    return
                }
                hint.message = "No match in your notes or connected sources."
                showLocalHint(hint, for: line)
            }
            return
        }
        if match?.kind != .prepared && !answersEnabled {
            hint.message = "I couldn’t verify that from your notes or connected sources."
            showLocalHint(hint, for: line)
            return
        }
        guard let question = session.recordQuestion(text, in: line) else { return }
        let id = question.id
        hint.questionID = id
        liveHint = hint
        if answers[id]?.isReady == true {
            if requested { openQuestion(id) }
            return
        }
        if let match, match.kind == .prepared {
            if activeQuestion == id { cancelAnswerWork() }
            let source = match.source
            let title = source.title + (source.line.map { " · line \($0)" } ?? "")
            answers[id] = SuggestedAnswer(answer: source.text,
                sources: [AnswerSource(title: title, url: source.url.absoluteString, kind: "Meeting notes")],
                status: "Answer from this meeting’s notes", category: .meetingNotes, basis: "Meeting notes")
            answerStatus[id] = nil
            session.setCategory(.meetingNotes, for: id)
            if !requested {
                automaticQuestions.insert(id)
                _ = assistantUpdates.receive(itemID: id.uuidString, kind: .answer, at: Date())
            }
            persistAnswers()
            drainAnswers()
        } else if !question.resolved && activeQuestion != id {
            // A click is more urgent than a previous background search.
            if answerWorker != nil { cancelAnswerWork() }
            retryAnswer(question, detail: "")
        }
        if requested { openQuestion(id) }
    }

    func dismissLiveHint() {
        pendingPreview?.cancel()
        callerTurn = LiveQuestionTurn()
        previewSelection = nil
        liveHint = nil
    }

    func append(_ text: String, source: String? = nil) {
        if SpeakerSide.from(source: source) == .other { pendingPreview?.cancel() }
        let segment = Segment(text: text, source: source)
        guard session.append(segment) else { return }
        markDirty()
        if liveHint?.waitingForSpeech == true { liveHint = nil }
        let quoted = automaticAnswers && !isDemo && SpeakerSide.from(source: source) == .other &&
            LiveQuestions.readingMessage(text, before: session.segments.dropLast().suffix(2), at: segment.timestamp)
        let caller = SpeakerSide.from(source: source) == .other
        let eligible = automaticAnswers && !isDemo && !quoted
        let split = caller && eligible && callerTurn.captureOpener(text, at: segment.timestamp)
        let lookupText = caller ? callerTurn.searchText(text, at: segment.timestamp) : text
        let detected = eligible && !split ? detectedQuestion(lookupText, side: SpeakerSide.from(source: source)) : nil
        if SpeakerSide.from(source: source) == .you { callerTurn.microphone(text) }
        else if detected == nil && !split { callerTurn = LiveQuestionTurn() }
        if let question = detected {
            if SpeakerSide.from(source: source) != .you {
                if recording, SpeakerSide.from(source: source) == .other {
                    if let previewReadyAt, let hint = liveHint, hint.interim, let text = hint.readyText {
                        finalizingPreview = (text, hint.unanswered, previewReadyAt)
                    }
                    performance.question()
                    answerClock.begin(segment.id, signal: speech.lastPlaybackSignal, now: ProcessInfo.processInfo.systemUptime)
                }
                showAnswer(for: question, line: segment, requested: false)
                finalizingPreview = nil
            } else if let saved = personalHint(question, prompt: question, requested: false, line: segment) {
                liveHint = saved
            } else {
                let match = localMatch(question, line: segment)
                if let match, match.kind == .prepared || match.kind == .missing {
                    showLocalHint(LiveHint(segmentID: segment.id, text: question, match: match), for: segment)
                }
            }
        }
        guard insightsEnabled else { return }
        // Network trouble queues segments; overflow is counted and shown, never dropped silently.
        backlog.enqueue(segment)
        drain()
        updateAssistantNotice()
    }
    /// Normal speech is checked in order. A backlog after an outage runs a few requests at once.
    private func drain() {
        guard insightsEnabled, !isDemo, analysisResume == nil else { return }
        let generation = revision
        while analysisTasks.count < backlog.parallelism(), let segment = backlog.popFirst() {
            guard let index = session.index(ofSegment: segment.id) else { continue }
            let ticket = AnalysisTicket(sessionID: session.id, revision: generation, current: segment,
                previous: Array(session.segments[max(0, index - 4)..<index]), openQuestions: session.openQuestions.filter { open in
                    session.questions.contains { $0.id == open.id && $0.segmentID != segment.id }
                })
            analyzing = true
            insightStatus = "Finding moments…"
            analysisTasks[segment.id] = Task { [weak self] in
                await self?.analyze(ticket, segment: segment, generation: generation)
            }
        }
    }
    private func analyze(_ ticket: AnalysisTicket, segment: Segment, generation: UUID) async {
        defer {
            if revision == generation {
                analysisTasks[segment.id] = nil
                analyzing = !analysisTasks.isEmpty
                drain()
            }
        }
        do {
            let result = try await JevClient().evaluate(ticket, key: apiKey)
            try Task.checkCancellation()
            guard revision == generation else { return }
            analysisBackoff.succeeded()
            backlog.completed(segment.id)
            let priorQuestions = Set(session.questions.map(\.id))
            if session.apply(result, ticket: ticket, activeRevision: revision, enabled: insightsEnabled) {
                if automaticAnswers {
                    for question in session.questions where !priorQuestions.contains(question.id) && session.speaker(for: question) != .you {
                        guard !LiveQuestions.isChatter(question.text),
                              let line = session.segment(withID: question.segmentID) else { continue }
                        let query = localQuery(question.text, line: line)
                        if let saved = personalHint(query, prompt: question.text, requested: false, line: line) {
                            if liveHint?.interim != true, line.id == session.segments.last?.id { liveHint = saved }
                            continue
                        }
                        let match = localMatch(query, line: line) ?? evidenceIndex?.lookup(query)?.preview
                        if let guidance = guidance(query, match: match, line: line) {
                            if liveHint?.interim != true, segment.id == session.segments.last?.id, liveHint?.text != question.text {
                                var hint = LiveHint(localQuery: query, segmentID: line.id, text: question.text)
                                hint.apply(guidance)
                                liveHint = hint
                            }
                            continue
                        }
                        if match?.kind != .missing && match?.isLibrary != true { automaticQuestions.insert(question.id) }
                        if liveHint?.interim != true, segment.id == session.segments.last?.id {
                            if let hint = liveHint, hint.text.caseInsensitiveCompare(question.text) == .orderedSame {
                                liveHint?.questionID = question.id
                            } else {
                                liveHint = LiveHint(localQuery: query, segmentID: line.id, text: question.text, questionID: question.id, match: match)
                                resumeLocalDraft()
                            }
                        }
                    }
                }
                if let id = liveHint?.questionID, result.resolvedQuestions.contains(id), liveHint?.requested == false {
                    liveHint = nil
                }
                if selectedQuestion == nil { selectedQuestion = session.questions.first?.id }
                if let active = activeQuestion, session.questions.first(where: { $0.id == active })?.resolved != false {
                    cancelAnswerWork()
                }
                insightStatus = "Up to date"; markDirty(); drainAnswers(); suggestFollowUp()
            }
            updateAssistantNotice()
        } catch {
            guard !Task.isCancelled, revision == generation, insightsEnabled else { return }
            // A transient provider failure must not switch off assistance for the rest of a meeting.
            let keyProblem: Bool
            if case AnalysisError.http(let status) = error { keyProblem = status == 401 || status == 403 }
            else if case AnalysisError.emptyKey = error { keyProblem = true }
            else { keyProblem = false }
            guard keyProblem else {
                // Keep the segment, pause the queue and resume on its own.
                let network = error is URLError
                backlog.retryLater(segment, maxAttempts: network ? 8 : 2)
                let delay = analysisBackoff.failed()
                insightStatus = (network ? "Can't reach the service" : "Service returned an error") + " · retrying in \(Int(delay)) s"
                pauseAnalysis(for: delay)
                return
            }
            insightStatus = "Check your API key"
            errorMessage = error.localizedDescription
            // Stop the queue on failure instead of sending every queued segment with a bad key.
            backlog.removeAll()
            insightsEnabled = false
            enableAnswers(false, remember: false)
            apiKey = ""
            updateAssistantNotice()
        }
    }
    private func pauseAnalysis(for delay: TimeInterval) {
        guard analysisResume == nil else { return }
        let generation = revision
        analysisResume = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.revision == generation else { return }
            self.analysisResume = nil
            self.updateAssistantNotice()
            self.drain()
        }
        updateAssistantNotice()
    }
    private func updateAssistantNotice() {
        let notice: String?
        if analysisResume != nil {
            notice = "Can't reach the assistant right now. New speech is queued and will be checked when it reconnects."
        } else if backlog.skipped > 0 {
            notice = "\(backlog.skipped) transcript \(backlog.skipped == 1 ? "segment was" : "segments were") not checked for questions."
        } else { notice = nil }
        if assistantNotice != notice { assistantNotice = notice }
    }
    func enableAnswers(_ enabled: Bool, remember: Bool = true) {
        if remember { UserDefaults.standard.set(enabled, forKey: "assistant.answers") }
        cancelAnswerWork(); cancelSuggestions()
        answerStatus = [:]; answersEnabled = enabled && insightsEnabled && !isDemo
        if answersEnabled {
            if pingsEnabled { requestNotifications() }
            requeueUnansweredNotesQuestions()
            drainAnswers()
        } else { notifications.clear() }
    }
    private func cancelAnswerWork() {
        answerRevision = UUID(); answerWorker?.cancel(); answerWorker = nil
        if let id = activeQuestion { answerStatus[id] = nil }
        activeQuestion = nil
        answerResume?.cancel(); answerResume = nil
        contextRetryWake?.cancel(); contextRetryWake = nil
        notesRecovery?.cancel(); notesRecovery = nil
    }
    func setPings(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: "assistant.notifications")
        pingsEnabled = enabled
        if enabled { requestNotifications() } else { notifications.clear(); notificationStatus = nil }
    }
    private func requestNotifications() {
        Task { notificationStatus = await notifications.requestPermission() }
    }
    func openQuestion(_ id: UUID) {
        guard session.questions.contains(where: { $0.id == id }) else { return }
        selectedQuestion = id; sidebar = "answers"; assistantNavigationID = UUID()
        markAnswerRead(id)
    }
    func markAnswerRead(_ id: UUID) {
        assistantUpdates.markRead(itemID: id.uuidString, kind: .answer)
        notifications.remove(id); persistAnswers()
    }
    func openNextAssistantUpdate() {
        guard let item = assistantUpdates.newest else { return }
        openAssistantUpdate(itemID: item.itemID, kind: item.kind)
    }
    func openAssistantUpdate(itemID: String, kind: AssistantUpdateKind) {
        switch kind {
        case .answer:
            if let id = UUID(uuidString: itemID) { openQuestion(id) }
        case .followUp:
            guard followUps.contains(where: { $0.id == itemID }) else { return }
            selectedQuestion = nil; selectedFollowUpID = itemID; sidebar = "answers"; assistantNavigationID = UUID()
            assistantUpdates.markRead(itemID: itemID, kind: .followUp)
            notifications.remove(itemID: itemID, kind: .followUp); persistAnswers()
        case .lookup:
            return
        }
    }
    private func restoreUpdates(_ saved: SavedAnswers) {
        assistantUpdates = saved.updates ?? AssistantUpdateInbox(items: (saved.unread ?? []).map { id in
            AssistantUpdate(itemID: id.uuidString, kind: .answer,
                createdAt: session.questions.first(where: { $0.id == id })?.timestamp ?? .distantPast)
        })
        assistantUpdates.retain(answerIDs: Set(answers.filter { $0.value.isReady }.keys.map(\.uuidString)),
                                followUpIDs: Set(followUps.map(\.id)),
                                lookupIDs: [])
    }
    func retryAnswer(_ question: MeetingQuestion, detail: String) {
        guard answersEnabled, answerWorker == nil else { return }
        let extra = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty { answerDetails[question.id] = extra }
        requestedAnswers.insert(question.id)
        answerRetries.reset(questionID: question.id)
        answers[question.id] = nil; answerStatus[question.id] = nil
        assistantUpdates.markRead(itemID: question.id.uuidString, kind: .answer); notifications.remove(question.id)
        persistAnswers(); drainAnswers()
    }
    private func requeueUnansweredNotesQuestions() {
        requeueWithNewContext()
    }
    private func notesSignature(for question: MeetingQuestion) -> String {
        guard !manualAnswerSources.contains(question.id) || question.category == .meetingNotes else { return "" }
        return MeetingNoteSource.candidates(prep: notesContext, notes: meetingNotes)
            .map { $0.id + "\u{1f}" + $0.heading + "\u{1f}" + $0.text }.joined(separator: "\u{1e}")
    }
    private func scheduleNotesRecovery() {
        guard initialized, !isDemo else { return }
        notesRecovery?.cancel()
        let generation = answerRevision
        notesRecovery = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self, self.answerRevision == generation else { return }
            self.notesRecovery = nil; self.drainAnswers()
        }
    }
    private func requeueWithNewContext() {
        for question in session.questions where !question.resolved && (automaticQuestions.contains(question.id) || requestedAnswers.contains(question.id)) {
            guard answers[question.id].map({ !$0.isReady }) == true,
                  answerRetries.canRetry(question: question, in: session, notesSignature: notesSignature(for: question),
                                         at: Date(), allowConversation: recording) else { continue }
            answers[question.id] = nil; answerStatus[question.id] = nil
            notesCheckedQuestions.remove(question.id)
        }
    }
    private func scheduleContextRecovery() {
        guard recording, contextRetryWake == nil else { return }
        let generation = answerRevision
        contextRetryWake = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self, self.answerRevision == generation else { return }
            self.contextRetryWake = nil; self.drainAnswers()
        }
    }
    private func drainAnswers() {
        guard answersEnabled, !isDemo, answerWorker == nil else { return }
        requeueWithNewContext()
        let eligible = QuestionQueue.ordered(in: session, excluding: Set(answers.keys).union(answerStatus.keys), requested: requestedAnswers)
            .filter { automaticQuestions.contains($0.id) || requestedAnswers.contains($0.id) }
        let candidates = eligible.filter { answerRetries.attempts(for: $0.id) == 0 } + eligible.filter { answerRetries.attempts(for: $0.id) > 0 }
        let requested = candidates.first { $0.id == liveHint?.questionID && requestedAnswers.contains($0.id) && answerRetries.attempts(for: $0.id) == 0 }
        guard let question = requested ?? candidates.first else { return }
        answerStarts.removeAll { Date().timeIntervalSince($0) >= 600 }
        guard requested != nil || answerStarts.count < 12 else {
            if answerResume == nil {
                let delay = max(1, 600 - Date().timeIntervalSince(answerStarts[0]))
                answerResume = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    self?.answerResume = nil; self?.drainAnswers()
                }
            }
            return
        }
        if requested == nil { answerStarts.append(Date()) }
        answerRequests += 1
        persistAnswers()
        let generation = answerRevision, sessionID = session.id
        let context = AnswerContext.make(for: question, in: session)
        answerRetries.started(questionID: question.id, segmentCount: session.segments.count,
                              notesSignature: notesSignature(for: question), at: Date())
        let checkMeetingNotes = !manualAnswerSources.contains(question.id) || question.category == .meetingNotes
        let noteSnapshot = meetingNotes
        let noteSources = checkMeetingNotes ? MeetingNoteSource.candidates(prep: notesContext, notes: noteSnapshot) : []
        answerStatus[question.id] = noteSources.isEmpty ? question.category.lookupStatus : QuestionCategory.meetingNotes.lookupStatus
        activeQuestion = question.id
        answerWorker = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.answerRevision == generation {
                    self.answerWorker = nil
                    self.activeQuestion = nil
                    self.drainAnswers()
                }
            }
            do {
                let detail = self.answerDetails[question.id] ?? ""
                let questionText = detail.isEmpty ? question.text : question.text + "\nAdditional detail: " + detail
                var noteAnswer: SuggestedAnswer?
                // Explicit requests already checked the local index. Skip the additional two network
                // round trips and let the existing routed helper check notes and cite its sources.
                if !noteSources.isEmpty && requested == nil {
                    let ticket = MeetingNotesTicket(question: questionText, context: context, sources: noteSources)
                    let source = try await JevClient().evaluate(ticket, key: self.apiKey)
                    try Task.checkCancellation()
                    guard self.answerRevision == generation, self.session.id == sessionID else { return }
                    guard self.meetingNotes == noteSnapshot else {
                        self.answerStatus[question.id] = nil
                        return
                    }
                    self.notesCheckedQuestions.insert(question.id)
                    if let source {
                        let citation = source.title + (source.line.map { " · line \($0)" } ?? "")
                        noteAnswer = SuggestedAnswer(answer: source.text,
                            sources: [AnswerSource(title: citation, url: source.url.absoluteString, kind: "Meeting notes")],
                            status: "Relevant excerpt from your meeting notes", category: .meetingNotes, basis: "Meeting notes")
                    }
                }
                let answer: SuggestedAnswer
                if let noteAnswer { answer = noteAnswer }
                else {
                    let notesOnly = question.category == .meetingNotes && self.manualAnswerSources.contains(question.id)
                    let category: QuestionCategory = question.category == .meetingNotes && !notesOnly ? .uncertain : question.category
                    self.answerStatus[question.id] = noteSources.isEmpty ? category.lookupStatus : "Preparing an answer from meeting notes…"
                    answer = try await QuestionAnswerService.answer(question: questionText, context: context, category: category,
                        notes: noteSources, allowContextRecovery: !self.manualAnswerSources.contains(question.id))
                }
                try Task.checkCancellation()
                guard self.answersEnabled, self.answerRevision == generation, self.session.id == sessionID,
                      self.session.openQuestions.contains(where: { $0.id == question.id }) else { return }
                guard !checkMeetingNotes || self.meetingNotes == noteSnapshot else {
                    self.notesCheckedQuestions.remove(question.id)
                    self.answerStatus[question.id] = nil
                    return
                }
                self.answers[question.id] = answer; self.answerStatus[question.id] = nil
                if let category = answer.category { self.session.setCategory(category, for: question.id); self.markDirty() }
                if answer.isReady {
                    if !self.requestedAnswers.contains(question.id), answer.status != "Relevant excerpt from your meeting notes" {
                        self.finishTiming(question.segmentID, at: ProcessInfo.processInfo.systemUptime, partial: false)
                    }
                    let isNew = self.assistantUpdates.receive(itemID: question.id.uuidString, kind: .answer, at: Date())
                    if isNew && self.pingsEnabled && !self.quietMode { self.notifications.ready(itemID: question.id.uuidString, kind: .answer, sessionID: sessionID) }
                } else { self.scheduleContextRecovery() }
                self.persistAnswers()
            } catch {
                guard !Task.isCancelled, self.answerRevision == generation else { return }
                self.answerStatus[question.id] = error.localizedDescription
            }
        }
    }
    private func cancelSuggestions() {
        suggestionRevision = UUID(); suggestionWorker?.cancel(); suggestionWorker = nil; suggesting = false
    }
    func suggestFollowUp(force: Bool = false) {
        guard answersEnabled, insightsEnabled, !isDemo, suggestionWorker == nil,
              let segment = session.segments.last else { return }
        guard force || (recording && session.segments.count - suggestionSegmentCount >= 3 && Date().timeIntervalSince(lastSuggestionAt) >= 60) else { return }
        let recent = session.segments.suffix(16)
        let context = recent.map { "\($0.source ?? "Unknown speaker"): \($0.text)" }.joined(separator: "\n")
        guard context.count >= 180 else { return }
        lastSuggestionAt = Date(); suggestionSegmentCount = session.segments.count
        let generation = suggestionRevision, sessionID = session.id, noteSnapshot = meetingNotes
        let notes = MeetingNoteSource.candidates(prep: notesContext, notes: meetingNotes)
        suggesting = true; suggestionStatus = "Finding a useful follow-up…"
        suggestionWorker = Task { [weak self] in
            guard let self else { return }
            defer { if self.suggestionRevision == generation { self.suggestionWorker = nil; self.suggesting = false } }
            do {
                var result = try await QuestionAnswerService.followUp(context: context, notes: notes, previous: self.followUps.map(\.text))
                try Task.checkCancellation()
                guard self.suggestionRevision == generation, self.session.id == sessionID else { return }
                guard self.meetingNotes == noteSnapshot, self.session.segments.suffix(20).contains(where: { $0.id == segment.id }) else {
                    self.suggestionStatus = "Listening for the next useful follow-up"
                    return
                }
                result.segmentID = segment.id; result.createdAt = Date()
                if !result.text.isEmpty {
                    guard !self.followUps.contains(where: { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == result.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }) else { return }
                    self.followUps.append(result); self.followUps = Array(self.followUps.suffix(5))
                    self.assistantUpdates.retain(answerIDs: Set(self.answers.filter { $0.value.isReady }.keys.map(\.uuidString)),
                                                followUpIDs: Set(self.followUps.map(\.id)))
                    let isNew = self.assistantUpdates.receive(itemID: result.id, kind: .followUp, at: result.createdAt ?? Date())
                    if isNew && self.pingsEnabled && !self.quietMode { self.notifications.ready(itemID: result.id, kind: .followUp, sessionID: sessionID) }
                    self.suggestionStatus = "Follow-up ready"
                    self.persistAnswers()
                } else { self.suggestionStatus = "No new follow-up suggested" }
            } catch {
                guard !Task.isCancelled, self.suggestionRevision == generation else { return }
                self.suggestionStatus = "Follow-up unavailable. \(error.localizedDescription)"
            }
        }
    }
    private struct SavedAnswers: Codable, Sendable {
        var sessionID: UUID
        var answers: [UUID: SuggestedAnswer]
        var unread: Set<UUID>?
        var requests: Int?
        var details: [UUID: String]?
        var notesChecked: Set<UUID>?
        var manualSources: Set<UUID>?
        var followUps: [SuggestedFollowUp]?
        var updates: AssistantUpdateInbox?
        var performance: MeetingPerformance?
    }
    private func persistAnswers() {
        markDirty()
    }
    var quietMode: Bool { UserDefaults.standard.bool(forKey: PreferenceKey.quietMode) }
    /// Quiet mode hides badges and follow-ups in the views; here it also withdraws pending banners.
    func quietModeChanged(_ enabled: Bool) {
        if enabled { notifications.clear() }
    }
    private func cancelAnalysis() {
        revision = UUID()
        analysisTasks.values.forEach { $0.cancel() }
        analysisTasks = [:]
        analysisResume?.cancel(); analysisResume = nil
        backlog = AnalysisBacklog(); analysisBackoff.succeeded(); analyzing = false
        updateAssistantNotice()
    }
    /// Stops capture and writes the meeting. Returns false if the final save failed.
    @discardableResult func shutdown() -> Bool {
        cancelSourceRefresh(); cancelGitHubCheck(); indexWorker?.cancel()
        captureGeneration = UUID(); startupTimeout?.cancel()
        speech.stop(); recording = false; starting = false; recordingStartedAt = nil; endKeepAwake()
        let saved = flushSave()
        cancelAnalysis(); cancelAnswerWork(); cancelSuggestions(); cancelExtras(); notifications.clear()
        return saved
    }
    func reset() {
        guard isLoaded, !recording, !starting, flushSave() else { return }
        manualMeetingSelection = true
        restore(MeetingRecord())
        if automaticallyAssist { applyCalendar(scheduledMeetings, now: Date()) }
        flushSave()
    }
    func copyTranscript() {
        NSPasteboard.general.clearContents()
        let interim = live.interim
        NSPasteboard.general.setString(session.plainText + (interim.isEmpty ? "" : "\n\n" + interim), forType: .string)
    }
    // Only completed, meeting-scoped answers can enter an export. Live cards stay transient.
    func makeExport(includeNotesAndAnswers: Bool) -> TranscriptExport {
        let ready = answers.filter { $0.value.isReady }.mapValues {
            ExportAnswer(text: $0.answer, sources: $0.sources.map { ExportSource(title: $0.title, url: $0.url) })
        }
        return TranscriptExport(title: displayTitle, meetingStart: meetingEvent?.start, session: session, notes: meetingNotes,
            answers: ready, includeNotesAndAnswers: includeNotesAndAnswers,
            writeUp: writeUps.writeUp, actionItems: actionItems)
    }

    /// Exports in `format`, or the default format chosen in Settings.
    func exportTranscript(format: TranscriptExportFormat? = nil) {
        let format = format ?? UserDefaults.standard.string(forKey: PreferenceKey.exportFormat)
            .flatMap(TranscriptExportFormat.init(rawValue:)) ?? .plainText
        let export = makeExport(includeNotesAndAnswers: UserDefaults.standard.bool(forKey: PreferenceKey.exportIncludesAssistant))
        let panel = NSSavePanel()
        let name = displayTitle.components(separatedBy: CharacterSet(charactersIn: "/:")).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        panel.nameFieldStringValue = (name.isEmpty ? "Transcript" : name) + "." + format.fileExtension
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try export.render(format).write(to: url, atomically: true, encoding: .utf8) }
        catch { errorMessage = error.localizedDescription }
    }
    func showDemo() {
        guard isLoaded, !recording, !starting, session.segments.isEmpty, flushSave() else { return }
        cancelAnalysis(); cancelAnswerWork(); cancelSuggestions()
        keyLoad?.cancel(); keyLoad = nil
        insightsEnabled = false; answersEnabled = false; apiKey = ""
        answerIndex = nil; liveHint = nil
        clearNoteEvidence()
        clearVocabularyReview()
        isDemo = true
        reloadPersonalAnswers()
        let samples: [(String, MomentKind?)] = [
            ("Let's go through the desktop release before we finish.", nil),
            ("We've agreed to ship the Mac version first, with on-device transcription as the default.", .decision),
            ("I'll test the microphone flow and send the results tomorrow morning.", .commitment),
            ("Which microphone should we recommend for a room with six people?", .question),
            ("Moving on to onboarding: we will keep the transcript and notes together for each meeting.", .topicChange),
            ("Exports should include WebVTT so captions work in the browser.", nil)
        ]
        for (index, sample) in samples.enumerated() {
            let segment = Segment(text: sample.0, timestamp: Date().addingTimeInterval(Double(index - samples.count) * 25))
            let previous = session.segments
            session.append(segment)
            if let kind = sample.1 {
                let ticket = AnalysisTicket(sessionID: session.id, revision: revision, current: segment, previous: previous)
                _ = session.apply(Judgment(probabilities: [kind: 0.98]), ticket: ticket, activeRevision: revision, enabled: true)
            }
        }
        insightStatus = "Example markers · no API calls"
        if let question = session.questions.last {
            answers[question.id] = SuggestedAnswer(answer: "For six people, one boundary microphone in the middle of the table is a good place to start. Test it with the quietest speaker.",
                sources: [], status: "Example answer", category: .general, basis: "General explanation")
        }
        showDemoExtras()
    }
    func exitDemo() {
        guard isDemo, let saved = records[session.id] else { return }
        restore(saved)
    }
    // MARK: Saving

    private struct SaveSnapshot: Sendable {
        var record: MeetingRecord
        var answers: SavedAnswers
        func makeRecord() throws -> MeetingRecord {
            var record = record
            record.answersData = try JSONEncoder().encode(answers)
            return record
        }
    }
    private func makeSnapshot() -> SaveSnapshot {
        SaveSnapshot(record: MeetingRecord(title: meetingTitle, event: meetingEvent, session: session, prep: archivedPrep,
                                           notes: meetingNotes, updatedAt: Date(), customTitle: customTitle,
                                           writeUp: writeUps.writeUp, lookups: archivedLookups,
                                           askHistory: ask.history.isEmpty ? nil : ask.history,
                                           doneCommitments: writeUps.doneCommitments.isEmpty ? nil : writeUps.doneCommitments.sorted { $0.uuidString < $1.uuidString }),
                     answers: SavedAnswers(sessionID: session.id, answers: answers, unread: unreadAnswers, requests: answerRequests,
                                           details: answerDetails, notesChecked: notesCheckedQuestions, manualSources: manualAnswerSources,
                                           followUps: followUps, updates: assistantUpdates, performance: performance))
    }
    private var canSave: Bool { isLoaded && !restoringMeeting && !isDemo }

    /// Schedules a coalesced save: at most one per auto-save interval, encoded and written off the main thread.
    func markDirty() {
        guard canSave else { return }
        let interval = (UserDefaults.standard.object(forKey: PreferenceKey.autosaveInterval) as? Double) ?? Preferences.defaultAutosaveInterval
        savePolicy.interval = Preferences.clamped(interval, to: 0.5...30, fallback: Preferences.defaultAutosaveInterval)
        guard let delay = savePolicy.changeRequested(at: Date()) else { return }
        saveTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0.05, delay))) } catch { return }
            self?.saveInBackground()
        }
    }

    private func saveInBackground() {
        saveTimer = nil
        savePolicy.saved(at: Date())
        guard canSave else { return }
        let snapshot = makeSnapshot(), library = self.library
        saveQueue.async { [weak self] in
            let result = Result { () throws -> MeetingRecord in
                let record = try snapshot.makeRecord()
                try library.save(record)
                return record
            }
            Task { @MainActor [weak self] in
                switch result {
                case .success(let record): self?.finishSave(record, error: nil)
                case .failure(let error): self?.finishSave(snapshot.record, error: error)
                }
            }
        }
    }

    /// Writes now, after any queued background write. Used on stop, meeting switch and quit.
    @discardableResult func flushSave() -> Bool {
        saveTimer?.cancel(); saveTimer = nil
        savePolicy.saved(at: Date())
        guard canSave else { return true }
        let snapshot = makeSnapshot(), library = self.library
        do {
            let record = try saveQueue.sync { () throws -> MeetingRecord in
                let record = try snapshot.makeRecord()
                try library.save(record)
                return record
            }
            return finishSave(record, error: nil)
        } catch { return finishSave(snapshot.record, error: error) }
    }

    @discardableResult private func finishSave(_ record: MeetingRecord, error: Error?) -> Bool {
        if let error {
            saveStatus.failed("Not saved: \(error.localizedDescription)")
            scheduleSaveRetry()
            return false
        }
        saveRetry?.cancel(); saveRetry = nil; saveBackoff.succeeded()
        saveStatus.succeeded(at: record.updatedAt)
        guard !trashedMeetings.contains(record.id) else { return true }
        records[record.id] = record
        search.stale.insert(record.id)
        updateSummary(record.summary)
        if record.id == session.id { UserDefaults.standard.set(record.id.uuidString, forKey: "activeMeetingID") }
        return true
    }

    private func scheduleSaveRetry() {
        guard saveRetry == nil else { return }
        let delay = saveBackoff.failed()
        saveRetry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.saveRetry = nil
            self?.saveInBackground()
        }
    }
    func retrySave() { flushSave() }

    private func updateSummary(_ summary: MeetingSummary) {
        if let index = meetings.firstIndex(where: { $0.id == summary.id }) {
            guard !meetings[index].looksSame(as: summary) else { return }
            meetings[index] = summary
        } else { meetings.insert(summary, at: 0) }
    }

    var meetingsFolder: URL { library.directory }
    var trashFolder: URL { library.trashDirectory }

    /// An empty name returns to the calendar or default title.
    func renameMeeting(_ id: UUID, to title: String) {
        guard isLoaded, !isDemo else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let custom = trimmed.isEmpty ? nil : trimmed
        if id == session.id { customTitle = custom; reloadPersonalAnswers(); flushSave(); return }
        guard var record = records[id] else { return }
        record.customTitle = custom
        do {
            let library = self.library
            try saveQueue.sync { try library.save(record) }
            records[id] = record
            search.stale.insert(id)
            updateSummary(record.summary)
        } catch { errorMessage = "Couldn't rename this meeting: \(error.localizedDescription)" }
    }

    /// Moves the meeting file to meetings/Trash. Nothing is erased.
    func moveMeetingToTrash(_ id: UUID) {
        guard isLoaded, !isDemo else { return }
        let current = id == session.id
        if current {
            guard !recording, !starting else { return }
            saveTimer?.cancel(); saveTimer = nil; saveRetry?.cancel(); saveRetry = nil
            savePolicy.saved(at: Date())
            manualMeetingSelection = true
            restore(MeetingRecord())
        }
        trashedMeetings.insert(id)
        do {
            let library = self.library
            try saveQueue.sync {
                guard FileManager.default.fileExists(atPath: library.fileURL(for: id).path) else { return }
                try library.moveToTrash(id)
            }
            records[id] = nil
            if connected.settings.history {
                cancelSourceRefresh()
                connected.documents.removeAll { $0.origin == id }
                do { try connected.save(connectedFile) }
                catch { syncStatus = "Couldn’t remove the old index on disk." }
            }
            do { try changePersonalAnswers { try $0.deleteMeeting(id) } }
            catch { errorMessage = "Meeting moved to Trash. Its private answers could not be removed." }
            do { try noteLinks.remove(for: id) }
            catch { errorMessage = "Meeting moved to Trash, but the link to local notes could not be removed." }
            search.stale.insert(id)
            meetings.removeAll { $0.id == id }
        } catch {
            trashedMeetings.remove(id)
            errorMessage = "Couldn't move this meeting to the Trash folder: \(error.localizedDescription)"
        }
        if current { flushSave() }
    }

    private func restore(_ record: MeetingRecord) {
        clearVocabularyReview()
        restoringMeeting = true
        defer { restoringMeeting = false }
        cancelAnalysis(); cancelAnswerWork(); cancelSuggestions(); cancelExtras(); notifications.clear()
        answerIndex = nil; liveHint = nil
        answerClock = AnswerClock(); previewReadyAt = nil; performance = MeetingPerformance()
        isDemo = false; session = record.session; customTitle = record.customTitle
        dailyTask?.cancel()
        dailyAnswers = nil
        dailyEvent = nil
        archivedPrep = record.prep; archivedLookups = record.lookups
        restoreExtras(from: record)
        meetingTitle = record.title; meetingEvent = record.event; meetingNotes = record.notes
        clearNoteEvidence()
        refreshTypedEvidence()
        reloadPersonalAnswers()
        answers = [:]; assistantUpdates = AssistantUpdateInbox(); answerDetails = [:]; answerRequests = 0; answerStatus = [:]
        notesCheckedQuestions = []; manualAnswerSources = []; requestedAnswers = []; automaticQuestions = []
        answerRetries = AnswerRetryTracker()
        followUps = []; selectedFollowUpID = nil; suggestionStatus = ""; suggestionSegmentCount = session.segments.count; lastSuggestionAt = .distantPast
        answerStarts = []; sidebar = "answers"; assistantNavigationID = UUID()
        if let data = record.answersData, let saved = try? JSONDecoder().decode(SavedAnswers.self, from: data), saved.sessionID == session.id {
            performance = saved.performance ?? MeetingPerformance()
            answers = saved.answers; answerDetails = saved.details ?? [:]
            answerRequests = saved.requests ?? answers.count
            notesCheckedQuestions = saved.notesChecked ?? []; manualAnswerSources = saved.manualSources ?? []
            followUps = saved.followUps ?? []
            selectedFollowUpID = currentFollowUp?.id
            restoreUpdates(saved)
        }
        live.interim = ""; find.hide(); selectedSegment = nil; selectedQuestion = session.questions.last?.id
        insightStatus = insightsEnabled ? "Ready for new speech" : "Cloud insights are off"
        UserDefaults.standard.set(record.id.uuidString, forKey: "activeMeetingID")
        refreshDailyAnswers()
        if initialized && automaticallyAssist { restoreAssistantPreferences() }
    }
    func selectMeeting(_ event: ScheduledMeeting, automatic: Bool = false) {
        guard isLoaded, !recording, !starting else { return }
        if isDemo { exitDemo() }
        if !automatic { manualMeetingSelection = true }
        if meetingEvent?.id != event.id {
            // Do not rewrite an untouched saved meeting when the daily schedule selects a new one.
            if !automatic || saveTimer != nil || records[session.id] == nil {
                guard flushSave() else { return }
            }
            let saved = meetings.first { summary in
                guard let old = summary.event else { return false }
                return old.id == event.id || (old.start == event.start && old.id == event.id + "|\(Int(event.start.timeIntervalSince1970))")
            }.flatMap { records[$0.id] }
            restore(saved ?? MeetingRecord(title: event.title, event: event))
        }
        if meetingEvent != event || meetingTitle != event.title {
            meetingEvent = event; meetingTitle = event.title
            reloadPersonalAnswers()
            refreshDailyAnswers()
        }
        markDirty()
    }
    func selectSavedMeeting(_ id: UUID) {
        guard isLoaded, !recording, !starting, flushSave(), let record = records[id] else { return }
        manualMeetingSelection = true
        restore(record)
    }
    private func refreshDailyAnswers() {
        dailyTask?.cancel()
        if dailyEvent != meetingEvent || dailyRoot == nil { dailyCount = 0 }
        if dailyEvent != meetingEvent {
            dailyAnswers = nil
            if liveHint?.personal != nil { liveHint = nil }
        }
        dailyEvent = meetingEvent
        guard !isDemo, archivedPrep.declinedAutomaticPrep != true,
              let event = meetingEvent, let root = dailyRoot else {
            dailyAnswers = nil
            return
        }
        let id = session.id
        dailyTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let answers = await Task.detached(priority: .utility) {
                DailyBriefAnswers(root: root, event: event, sessionID: id)
            }.value
            guard !Task.isCancelled, let self, self.session.id == id, self.meetingEvent == event,
                  self.dailyRoot == root, !self.isDemo else { return }
            if self.dailyAnswers?.digest != answers?.digest, self.liveHint?.personal?.current.isEmpty == false {
                self.liveHint = nil
            }
            self.dailyAnswers = answers
            let count = answers?.count ?? 0
            if self.dailyCount != count { self.dailyCount = count }
        }
    }
    private func refreshAutomaticNotes(force: Bool = false) {
        let now = Date()
        let active = connected.settings.automaticDaily == true && calendar.connected && !isDemo && !cacheUnreadable
        let schedule = active ? DailyAutomation.Schedule(events: calendar.dailyEvents,
                                    questions: calendar.dailyQuestions, now: now) : nil
        prepareDailyNotes(schedule, at: now, force: force || dailySourcesChanged)
        dailySourcesChanged = false
    }

    func prepareDailyNotes(_ schedule: DailyAutomation.Schedule?, at now: Date, force: Bool = false) {
        guard force || schedule != dailyInput else { return }
        dailyWorker?.cancel()
        dailyWorker = nil
        dailyInput = nil
        if automaticNotes != nil { automaticNotes = nil }
        guard let schedule, connected.settings.automaticDaily == true, isLoaded, !isDemo,
              !starting, !recording else { return }
        dailyInput = schedule
        let sources = connected
        let local = sources.settings.history ? Array(records.values) : []
        dailyWorker = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .utility) {
                DailyAutomation.prepare(schedule, sources: sources, records: local, now: now)
            }
            let result = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
            guard let self, !Task.isCancelled, self.dailyInput == schedule, !self.isDemo,
                  self.connected.settings.automaticDaily == true else { return }
            self.automaticNotes = result
        }
    }
    func calendarChanged() {
        refreshAutomaticNotes()
        let events = calendar.meetings
        dailyScheduleTask?.cancel()
        dailyScheduleTask = nil
        if let root = dailyRoot, !isDemo {
            let now = Date()
            nextDailyCheck = now.addingTimeInterval(55)
            let useCalendar = calendar.connected
            dailyScheduleTask = Task { [weak self] in
                guard !Task.isCancelled else { return }
                let schedule = await Task.detached(priority: .utility) {
                    // A connected calendar owns cancellations and calendar selection.
                    return useCalendar ? events : DailyMeetingNotes.schedule(root: root, now: now)
                }.value
                guard !Task.isCancelled, let self, self.dailyRoot == root, !self.isDemo else { return }
                if self.scheduledMeetings != schedule { self.scheduledMeetings = schedule }
                self.applyCalendar(schedule, now: now)
                self.refreshDailyAnswers()
            }
            return
        }
        refreshDailyAnswers()
        if scheduledMeetings != events { scheduledMeetings = events }
        applyCalendar(events, now: Date())
    }

    private func applyCalendar(_ events: [ScheduledMeeting], now: Date) {
        checkMeetingStartOffer()
        guard isLoaded, !isDemo else { return }
        if let event = events.first(where: { $0.id == meetingEvent?.id }) {
            if meetingEvent != event { meetingEvent = event }
            if meetingTitle != event.title { meetingTitle = event.title }
        }
        let suggested = ScheduledMeeting.suggested(in: events, now: now)
        guard !recording, !starting else { return }
        if !manualMeetingSelection, let suggested, meetingEvent?.id != suggested.id,
           !didAutoSelect || (meetingEvent.map { $0.end <= now } == true && suggested.start <= now.addingTimeInterval(15 * 60)) ||
               (session.segments.isEmpty && meetingNotes.isEmpty) {
            // A scheduled update can temporarily withdraw the current entry while reviewing it.
            if let active = meetingEvent, active.end > now, active.start < suggested.start,
               !events.contains(where: { $0.id == active.id }) { return }
            didAutoSelect = true
            selectMeeting(suggested, automatic: true)
        }
    }

    // MARK: Recording extras

    /// Offers once per calendar meeting, within five minutes of its start. Off by default.
    func checkMeetingStartOffer() {
        guard UserDefaults.standard.bool(forKey: PreferenceKey.offerAtMeetingStart), isLoaded, !recording, !starting, !isDemo else {
            if meetingStartOffer != nil { meetingStartOffer = nil }
            return
        }
        guard meetingStartOffer == nil,
              let event = MeetingStartOffer.event(in: scheduledMeetings, now: Date(), alreadyOffered: offeredMeetings) else { return }
        offeredMeetings.insert(event.id)
        meetingStartOffer = event
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }
    func acceptMeetingStartOffer() async {
        guard let event = meetingStartOffer else { return }
        meetingStartOffer = nil
        if meetingEvent?.id != event.id { selectMeeting(event) }
        guard !recording, !starting else { return }
        await toggleRecording()
    }
    func dismissMeetingStartOffer() { meetingStartOffer = nil }

    /// Names from this meeting's title, notes and attendees, so speech recognition spells them right.
    func speechVocabulary() -> [String] {
        let texts = [displayTitle, meetingEvent?.title ?? "", meetingNotes]
        return SpeechVocabulary.phrases(texts: texts, attendeeEmails: meetingEvent?.attendeeEmails ?? [],
                                        reviewedTerms: evidenceIndex?.speechHints ?? [])
    }

    /// Recording always keeps the Mac awake and out of App Nap; the screen stays on only when chosen in Settings.
    func refreshKeepAwake() {
        if recording { beginKeepAwake() }
    }
    private func beginKeepAwake() {
        endKeepAwake()
        // Latency-critical keeps the 20 ms audio mixing timer on time while another app is in front.
        var options: ProcessInfo.ActivityOptions = [.userInitiated, .latencyCritical]
        if UserDefaults.standard.bool(forKey: PreferenceKey.keepScreenAwake) { options.insert(.idleDisplaySleepDisabled) }
        awakeActivity = ProcessInfo.processInfo.beginActivity(options: options, reason: "Recording a meeting transcript")
    }
    private func endKeepAwake() {
        if let awakeActivity { ProcessInfo.processInfo.endActivity(awakeActivity) }
        awakeActivity = nil
    }

    func showFind() {
        documentTab = "transcript"
        find.show()
        find.refresh(in: session.segments)
    }
    func findStep(forward: Bool) {
        if !find.isVisible { showFind() }
        find.refresh(in: session.segments)
        find.step(forward: forward)
    }

    var bookmarksEnabled: Bool { UserDefaults.standard.bool(forKey: PreferenceKey.bookmarks) }
    var canBookmark: Bool { isLoaded && !isDemo && (recording || !session.segments.isEmpty) }
    /// While recording, marks what is being said now: the speech in progress, or the latest segment
    /// during a pause. When reviewing, marks the line you found or selected, else the last line.
    func toggleBookmark() {
        guard bookmarksEnabled, canBookmark else { return }
        let reviewed = recording ? nil : (find.currentID ?? selectedSegment)
        let anchor = reviewed ?? (live.interim.isEmpty ? session.segments.last?.id : nil)
        session.toggleBookmark(at: Date(), anchoredTo: anchor)
        markDirty()
    }
    func removeBookmark(_ id: UUID) {
        guard !isDemo else { return }
        session.removeBookmark(id); markDirty()
    }
}

extension TranscriptModel {
    var personalDirectory: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("PrivateAnswers", isDirectory: true)
    }

    private var answerStoreURL: URL { personalDirectory.appendingPathComponent("library.json") }

    private func reloadPersonalAnswers(recheck: Bool = false) {
        let review = vocabularyReviewID == session.id
        clearVocabularyReview()
        defer { if review { refreshVocabularySuggestions() } }
        refreshAutomaticNotes(force: recheck)
        let previous = recheck && liveHint?.personal != nil ? liveHint : nil
        if liveHint?.personal != nil { liveHint = nil }
        personalIssue = nil
        do {
            let store = isDemo ? nil : try PersonalAnswerLibrary(url: answerStoreURL)
            personalProject = store?.project(for: session.id)
            personalProjects = store?.projects ?? []
            personalAnswers = store?.answers(for: session.id) ?? []
        } catch {
            personalAnswers = []; personalProject = nil; personalProjects = []
            personalIssue = "Couldn’t open the private library. Its contents have been left untouched."
        }
        indexWorker?.cancel()
        let token = UUID()
        indexGeneration = token
        availableSources = 0
        personalIndex = PersonalAnswerIndex(personalAnswers, monitoringCode: connected.settings.repository != nil)
        guard !isDemo, connected.count > 0 else { return }
        let snapshot = connected, title = displayTitle, event = meetingEvent, id = session.id
        let project = personalProject, reviewed = personalAnswers
        indexWorker = Task { [weak self] in
            let built = await Task.detached(priority: .userInitiated) {
                let auto = snapshot.rows(for: id, title: title, event: event, project: project)
                return (PersonalAnswerIndex(reviewed + auto, monitoringCode: snapshot.settings.repository != nil), auto.count)
            }.value
            guard let self, !Task.isCancelled, self.indexGeneration == token, self.session.id == id, !self.isDemo else { return }
            self.personalIndex = built.0
            self.availableSources = built.1
            if let last = previous, self.liveHint == nil {
                let line = self.session.segments.last { $0.id == last.segmentID }
                self.liveHint = self.personalHint(last.localQuery ?? last.text, prompt: last.text,
                                                  requested: last.requested, line: line)
            }
        }
    }

    func changePersonalAnswers(_ action: (inout PersonalAnswerLibrary) throws -> Void) throws {
        guard !isDemo else { throw PersonalAnswerLibrary.Failure.invalidStore }
        defer { reloadPersonalAnswers() }
        var store = try PersonalAnswerLibrary(url: answerStoreURL)
        try action(&store)
    }

    /// Typed requests use the same private card as the microphone. Never append
    /// source text to Ask history or send the notes through the meeting chat service.
    func showPrivateAnswer(_ text: String) -> Bool {
        guard let hint = personalHint(text, prompt: text, requested: true) else { return false }
        liveHint = hint
        selectedQuestion = nil
        sidebar = "answers"; assistantNavigationID = UUID()
        return true
    }

    // Keep saved replies separate from AnswerEvidence, remote work, and session state.
    private func personalHint(_ query: String, prompt: String, requested: Bool, line: Segment? = nil) -> LiveHint? {
        guard !isDemo else { return nil }
        let personalIndex = PrivateMeetingAnswers(saved: self.personalIndex, daily: dailyAnswers)
        let started = ProcessInfo.processInfo.systemUptime
        func current(_ part: String) -> (source: MeetingNoteSource, date: Date?, blocked: Bool)? {
            let match = self.localMatch(part)
            if let match, match.kind == .missing { return (match.source, nil, true) }
            let evidence = self.guidance(part, match: match, line: line)
            if let evidence, evidence.check != nil, let source = evidence.sources.first { return (source, nil, true) }
            let passage = match?.kind == .prepared ? match?.source :
                (evidence?.reply != nil && evidence?.unanswered.isEmpty == true ? evidence?.sources.first : nil)
            guard let source = passage, !source.id.hasPrefix("history-") else { return nil }
            return (source, nil, false)
        }
        // Keep the normal evidence checks for corrections, compound questions and scoped edits.
        var prepared: PersonalReply?
        if !dailySourcesChanged, meetingNotes.isEmpty, personalAnswers.isEmpty, personalProject == nil,
           let cached = automaticNotes?.answer(query, event: meetingEvent),
           AnswerEvidence.parts(query) == nil, current(query) == nil {
            prepared = cached
        }
        guard prepared != nil || !personalIndex.isEmpty || PersonalAnswerIndex.requiresDeploymentEvidence(query),
              let result = prepared ?? personalIndex.reply(query, current: current) else { return nil }
        var hint = LiveHint(localQuery: query, segmentID: line?.id, text: prompt, requested: requested, interim: line == nil)
        hint.personal = result
        hint.draft = result.text
        if line != nil, recording, !result.saved.isEmpty {
            PersonalMetrics.count("matches")
            PersonalMetrics.count("lookupMilliseconds", by: Int((ProcessInfo.processInfo.systemUptime - started) * 1000))
        }
        return hint
    }
}

extension TranscriptModel {
    private var connectedFile: URL { personalDirectory.appendingPathComponent("sources.json") }

    private func cancelSourceRefresh() {
        sourceGeneration = UUID()
        sourceWorker?.cancel(); sourceWorker = nil
        if syncing { nextRefresh = .distantPast; syncing = false }
    }

    func configureSources(_ settings: ConnectedAnswers.Settings, verifiedGranola: Data? = nil) throws {
        guard !cacheUnreadable, !isDemo, !starting, !recording else { throw CocoaError(.fileWriteNoPermission) }
        cancelSourceRefresh()
        let old = connected.settings
        guard settings.separateDailyFolder else { throw CocoaError(.fileReadNoPermission) }
        var next = connected
        next.configure(settings)
        if settings.usesConnector && !next.hasGranolaBinding {
            guard let verifiedGranola else { throw GranolaConnector.Failure.access }
            next.granolaProgress = .init(account: verifiedGranola)
            guard next.hasGranolaBinding else { throw GranolaConnector.Failure.access }
        }
        try next.save(connectedFile)
        if old.repository != settings.repository { cancelGitHubCheck() }
        connected = next
        if calendar.collectDaily != (settings.automaticDaily == true) || calendar.matchGranolaInvites != settings.usesConnector {
            calendar.matchGranolaInvites = settings.usesConnector
            calendar.collectDaily = settings.automaticDaily == true
            calendar.refresh()
        }
        if old.dailyNotes != settings.dailyNotes {
            dailyTask?.cancel()
            dailyAnswers = nil
            dailyCount = 0
            if liveHint?.personal != nil { liveHint = nil }
            if settings.dailyNotes == nil { calendarChanged() }
        }
        reloadPersonalAnswers()
        syncStatus = nil
        if (old.granola != nil && old.granola != settings.granola) || (old.usesConnector && !settings.usesConnector) {
            var cleanupFailed = false
            if let id = old.granola {
                do { try GranolaSync.disconnect(connection: id) } catch { cleanupFailed = true }
            }
            do { try changePersonalAnswers { try $0.disconnectGranola() } } catch { cleanupFailed = true }
            if cleanupFailed {
                personalIssue = "Sync stopped. Check any saved key and manually imported Granola answers on this Mac."
            }
        }
        refreshSources()
    }

    func excludeSourceAnswer(_ draft: PersonalAnswerDraft) {
        var next = connected
        next.exclude(draft)
        do {
            try next.save(connectedFile)
            cancelSourceRefresh(); connected = next; reloadPersonalAnswers()
        } catch { personalIssue = "Couldn’t save this exclusion. Try again." }
    }

    private func cancelGitHubCheck() {
        gitHubGeneration = UUID()
        gitHubWorker?.cancel()
        gitHubWorker = nil
        nextGitHubCheck = .distantPast
    }

    /// Checking a branch must never fetch transcripts or run work on the speech callback.
    /// The timer also fires during calls. A changed revision retires the old answer before
    /// the new checkout arrives. An unchanged revision leaves the displayed answer alone.
    func checkGitHubIfDue(now: Date = Date(), force: Bool = false) {
        guard isLoaded, !isDemo, !cacheUnreadable, gitHubWorker == nil,
              let url = connected.settings.repository, !url.isFileURL,
              force || now >= nextGitHubCheck else { return }
        let token = gitHubGeneration, reader = gitHub
        nextGitHubCheck = now.addingTimeInterval(60)
        if let last = connected.mainCheckedAt, now.timeIntervalSince(last) > 100 {
            retireMain("Checking GitHub main…")
        }
        gitHubWorker = Task { [weak self] in
            defer {
                if self?.gitHubGeneration == token { self?.gitHubWorker = nil }
            }
            do {
                let sha = try await GitHubMain.background { try reader.revision(url) }
                guard let self, !Task.isCancelled, self.gitHubGeneration == token, !self.isDemo else { return }
                let key = GitHubMain.key(url, sha)
                let cached = self.connected.documents.first { $0.source == .github && $0.identifier == key }
                let doc: ConnectedAnswers.Document
                if let cached { doc = cached }
                else {
                    self.retireMain("GitHub main changed. Checking the new code…")
                    doc = try await GitHubMain.background {
                        let snapshot = try reader.snapshot(url, sha: sha, now: now)
                        guard try reader.revision(url) == sha else { throw GitHubMain.Failure.changed }
                        return snapshot
                    }
                }
                guard !Task.isCancelled, self.gitHubGeneration == token, !self.isDemo else { return }
                let changed = cached == nil || self.connected.mainPending == true
                var next = self.connected
                if cached == nil {
                    next.documents.removeAll { $0.source == .github }
                    next.documents.append(doc)
                    next.filterExcluded()
                    next.reviewDigest = nil
                }
                next.mainPending = nil
                next.mainCheckedAt = Date()
                next.mainStatus = GitHubMain.status(doc, sha)
                self.connected = next
                if changed {
                    self.reloadPersonalAnswers(recheck: true)
                    // Long calls use the in-memory revision. The next full refresh persists it.
                    if !self.recording && !self.starting {
                        do { try next.save(self.connectedFile) }
                        catch { self.syncStatus = "GitHub checked. Couldn’t save the new index." }
                    }
                }
            } catch {
                guard let self, !Task.isCancelled, self.gitHubGeneration == token else { return }
                self.retireMain("Couldn’t verify GitHub main. Code answers are hidden. Check SSH access.")
            }
        }
    }

    private func retireMain(_ message: String) {
        let wasVisible = connected.mainPending != true
        connected.mainPending = true
        connected.mainStatus = message
        if wasVisible { reloadPersonalAnswers(recheck: true) }
    }

    private func refreshDueSources() {
        guard automaticallyAssist else { return }
        // Calendar notifications are unavailable until the user connects Calendar.
        if !calendar.connected, !isDemo, dailyRoot != nil, Date() >= nextDailyCheck {
            calendarChanged()
        }
        checkGitHubIfDue()
        guard !syncing, nextRefresh <= Date() else { return }
        refreshSources(checkMain: false)
    }

    func refreshSources(checkMain: Bool = true) {
        if checkMain { checkGitHubIfDue(force: true) }
        guard connected.settings.enabled, !cacheUnreadable, !isDemo, !recording, !starting, isLoaded else { return }
        cancelSourceRefresh()
        if dailyRoot != nil { calendarChanged() }
        let generation = sourceGeneration
        let old = connected, history = Array(records.values)
        let upcoming = old.settings.automaticDaily == true && calendar.connected ? calendar.meetings : []
        let meeting = session.id, title = displayTitle, event = meetingEvent, project = personalProject
        syncing = true
        syncStatus = nil
        nextRefresh = Date().addingTimeInterval(30 * 60)
        sourceWorker = Task { [weak self] in
            let rebuild = Task.detached(priority: .utility) {
                try await SourceRefresh.rebuild(old, records: history, upcoming: upcoming)
            }
            defer {
                if self?.sourceGeneration == generation { self?.syncing = false; self?.sourceWorker = nil }
            }
            do {
                var next = try await withTaskCancellationHandler(operation: { try await rebuild.value },
                                                                 onCancel: { rebuild.cancel() })
                guard let self, !Task.isCancelled, generation == self.sourceGeneration, !self.recording, !self.starting else { return }
                next.retainMain(from: self.connected)
                // Publish local matches before optional cloud comparison finishes.
                do { try next.save(self.connectedFile) }
                catch {
                    // A disk error must never keep unverified replies searchable.
                    if next.settings.usesConnector {
                        self.connected.granolaProgress?.unavailable = true
                        self.reloadPersonalAnswers()
                        self.nextRefresh = Date().addingTimeInterval(300)
                    }
                    throw error
                }
                self.connected = next
                if let progress = next.granolaProgress, next.settings.usesConnector {
                    if progress.unavailable { self.nextRefresh = Date().addingTimeInterval(300) }
                    else if progress.pending > 0 { self.nextRefresh = Date().addingTimeInterval(20) }
                    else if !progress.failed.isEmpty { self.nextRefresh = Date().addingTimeInterval(600) }
                }
                self.reloadPersonalAnswers()
            } catch {
                if self?.sourceGeneration == generation {
                    self?.syncStatus = "Couldn’t refresh. The last saved index may be out of date."
                }
            }
        }
    }
}

// The user's own word list. See `PersonalVocabulary`.
extension TranscriptModel {
    private var vocabularyFile: URL { fileURL.deletingLastPathComponent().appendingPathComponent(PersonalVocabulary.fileName) }
    private static let dismissedVocabularyKey = PreferenceKey.sourceKey("vocabulary.dismissed")

    private func loadVocabulary() {
        PersonalVocabulary.current = .empty
        guard FileManager.default.fileExists(atPath: vocabularyFile.path) else { return }
        do {
            let info = try vocabularyFile.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? .max) <= 256_000 else {
                vocabularyReadError = true
                return
            }
            let text = try String(contentsOf: vocabularyFile, encoding: .utf8)
            guard text.count <= PersonalVocabulary.maxCharacters else { vocabularyReadError = true; return }
            vocabularyText = text
            PersonalVocabulary.current = PersonalVocabulary(text)
        } catch { vocabularyReadError = true }
    }

    @discardableResult func setVocabulary(_ text: String) -> Bool {
        guard !vocabularyReadError, text.count <= PersonalVocabulary.maxCharacters, text.utf8.count <= 256_000 else { return false }
        guard text != vocabularyText else { return true }
        let fm = FileManager.default, dir = vocabularyFile.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let tmp = dir.appendingPathComponent(UUID().uuidString)
            guard fm.createFile(atPath: tmp.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else { return false }
            guard Darwin.rename(tmp.path, vocabularyFile.path) == 0 else {
                try? fm.removeItem(at: tmp)
                return false
            }
        } catch { return false }
        vocabularyText = text
        let list = PersonalVocabulary(text)
        guard list != PersonalVocabulary.current else { return true }
        PersonalVocabulary.current = list
        // Every index holds words read through the previous list.
        answerIndex = nil
        refreshTypedEvidence()
        reloadPersonalAnswers(recheck: true)
        return true
    }

    private func clearVocabularyReview() {
        vocabularyWorker?.cancel()
        vocabularyWorker = nil
        vocabularyReviewID = nil
        vocabularySuggestions = []
    }

    // Re-evaluate the open meeting against the sources still available to it.
    func refreshVocabularySuggestions() {
        clearVocabularyReview()
        guard isLoaded, !isDemo, !recording, !starting, let record = records[session.id],
              !record.session.segments.isEmpty else { return }
        let reviewed = personalAnswers, snapshot = connected, title = displayTitle, event = meetingEvent
        let id = session.id, project = personalProject
        vocabularyReviewID = id
        let dismissed = Set(UserDefaults.standard.stringArray(forKey: Self.dismissedVocabularyKey) ?? [])
        vocabularyWorker = Task { [weak self] in
            let work = Task.detached(priority: .utility) { () -> [VocabularySuggestion] in
                let rows = reviewed + snapshot.rows(for: id, title: title, event: event, project: project)
                guard !rows.isEmpty, !Task.isCancelled else { return [] }
                let index = PersonalAnswerIndex(rows, monitoringCode: snapshot.settings.repository != nil)
                var missed: [(question: String, reply: String)] = []
                for draft in ConnectedAnswers.Document.saved(record).drafts where !draft.isOpen {
                    guard !Task.isCancelled else { return [] }
                    if index.reply(draft.question) == nil { missed.append((draft.question, draft.answer)) }
                }
                return PersonalVocabulary.suggestions(missed: missed,
                    saved: rows.map { (question: $0.draft.question, answer: $0.draft.answer) }, dismissed: dismissed)
            }
            let found = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
            guard let self, !Task.isCancelled, self.session.id == id, !self.isDemo, !self.recording,
                  !self.starting, self.meetingEvent == event, self.personalProject == project else { return }
            self.vocabularySuggestions = found
        }
    }

    @discardableResult func acceptVocabularySuggestion(_ item: VocabularySuggestion) -> Bool {
        guard vocabularyReviewID == session.id, vocabularySuggestions.contains(item) else { return false }
        let edited = PersonalVocabulary.adding(item.heard, to: item.saved, in: vocabularyText)
        guard PersonalVocabulary(edited).equates(item.heard, item.saved) else { return false }
        return setVocabulary(edited)
    }

    func dismissVocabularySuggestion(_ item: VocabularySuggestion) {
        guard vocabularyReviewID == session.id, vocabularySuggestions.contains(item) else { return }
        let dismissed = (UserDefaults.standard.stringArray(forKey: Self.dismissedVocabularyKey) ?? []) + [item.id]
        UserDefaults.standard.set(Array(dismissed.suffix(200)), forKey: Self.dismissedVocabularyKey)
        vocabularySuggestions.removeAll { $0 == item }
    }
}
