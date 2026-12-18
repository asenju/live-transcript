import AVFoundation
import Foundation
import Speech
import TranscriptCore

// The mixer never waits for a recognizer to restart. Keep only the latest
// unfinalized audio per side, in memory. Attach the new consumer and replay
// under the same lock so a live block cannot overtake the interrupted word.
private final class SpeechInputWindow: @unchecked Sendable {
    typealias Sink = (AVAudioPCMBuffer) -> Bool
    private let lock = NSLock()
    private var pending: [(end: Int, buffer: AVAudioPCMBuffer)] = []
    private var end = 0
    private var sink: Sink?
    private var stopped = false
    private static let limit = 16_000 * 3

    func append(_ block: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !stopped else { return }
        end += Int(block.frameLength)
        pending.append((end,block))
        discard(through: end - Self.limit)
        if let sink, !sink(block) { self.sink = nil }
    }

    func attach(_ consume: @escaping Sink) -> Int {
        lock.lock(); defer { lock.unlock() }
        guard !stopped else { return end }
        let origin = pending.first.map { $0.end - Int($0.buffer.frameLength) } ?? end
        sink = consume
        for block in pending where !consume(block.buffer) { sink = nil; break }
        return origin
    }

    func confirmed(through frame: Int) {
        lock.lock(); defer { lock.unlock() }
        discard(through: frame)
    }

    private func discard(through frame: Int) {
        if let first = pending.first, first.end <= frame {
            pending.removeFirst(pending.prefix { $0.end <= frame }.count)
        }
    }

    func disconnect(stop: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        sink = nil
        if stop { stopped = true; pending.removeAll() }
    }
}

/// The analyzer operates on one signal. Keep its volatile revisions and lifecycle
/// per input as well, so talking over the caller cannot rewrite their question.
@MainActor final class SeparateSpeechRecognition {
    var onInterim: (String, SpeakerSide) -> Void = { _, _ in }
    var onCommit: (String, SpeakerSide) -> Void = { _, _ in }
    var onFailure: () -> Void = {}
    private var buffers: [SpeakerSide: SpeechTranscriptBuffer] = [:]
    private var order: [SpeakerSide] = []
    private var cancel: [SpeakerSide: () -> Void] = [:]
    private var windows: [SpeakerSide: SpeechInputWindow] = [:]
    private var attempts: [SpeakerSide: [TimeInterval]] = [:]
    private var generation: [SpeakerSide: UUID] = [:]
    private var restarting: [SpeakerSide: Task<Void,Never>] = [:]
    private var resume: ((SpeakerSide) async throws -> Void)?
    var onRecovery: (SpeakerSide) -> Void = { _ in }
    private var active = true
    private var finalizeCaller: (() -> Void)?
    private var lastRequested: TimeInterval?
    private var lastCallerRevision: TimeInterval?

    // Fast volatile results can stop a word short until the next model
    // update. Ask for the remaining words at the first quiet boundary of
    // a question. Never commit provisional text or flush the microphone.
    func checkCallerPause(lastSignal: TimeInterval?, now: TimeInterval) {
        guard active, let lastSignal, lastRequested != lastSignal,
              // A delayed burst of volatile results can still be catching
              // up with the audio. Do not cut it off in the middle of a word.
              let lastCallerRevision, now - lastCallerRevision >= 0.1,
              let text = buffers[.other]?.pending, !text.isEmpty, !text.hasSuffix("?"),
              let finalizeCaller, LiveQuestions.shouldRequestFinal(text, silentFor: now - lastSignal) else { return }
        lastRequested = lastSignal
        finalizeCaller()
    }
    private var displayed: (text: String, side: SpeakerSide)?

    @available(macOS 26, *)
    func start(locale: Locale, vocabulary: [String], pause: TimeInterval) async throws -> SpeechAudioMixer.SeparateInputs? {
        guard SpeechTranscriber.isAvailable,
              let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale),
              await SpeechTranscriber.installedLocales.contains(supported) else { return nil }
        // No asset requests or downloads. If either input is unavailable, use the existing local recognizer.
        let mic = SpeechInputWindow(), mac = SpeechInputWindow()
        windows = [.you: mic, .other: mac]
        resume = { [weak self] side in
            try await self?.prepare(side, locale: supported, vocabulary: vocabulary, pause: pause)
        }
        try await prepare(.you, locale: supported, vocabulary: vocabulary, pause: pause)
        try await prepare(.other, locale: supported, vocabulary: vocabulary, pause: pause)
        guard active else { throw CancellationError() }
        guard let format = AVAudioFormat(commonFormat:.pcmFormatInt16, sampleRate:16_000, channels:1, interleaved:false) else { return nil }
        return { [weak self] microphone, playback, frames in
            for (samples, window) in [(microphone,mic),(playback,mac)] {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
                      let data = buffer.int16ChannelData?[0] else {
                    Task { @MainActor [weak self] in self?.failed() }
                    return
                }
                buffer.frameLength = AVAudioFrameCount(frames)
                for i in 0..<frames {
                    let value = i < samples.count ? samples[i] : 0
                    data[i] = value.isFinite ? Int16(max(-1, min(1, value)) * 32767) : 0
                }
                window.append(buffer)
            }
        }
    }

    @available(macOS 26, *)
    private func prepare(_ side: SpeakerSide, locale: Locale, vocabulary: [String], pause: TimeInterval) async throws {
        guard active, let window = windows[side] else { throw CancellationError() }
        let id = UUID()
        generation[side] = id
        let module = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                       reportingOptions: [.fastResults, .volatileResults], attributeOptions: [])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]),
              format.sampleRate == 16_000, format.channelCount == 1, format.commonFormat == .pcmFormatInt16
        else { throw SpeechCaptureFailure(message: "Separate speech inputs require 16 kHz mono support.") }

        let analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: .userInitiated, modelRetention: .whileInUse))
        if !vocabulary.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = vocabulary
            try await analyzer.setContext(context)
        }
        try await analyzer.prepareToAnalyze(in: format)
        guard active, generation[side] == id, !Task.isCancelled else { throw CancellationError() }
        // Three seconds of replay at 20ms per tick plus a short live margin.
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(175))
        try await analyzer.start(inputSequence: stream)
        guard active, generation[side] == id, !Task.isCancelled else {
            input.finish()
            await analyzer.cancelAndFinishNow()
            throw CancellationError()
        }
        let origin = window.attach { [weak self] buffer in
            if case .enqueued = input.yield(AnalyzerInput(buffer: buffer)) { return true }
            Task { @MainActor [weak self] in self?.recover(side, id: id) }
            return false
        }
        if side == .other {
            finalizeCaller = { [weak self] in
                Task { [weak self] in
                    guard self?.generation[side] == id else { return }
                    try? await analyzer.finalize(through: nil)
                }
            }
        }
        let reader = Task { [weak self] in
            var finalize: Task<Void, Never>?
            defer { finalize?.cancel() }
            do {
                for try await result in module.results {
                    guard !Task.isCancelled, let self, self.active, self.generation[side] == id else { return }
                    let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    if result.isFinal {
                        let end = result.range.end.seconds
                        if end.isFinite, end > 0 {
                            window.confirmed(through: origin + Int(end * 16_000))
                        }
                    }
                    self.receive(text, side: side, final: result.isFinal)
                    finalize?.cancel()
                    if !result.isFinal && !text.isEmpty {
                        // Finalize only this input. A long pause on the mic must not cut off the caller.
                        finalize = Task {
                            do { try await Task.sleep(for: .seconds(pause)) } catch { return }
                            try? await analyzer.finalize(through: nil)
                        }
                    }
                }
            } catch { /* Treat a thrown error and unexpected completion identically. */ }
            if !Task.isCancelled { self?.recover(side, id: id) }
        }
        cancel[side] = {
            reader.cancel()
            input.finish()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    // The input and result callbacks can both report the same fault. Ignore
    // late notifications from replaced analyzers, including after Stop.
    private func recover(_ side: SpeakerSide, id: UUID) {
        guard active, generation[side] == id, let resume else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let recent = (attempts[side] ?? []).filter { now - $0 < 15 }
        guard recent.count < 2 else { failed(); return }
        attempts[side] = recent + [now]
        generation[side] = nil
        windows[side]?.disconnect()
        if side == .other { finalizeCaller = nil; lastRequested = nil }
        cancel.removeValue(forKey:side)?()
        restarting[side] = Task { [weak self] in
            do {
                try await resume(side)
                guard let self, self.active, !Task.isCancelled else { return }
                self.restarting[side] = nil
                self.onRecovery(side)
            } catch {
                if !Task.isCancelled { self?.failed() }
            }
        }
    }

    private func failed() {
        guard active else { return }
        stop()
        onFailure()
    }

    private func receive(_ text: String, side: SpeakerSide, final: Bool) {
        if side == .other { lastCallerRevision = final ? nil : ProcessInfo.processInfo.systemUptime }
        if !order.contains(side) { order.append(side) }
        buffers[side, default: SpeechTranscriptBuffer()].update(text)
        if final {
            commit(side)
            buffers[side] = nil
            order.removeAll { $0 == side }
        }
        displayPending()
    }

    private func displayPending() {
        // Keep an interrupted question visible while the microphone catches up.
        for side in [SpeakerSide.other, .you] {
            if let text = buffers[side]?.pending, !text.isEmpty {
                guard displayed?.side != side || displayed?.text != text else { return }
                displayed = (text, side)
                onInterim(text, side)
                return
            }
        }
        displayed = nil
        onInterim("", .unknown)
    }

    private func commit(_ side: SpeakerSide) {
        guard let text = buffers[side]?.commit(), !text.isEmpty else { return }
        onCommit(text, side)
    }

    func commitInterim() {
        // Answer now should target the caller even during crosstalk.
        commit(.you)
        commit(.other)
        displayPending()
    }

    func stop() {
        guard active else { return }
        active = false
        finalizeCaller = nil
        generation.removeAll()
        resume = nil
        for task in restarting.values { task.cancel() }
        restarting.removeAll()
        for window in windows.values { window.disconnect(stop:true) }
        windows.removeAll()
        for action in cancel.values { action() }
        cancel.removeAll()
        for side in order { commit(side) }
        buffers = [:]
        order = []
        onInterim("", .unknown)
    }
}

