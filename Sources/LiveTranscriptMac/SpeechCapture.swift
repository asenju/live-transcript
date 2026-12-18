import AppKit
import AVFoundation
import Foundation
import CoreMedia
import Speech
import OSLog
import TranscriptCore

enum RecordingSettings {
    case microphone, macAudio, speechRecognition, dictation

    var buttonTitle: String {
        switch self {
        case .microphone: return "Open Microphone Settings"
        case .macAudio: return "Open Screen Recording Settings"
        case .speechRecognition: return "Open Speech Recognition Settings"
        case .dictation: return "Open Dictation Settings"
        }
    }

    var url: URL {
        let target: String
        switch self {
        case .microphone: target = "com.apple.preference.security?Privacy_Microphone"
        case .macAudio: target = "com.apple.preference.security?Privacy_ScreenCapture"
        case .speechRecognition: target = "com.apple.preference.security?Privacy_SpeechRecognition"
        case .dictation: target = "com.apple.Keyboard-Settings.extension"
        }
        return URL(string: "x-apple.systempreferences:" + target)!
    }
}

struct SpeechCaptureFailure: LocalizedError {
    let message: String
    var settings: RecordingSettings? = nil
    var retryablePlayback = false
    var errorDescription: String? { message }
}

/// Settings read when Record is pressed.
struct SpeechTuning {
    var localeIdentifier = Preferences.defaultSpeechLocale
    var pause: TimeInterval = Preferences.defaultPause
    var restartInterval: TimeInterval = Preferences.defaultRestartInterval
    var warnWhenSilent = true

    static func current(_ defaults: UserDefaults = .standard) -> SpeechTuning {
        func number(_ key: String, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            Preferences.clamped((defaults.object(forKey: key) as? Double) ?? fallback, to: range, fallback: fallback)
        }
        return SpeechTuning(localeIdentifier: defaults.string(forKey: PreferenceKey.speechLocale) ?? Preferences.defaultSpeechLocale,
                            pause: number(PreferenceKey.pauseBeforeCommit, Preferences.pauseRange, Preferences.defaultPause),
                            restartInterval: number(PreferenceKey.restartInterval, Preferences.restartIntervalRange, Preferences.defaultRestartInterval),
                            warnWhenSilent: (defaults.object(forKey: PreferenceKey.silenceWarning) as? Bool) ?? true)
    }
}

/// Native Mac capture. Audio is appended on the audio callback, not the main actor.
/// About one second of recent audio is kept so a replacement request can hear speech that
/// arrived while the previous request was ending.
private final class RequestSink: @unchecked Sendable {
    private struct Recent {
        var buffer: AVAudioPCMBuffer
        var microphoneRMS: Double
        var playbackRMS: Double
        var start: Int
        var end: Int { start + Int(buffer.frameLength) }
    }
    private static let historySamples = 16_000
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var timeline = SpeechSourceTimeline()
    private var recent: [Recent] = []
    private var totalSamples = 0
    private var requestStart = 0
    private var replayFrom = 0

    /// Feeds `next`, first replaying recent audio the previous request did not recognize.
    func attach(_ next: SFSpeechAudioBufferRecognitionRequest) {
        lock.lock(); defer { lock.unlock() }
        timeline.reset()
        let earliest = max(replayFrom, totalSamples - Self.historySamples)
        let replay = recent.filter { $0.end > earliest }
        requestStart = replay.first?.start ?? totalSamples
        for item in replay {
            next.append(item.buffer)
            timeline.append(sampleCount: Int(item.buffer.frameLength), microphoneRMS: item.microphoneRMS, playbackRMS: item.playbackRMS)
        }
        request = next
    }
    /// Stops feeding the current request. Audio after `seconds` (request-relative) stays eligible for replay.
    func detach(replayFrom seconds: TimeInterval?) {
        lock.lock(); defer { lock.unlock() }
        request = nil
        replayFrom = seconds.map { requestStart + Int($0 * timeline.sampleRate) } ?? totalSamples
    }
    var audioDuration: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return timeline.duration
    }
    func append(_ buffer: AVAudioPCMBuffer, microphoneRMS: Double, playbackRMS: Double) {
        lock.lock(); defer { lock.unlock() }
        recent.append(Recent(buffer: buffer, microphoneRMS: microphoneRMS, playbackRMS: playbackRMS, start: totalSamples))
        totalSamples += Int(buffer.frameLength)
        while let first = recent.first, first.end <= totalSamples - Self.historySamples { recent.removeFirst() }
        guard let request else { return }
        request.append(buffer)
        timeline.append(sampleCount: Int(buffer.frameLength), microphoneRMS: microphoneRMS, playbackRMS: playbackRMS)
    }
    func untimedSource(from start: TimeInterval, through end: TimeInterval) -> SpeakerSide {
        lock.lock(); defer { lock.unlock() }
        return timeline.untimedSource(from: start, through: end)
    }
    /// A short, single-input window indicates a handoff even when neither speaker pauses.
    var currentInput: SpeakerSide {
        lock.lock(); defer { lock.unlock() }
        let end = timeline.duration
        guard end >= 0.55 else { return .unknown }
        return timeline.source(for: end - 0.55, through: end)
    }
    var previewSource: SpeakerSide {
        lock.lock(); defer { lock.unlock() }
        return timeline.previewSource
    }
    func source(from startTime: TimeInterval, through endTime: TimeInterval) -> SpeakerSide {
        lock.lock(); defer { lock.unlock() }
        return timeline.source(for: startTime, through: endTime)
    }
}

private struct SpeechSegmentTiming {
    var substring: String
    var start: TimeInterval
    var end: TimeInterval
}

enum SpeechCaptureMode: String, CaseIterable, Identifiable {
    case microphone, meetingAndMicrophone, meetingAudio
    var id: String { rawValue }
    var title: String {
        switch self {
        case .microphone: return "Microphone only"
        case .meetingAndMicrophone: return "Microphone + Mac audio"
        case .meetingAudio: return "Mac audio only"
        }
    }
    var includesMicrophone: Bool { self != .meetingAudio }
    var includesMeetingAudio: Bool { self != .microphone }
}

/// Keep both speech inputs separate where supported, with a local mixed fallback.
@MainActor final class SpeechCapture {
    var onInterim: (String, SpeakerSide) -> Void = { _, _ in }
    var onFinal: (String) -> Void = { _ in }
    var onSourceSelected: (String) -> Void = { _ in }
    var onFinalWithSource: ((String, String) -> Void)?
    /// Names and terms to listen for, read again for every new recognition request.
    var vocabulary: () -> [String] = { [] }
    var onError: (SpeechCaptureFailure) -> Void = { _ in }
    var onStatus: (String) -> Void = { _ in }
    var onLevels: (Double, Double) -> Void = { _, _ in }
    /// The most important current problem that does not stop recording, or nil.
    var onWarning: (String?) -> Void = { _ in }
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "org.livetranscript.mac", category: "Recording")
    private var engine = AVAudioEngine()
    private var recognition: SpeechRecognitionChannel?
    private var separate: SeparateSpeechRecognition?
    var earlyQuestionResults: () -> Bool = { false }
    private var mixer: SpeechAudioMixer?
    var lastPlaybackSignal: TimeInterval? { mixer?.lastPlaybackSignal }
    var onPlaybackChange: (Bool) -> Void = { _ in }
    var onSignalStatus: (PlaybackMonitor.Status?) -> Void = { _ in }
    private var monitor: PlaybackMonitor?
    private var playbackReady = false
    private var systemAudio: SystemAudioCapture?
    private var playbackRestart: Task<Void, Never>?
    private var recovery = PlaybackRecovery()
    private var progress = PlaybackProgress()
    private var tapInstalled = false
    private var active = false
    private var operation = UUID()
    private var mode: SpeechCaptureMode = .microphone
    private var tuning = SpeechTuning()
    private enum Warning: Int { case microphoneDevice, macAudio, speech, playbackProgress, microphoneSilent }
    private var warnings: [Warning: String] = [:]
    private var configurationObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var microphoneRestart: Task<Void, Never>?
    private var microphoneFailures = 0
    private var microphoneStartedAt = Date()
    private var lastMicrophoneSignal = Date()

    func start(mode: SpeechCaptureMode = .microphone, tuning: SpeechTuning = SpeechTuning()) async throws {
        stop()
        let operation = UUID()
        self.operation = operation
        logger.info("Record requested; mode=\(mode.rawValue, privacy: .public)")
        onStatus("Checking speech access…")
        let authorized = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
        guard self.operation == operation else { throw CancellationError() }
        guard authorized else {
            throw SpeechCaptureFailure(message: "Allow Speech Recognition in System Settings → Privacy & Security.", settings: .speechRecognition)
        }
        if mode.includesMicrophone {
            onStatus("Checking microphone access…")
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard self.operation == operation else { throw CancellationError() }
            guard allowed else {
                throw SpeechCaptureFailure(message: "Allow Microphone in System Settings → Privacy & Security.", settings: .microphone)
            }
        }
        active = true
        self.mode = mode
        self.tuning = tuning
        do {
            _ = try await startRecognition(mode: mode, tuning: tuning)
            if mode.includesMicrophone {
                onStatus("Starting microphone…")
                try startMicrophone()
                observeConfigurationChanges()
            }
            if mode.includesMeetingAudio {
                onStatus("Starting playback capture…")
                try await startMacAudio()
            }
            guard self.operation == operation, active else { throw CancellationError() }
            onStatus("Listening")
            logger.info("Capture started")
        } catch {
            if self.operation == operation { stop() }
            throw error
        }
    }

    /// Start the same recognition pipeline for hardware capture or a clocked, isolated audio rehearsal.
    func startRecognition(mode: SpeechCaptureMode, tuning: SpeechTuning) async throws -> SpeechAudioMixer {
        let operation = self.operation
        let channel = SpeechRecognitionChannel(tuning: tuning)
        channel.onInterim = { [weak self] text, side in
            if !text.isEmpty, side != .you { self?.progress = PlaybackProgress() }
            self?.onInterim(text, mode == .microphone ? .you : mode == .meetingAudio ? .other : side)
        }
        channel.onCommit = { [weak self] text, side in
            guard let self else { return }
            // With one input there is nothing to tell apart: Mac audio only is the other side, the microphone only is you.
            let side: SpeakerSide = switch mode {
            case .meetingAudio: .other
            case .microphone: .you
            case .meetingAndMicrophone: side
            }
            if side != .you { self.progress = PlaybackProgress() }
            self.onFinal(text)
            self.onFinalWithSource?(text, side.sourceLabel)
        }
        channel.onError = { [weak self] error in self?.fail(error) }
        channel.vocabulary = { [weak self] in self?.vocabulary() ?? [] }
        channel.onWarning = { [weak self] text in self?.setWarning(.speech, text) }
        let sink = channel.sink
        let mixer = SpeechAudioMixer(onBuffer: { buffer, micRMS, playbackRMS in
            sink.append(buffer, microphoneRMS: micRMS, playbackRMS: playbackRMS)
        }, onLevels: { [weak self] mic, playback in
            Task { @MainActor [weak self] in
                guard let self, self.operation == operation else { return }
                if self.earlyQuestionResults() {
                    self.separate?.checkCallerPause(lastSignal: self.lastPlaybackSignal,
                                                    now: ProcessInfo.processInfo.systemUptime)
                }
                guard self.active else { return }
                self.onLevels(mic, playback)
                self.watchMicrophone(level: mic)
                if self.systemAudio != nil {
                    self.checkPlayback(microphone: mic)
                    let stalled = self.progress.observe(audible: playback >= 0.025, at: ProcessInfo.processInfo.systemUptime)
                    self.setWarning(.playbackProgress, stalled ? "Mac audio is coming in, but there’s no new transcript. Check the conversation." : nil)
                }
            }
        })
        if mode == .meetingAndMicrophone, #available(macOS 26, *) {
            let inputs = SeparateSpeechRecognition()
            inputs.onRecovery = { [weak self] side in
                self?.logger.info("Restarted one speech input: \(side.shortLabel, privacy: .public)")
            }
            inputs.onInterim = channel.onInterim
            inputs.onCommit = channel.onCommit
            inputs.onFailure = { [weak self] in
                guard let self, self.operation == operation, self.separate != nil else { return }
                self.separate = nil
                do {
                    try self.startMixed(channel)
                    mixer.setSeparateInputs(nil)
                    self.setWarning(.speech, "Separate speech streams stopped. Recording continues with combined audio.")
                } catch {
                    self.fail(SpeechCaptureFailure(message: "Speech recognition stopped. Start recording again."))
                }
            }
            let sink = try? await inputs.start(locale: Locale(identifier: tuning.localeIdentifier),
                                               vocabulary: vocabulary(), pause: tuning.pause)
            guard self.operation == operation, !Task.isCancelled else { inputs.stop(); throw CancellationError() }
            if let sink {
                separate = inputs
                mixer.setSeparateInputs(sink)
                onStatus("Recognizing microphone and Mac audio separately")
            } else {
                inputs.stop()
            }
        }
        if separate == nil { try startMixed(channel) }
        self.mixer = mixer
        mixer.start()
        return mixer
    }

    private func startMixed(_ channel: SpeechRecognitionChannel) throws {
        recognition = channel
        try channel.start()
    }

    /// Explicit Answer now uses the same commit boundary as a pause, without restarting recognition.
    func finishCurrentLine() {
        separate?.commitInterim()
        recognition?.commitInterim()
    }

    func stop() {
        if active { logger.info("Capture stopped") }
        active = false
        operation = UUID()
        playbackRestart?.cancel(); playbackRestart = nil
        playbackReady = false
        monitor = nil
        recovery = PlaybackRecovery(); progress = PlaybackProgress()
        microphoneRestart?.cancel(); microphoneRestart = nil
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        recognition?.sink.detach(replayFrom: nil)
        stopMicrophone()
        systemAudio?.stop(); systemAudio = nil
        mixer?.stop(); mixer = nil
        separate?.stop(); separate = nil
        recognition?.stop(); recognition = nil
        if !warnings.isEmpty { warnings = [:]; onWarning(nil) }
        onInterim("", .unknown)
        onLevels(0, 0)
    }

    private func fail(_ error: SpeechCaptureFailure) {
        guard active else { return }
        stop()
        onError(error)
    }

    private func setWarning(_ kind: Warning, _ text: String?) {
        guard warnings[kind] != text else { return }
        warnings[kind] = text
        onWarning(warnings.sorted { $0.key.rawValue < $1.key.rawValue }.first?.value)
    }

    // MARK: Microphone

    private func startMicrophone() throws {
        guard let mixer else { return }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw SpeechCaptureFailure(message: "No microphone input is available.")
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in mixer.appendMicrophone(buffer) }
        tapInstalled = true
        engine.prepare()
        try engine.start()
        microphoneStartedAt = Date()
        lastMicrophoneSignal = microphoneStartedAt
    }

    private func stopMicrophone() {
        engine.stop()
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
    }

    /// AirPods, docks and default-device changes reconfigure the engine and stop the tap without an error.
    private func observeConfigurationChanges() {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        let generation = operation
        configurationObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                                       object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.active, self.operation == generation else { return }
                self.logger.info("Audio configuration changed")
                self.monitor?.deviceChanged(at: ProcessInfo.processInfo.systemUptime)
                self.scheduleMicrophoneRestart(after: 0.3)
            }
        }
    }

    private func scheduleMicrophoneRestart(after delay: TimeInterval) {
        guard active, mode.includesMicrophone, microphoneRestart == nil else { return }
        let operation = self.operation
        microphoneRestart = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.active, self.operation == operation else { return }
            self.microphoneRestart = nil
            self.restartMicrophone()
        }
    }

    private func restartMicrophone() {
        logger.info("Restarting microphone input")
        stopMicrophone()
        // A fresh engine picks up the current default input device and its format.
        engine = AVAudioEngine()
        observeConfigurationChanges()
        do {
            try startMicrophone()
            microphoneFailures = 0
            setWarning(.microphoneDevice, nil)
        } catch {
            stopMicrophone()
            microphoneFailures += 1
            logger.error("Microphone restart failed: \(error.localizedDescription, privacy: .public)")
            setWarning(.microphoneDevice, "Microphone unavailable after an audio device change. Retrying…")
            scheduleMicrophoneRestart(after: min(10, pow(2, Double(microphoneFailures))))
        }
    }

    private func watchMicrophone(level: Double) {
        guard mode.includesMicrophone, let mixer else { return }
        let now = Date()
        if level > 0 { lastMicrophoneSignal = now }
        let lastBuffer = max(mixer.lastMicrophoneBuffer, microphoneStartedAt)
        // No buffers at all means the input stalled; restart it even if no notification arrived.
        if now.timeIntervalSince(lastBuffer) > 5, now.timeIntervalSince(microphoneStartedAt) > 10 {
            scheduleMicrophoneRestart(after: 0)
        }
        let silent = now.timeIntervalSince(lastMicrophoneSignal) >= 5
        setWarning(.microphoneSilent, tuning.warnWhenSilent && silent
            ? "No microphone signal. Check the input in System Settings → Sound." : nil)
    }

    // MARK: Mac audio

    private func checkPlayback(microphone: Double) {
        guard playbackReady, let activity = mixer?.playbackActivity, var monitor else { return }
        let previous = monitor.status
        let retry = monitor.observe(at: ProcessInfo.processInfo.systemUptime, lastBuffer: activity.buffer,
                                    lastSound: activity.sound, microphoneActive: microphone > 0.035)
        self.monitor = monitor
        if previous != monitor.status { onSignalStatus(monitor.status) }
        if retry { refreshPlayback() }
    }

    func retryMacAudio() {
        guard active, playbackReady, let status = monitor?.status, status != .reconnecting else { return }
        monitor?.reconnect(at: ProcessInfo.processInfo.systemUptime)
        onSignalStatus(.reconnecting)
        refreshPlayback()
    }

    /// Only replace the playback stream. Keep the microphone, recognizers and meeting alive.
    private func refreshPlayback() {
        guard active, playbackReady, playbackRestart == nil, let capture = systemAudio else { return }
        playbackReady = false
        systemAudio = nil
        capture.stop()
        progress = PlaybackProgress()
        setWarning(.playbackProgress, nil)
        schedulePlayback(after: 0, transportRecovery: false)
    }

    private func startMacAudio() async throws {
        guard let mixer else { return }
        playbackReady = false
        let capture = SystemAudioCapture { buffer in mixer.appendPlayback(buffer) }
        capture.onSourceSelected = { [weak self] name in self?.onSourceSelected(name) }
        capture.onError = { [weak self, weak capture] error in
            guard let self, let capture, self.systemAudio === capture else { return }
            self.systemAudio = nil
            self.playbackReady = false
            self.onPlaybackChange(false)
            self.handlePlaybackFailure(error)
        }
        systemAudio = capture
        do {
            try await capture.start()
            guard systemAudio === capture else { throw CancellationError() }
            let now = ProcessInfo.processInfo.systemUptime
            if monitor == nil { monitor = PlaybackMonitor(start: now) }
            else { monitor?.reconnect(at: now) }
            playbackReady = true
        } catch {
            if systemAudio === capture { systemAudio = nil; capture.stop() }
            throw error
        }
    }

    private func handlePlaybackFailure(_ error: SpeechCaptureFailure) {
        guard active, mode.includesMeetingAudio, systemAudio == nil else { return }
        progress = PlaybackProgress()
        setWarning(.playbackProgress, nil)
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        if error.retryablePlayback, let delay = recovery.retry(afterErrorAt: ProcessInfo.processInfo.systemUptime) {
            setWarning(.macAudio, mode.includesMicrophone
                       ? "Microphone only. Retrying Mac audio in \(delay)s…"
                       : "Mac audio interrupted. Retrying in \(delay)s…")
            onSourceSelected(mode.includesMicrophone ? "Microphone only" : "Mac audio interrupted")
            schedulePlayback(after: delay)
            return
        }
        guard mode.includesMicrophone else { fail(error); return }
        setWarning(.macAudio, "Mac audio stopped. Only your microphone is recording.")
        onSourceSelected("Microphone only · Mac audio stopped")
        // Preserve wake recovery for display sleep. Explicit stops never install an observer.
        guard error.retryablePlayback else { return }
        let generation = operation
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification,
                                                                         object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.operation == generation, self.active, self.systemAudio == nil,
                      self.playbackRestart == nil, self.wakeObserver != nil else { return }
                self.schedulePlayback(after: 2)
            }
        }
    }

    private func schedulePlayback(after delay: Int, transportRecovery: Bool = true) {
        let generation = operation
        playbackRestart = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.operation == generation, self.active, self.systemAudio == nil else { return }
            self.playbackRestart = nil
            do {
                try await self.startMacAudio()
                guard self.operation == generation, self.active else { return }
                if let observer = self.wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
                self.wakeObserver = nil
                self.recovery.resumed(at: ProcessInfo.processInfo.systemUptime)
                self.setWarning(.macAudio, nil)
                if transportRecovery { self.onPlaybackChange(true) }
            } catch is CancellationError {
                return
            } catch {
                guard self.operation == generation else { return }
                if !transportRecovery { self.onPlaybackChange(false) }
                self.handlePlaybackFailure(error as? SpeechCaptureFailure ?? SpeechCaptureFailure(message: "Mac audio stopped."))
            }
        }
    }
}

@MainActor private final class SpeechRecognitionChannel {
    var onInterim: (String, SpeakerSide) -> Void = { _, _ in }
    var onCommit: (String, SpeakerSide) -> Void = { _, _ in }
    var onError: (SpeechCaptureFailure) -> Void = { _ in }
    var onWarning: (String?) -> Void = { _ in }
    var vocabulary: () -> [String] = { [] }
    let sink = RequestSink()
    private let tuning: SpeechTuning
    private let timing: SpeechRotationTiming
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var timer: Timer?
    private var active = false
    private var token = UUID()
    private var interim = ""
    private var input: SpeakerSide = .unknown
    private var inputStart: TimeInterval = 0
    /// Speech from a replaced request that had not reached a pause; committed with what follows it.
    private var carried: [(text: String, side: SpeakerSide)] = []
    private var latestSegments: [SpeechSegmentTiming] = []
    private var lastCommittedSegmentEnd: TimeInterval = 0
    private var transcriptBuffer = SpeechTranscriptBuffer()
    private var hadSpeech = false
    private var lastChange = Date()
    private var requestStarted = Date()
    private var restartTask: Task<Void, Never>?
    private var restartPolicy = SpeechRestartPolicy()
    private var struggling = false
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "org.livetranscript.mac", category: "Speech")
    private enum RotationReason { case scheduled, final, error }

    init(tuning: SpeechTuning) {
        self.tuning = tuning
        timing = SpeechRotationTiming(restartInterval: tuning.restartInterval)
    }

    private var languageName: String {
        Locale.current.localizedString(forIdentifier: tuning.localeIdentifier) ?? tuning.localeIdentifier
    }

    func start() throws {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: tuning.localeIdentifier)), recognizer.isAvailable else {
            throw failure("Apple Speech is unavailable for \(languageName). Check your Mac’s Speech Recognition settings, or choose another speech language in Live Transcript Settings.")
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw failure("On-device \(languageName) speech recognition is unavailable on this Mac. Open Dictation Settings, turn on Dictation, and add \(languageName) if needed. Wait for the download to finish, then try again.", settings: .dictation)
        }
        self.recognizer = recognizer
        active = true
        restartPolicy = SpeechRestartPolicy()
        beginRequest()
        timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.checkPause() }
        }
    }

    func stop() {
        active = false
        token = UUID()
        restartTask?.cancel(); restartTask = nil
        sink.detach(replayFrom: nil)
        timer?.invalidate(); timer = nil
        request?.endAudio(); task?.cancel(); request = nil; task = nil
        commitInterim()
    }
    private func beginRequest() {
        guard active, let recognizer else { return }
        token = UUID()
        let currentToken = token
        transcriptBuffer = SpeechTranscriptBuffer(); hadSpeech = false
        latestSegments = []; lastCommittedSegmentEnd = 0
        inputStart = 0; input = .unknown
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        request.addsPunctuation = true
        request.contextualStrings = vocabulary()
        requestStarted = Date()
        self.request = request
        sink.attach(request)
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let segments = result?.bestTranscription.segments.map {
                SpeechSegmentTiming(substring: $0.substring, start: $0.timestamp, end: $0.timestamp + $0.duration)
            } ?? []
            let isFinal = result?.isFinal ?? false
            let recognitionError = error as NSError?
            Task { @MainActor [weak self] in
                guard let self, self.active, self.token == currentToken else { return }
                if let text {
                    self.checkInputChange()
                    self.latestSegments = segments
                    self.transcriptBuffer.update(text)
                    if let orphan = self.transcriptBuffer.takeOrphaned() {
                        // A quick reply started a new utterance before the pause commit; save the earlier one now.
                        for run in Self.merged(self.carried + [(orphan, .unknown)]) { self.onCommit(run.text, run.side) }
                        self.carried = []
                    }
                    let pending = self.transcriptBuffer.pending
                    if self.interim != pending { self.lastChange = Date() }
                    self.interim = pending
                    // Only a local preview uses this estimate. Committed speaker runs use the full word timeline.
                    let end = segments.last?.end ?? 0
                    let side = end > 0 ? self.sink.source(from: max(0, end - 0.8), through: end) : .unknown
                    let preview = self.sink.previewSource
                    self.onInterim(self.displayText, side == .unknown ? (preview == .mixed ? self.sink.currentInput : preview) : side)
                    if !text.isEmpty {
                        self.hadSpeech = true
                        if self.struggling { self.struggling = false; self.onWarning(nil) }
                    }
                    if isFinal { self.rotate(.final); return }
                }
                if let recognitionError {
                    self.logger.error("Recognition ended: domain=\(recognitionError.domain, privacy: .public) code=\(recognitionError.code, privacy: .public)")
                    // Only problems the user must fix in System Settings end the recording; the rest restart with backoff.
                    if SpeechErrorPolicy.action(domain: recognitionError.domain, code: recognitionError.code) == .stop {
                        let failure = self.failureMessage(for: recognitionError)
                        self.stop()
                        self.onError(failure)
                    } else {
                        self.rotate(.error)
                    }
                }
            }
        }
    }
    private func failureMessage(for error: NSError) -> SpeechCaptureFailure {
        switch error.code {
        case 102:
            return SpeechCaptureFailure(message: "On-device \(languageName) speech is not installed. Open Dictation Settings, turn on Dictation, and add \(languageName) if needed. Wait for the download to finish, then start recording again.", settings: .dictation)
        default:
            return SpeechCaptureFailure(message: "Dictation is turned off on this Mac. Open Dictation Settings and turn on Dictation, then start recording again. Your microphone audio will still be transcribed on this Mac.", settings: .dictation)
        }
    }
    private var displayText: String {
        (carried.map(\.text) + [interim]).filter { !$0.isEmpty }.joined(separator: " ")
    }
    private static func merged(_ runs: [(text: String, side: SpeakerSide)]) -> [(text: String, side: SpeakerSide)] {
        var result: [(text: String, side: SpeakerSide)] = []
        for run in runs {
            let text = run.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if let last = result.last, last.side == run.side {
                result[result.count - 1].text = last.text + " " + text
            } else { result.append((text, run.side)) }
        }
        return result
    }
    /// Commits the request's pending words to the buffer and returns them split by source.
    private func takePendingRuns(endingAt end: TimeInterval? = nil) -> [(text: String, side: SpeakerSide)] {
        let boundary = end ?? sink.audioDuration
        defer { inputStart = boundary }
        let pending = transcriptBuffer.pending
        let timedWords = Self.timedWords(for: pending, in: latestSegments, after: lastCommittedSegmentEnd) { start, end in
            sink.source(from: start, through: end)
        }
        let text = transcriptBuffer.commit()
        guard !text.isEmpty else { return [] }
        guard let timedWords, let last = timedWords.last else {
            return [(text, sink.untimedSource(from: inputStart, through: boundary))]
        }
        lastCommittedSegmentEnd = max(lastCommittedSegmentEnd, last.endTime)
        if let runs = SpeechSourceTextSplitter.stableRuns(for: timedWords, textLengthUTF16: (text as NSString).length) {
            let nsText = text as NSString
            return runs.map { run in
                (nsText.substring(with: NSRange(location: run.startUTF16, length: run.endUTF16 - run.startUTF16)), run.source)
            }
        }
        return [(text, sink.source(from: timedWords[0].startTime, through: last.endTime))]
    }
    func commitInterim(endingAt end: TimeInterval? = nil) {
        let runs = Self.merged(carried + takePendingRuns(endingAt: end))
        carried = []
        interim = ""; onInterim("", .unknown)
        for run in runs { onCommit(run.text, run.side) }
    }
    /// Keeps an unfinished sentence across a request change instead of splitting it.
    private func carryInterim() {
        carried = Self.merged(carried + takePendingRuns())
        interim = ""; lastChange = Date()
        onInterim(displayText, carried.last?.side ?? .unknown)
    }

    private static func timedWords(for text: String, in segments: [SpeechSegmentTiming], after committedEnd: TimeInterval,
                                   classify: (TimeInterval, TimeInterval) -> SpeakerSide) -> [SpeechTimedWordSource]? {
        let wanted = wordTokens(in: text)
        guard !wanted.isEmpty else { return nil }
        let recognized = segments.flatMap { segment in
            wordTokens(in: segment.substring).map { token in
                (text: token.text, start: segment.start, end: segment.end)
            }
        }
        guard recognized.count >= wanted.count else { return nil }
        for start in 0...(recognized.count - wanted.count) {
            let candidate = recognized[start..<(start + wanted.count)]
            guard zip(candidate, wanted).allSatisfy({ $0.0.text == $0.1.text }),
                  candidate.last!.end > committedEnd + 0.01 else { continue }
            return zip(wanted, candidate).map { word, timing in
                SpeechTimedWordSource(startUTF16: word.startUTF16, endUTF16: word.endUTF16,
                                      startTime: timing.start, endTime: timing.end,
                                      source: classify(timing.start, timing.end))
            }
        }
        return nil
    }

    private static func wordTokens(in text: String) -> [(text: String, startUTF16: Int, endUTF16: Int)] {
        let range = NSRange(text.startIndex..., in: text)
        return SpeechTranscriptBuffer.wordExpression.matches(in: text, range: range).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            return (String(text[range]).lowercased(), match.range.location, match.range.location + match.range.length)
        }
    }
    private func rotate(_ reason: RotationReason) {
        guard active, restartTask == nil else { return }
        let delay = restartPolicy.delay(requestDuration: Date().timeIntervalSince(requestStarted), madeProgress: hadSpeech)
        token = UUID()
        let generation = token
        let replayFrom = SpeechRotationTiming.replayStart(lastWordEnd: latestSegments.last?.end,
                                                          audioDuration: sink.audioDuration, heardSpeech: hadSpeech)
        sink.detach(replayFrom: replayFrom)
        request?.endAudio(); task?.cancel()
        task = nil; request = nil
        // A final result is a finished utterance. Otherwise keep a short unfinished sentence open.
        let pendingLength = carried.reduce(0) { $0 + $1.text.count } + transcriptBuffer.pending.count
        if reason == .final || pendingLength > 600 { commitInterim() } else { carryInterim() }
        if restartPolicy.isStruggling && !struggling {
            struggling = true
            onWarning("Speech recognition is restarting. Recording continues.")
        }
        logger.info("Restarting speech request after \(delay, privacy: .public) seconds")
        restartTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.active, self.token == generation else { return }
            self.restartTask = nil
            self.beginRequest()
        }
    }
    // Acknowledge a switch only after sustained activity. Keep timestamps as
    // the authority for speaker labels, especially during overlapping speech.
    private func checkInputChange() {
        let next = sink.currentInput
        guard next == .other || next == .you, next != input else { return }
        if input != .unknown {
            let boundary = max(inputStart, sink.audioDuration - 0.55)
            if !interim.isEmpty { commitInterim(endingAt: boundary) }
            else { inputStart = boundary }
        }
        input = next
    }

    private func checkPause() {
        guard active else { return }
        checkInputChange()
        if (!interim.isEmpty || !carried.isEmpty) && Date().timeIntervalSince(lastChange) >= tuning.pause { commitInterim() }
        if timing.shouldRotate(requestAge: Date().timeIntervalSince(requestStarted),
                               hasPendingSpeech: !interim.isEmpty || !carried.isEmpty) { rotate(.scheduled) }
    }
    private func failure(_ message: String, settings: RecordingSettings? = nil) -> SpeechCaptureFailure {
        SpeechCaptureFailure(message: message, settings: settings)
    }
}
