import AVFoundation
import CoreMedia
import Foundation
import OSLog

/// Resamples both inputs onto one 16 kHz clock for separate or mixed recognition.
/// Buffers are bounded and held only in memory.
final class SpeechAudioMixer: @unchecked Sendable {
    enum Input { case microphone, playback }
    private struct InputState {
        var converter: AVAudioConverter?
        var samples: [Float] = []
        var offset = 0
        var lastBuffer = Date.distantPast
        var level: Double = 0
        mutating func take(_ count: Int) -> [Float] {
            let available = min(count, samples.count - offset)
            let result = Array(samples[offset..<(offset + available)])
            offset += available
            if offset >= 8_000 { samples.removeFirst(offset); offset = 0 }
            return result
        }
    }
    private let queue = DispatchQueue(label: "org.livetranscript.mac.audio-mix")
    private let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    typealias SeparateInputs = @Sendable (_ microphone: [Float], _ playback: [Float], _ frames: Int) -> Void
    private var separateInputs: SeparateInputs?
    func setSeparateInputs(_ handler: SeparateInputs?) {
        queue.sync { separateInputs = handler }
    }
    private let onBuffer: @Sendable (AVAudioPCMBuffer, Double, Double) -> Void
    private let onLevels: @Sendable (Double, Double) -> Void
    private var microphone = InputState()
    private var playback = InputState()
    private var timer: DispatchSourceTimer?
    private var active = false
    private var tickCount = 0
    private let arrivalLock = NSLock()
    private var microphoneArrival = Date.distantPast
    private var playbackSignal: TimeInterval?
    private var playbackArrival: TimeInterval?
    private var playbackSound: TimeInterval?
    var playbackActivity: (buffer: TimeInterval?, sound: TimeInterval?) {
        arrivalLock.lock(); defer { arrivalLock.unlock() }
        return (playbackArrival, playbackSound)
    }
    var lastPlaybackSignal: TimeInterval? {
        arrivalLock.lock(); defer { arrivalLock.unlock() }
        return playbackSignal
    }

    /// When the last microphone buffer arrived, for the stalled-input watchdog. Safe from any thread.
    var lastMicrophoneBuffer: Date {
        arrivalLock.lock(); defer { arrivalLock.unlock() }
        return microphoneArrival
    }

    init(onBuffer: @escaping @Sendable (AVAudioPCMBuffer, Double, Double) -> Void,
         onLevels: @escaping @Sendable (Double, Double) -> Void) {
        self.onBuffer = onBuffer; self.onLevels = onLevels
    }
    func start() {
        queue.sync {
            arrivalLock.lock()
            playbackSignal = nil; playbackArrival = nil; playbackSound = nil
            arrivalLock.unlock()
            microphone = InputState(); playback = InputState(); active = true; tickCount = 0; micGain = 1
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(40), repeating: .milliseconds(20), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.mix() }
            self.timer = timer
            timer.resume()
        }
    }
    func stop() {
        queue.sync {
            active = false; timer?.cancel(); timer = nil; separateInputs = nil
            microphone = InputState(); playback = InputState()
        }
    }
    func appendMicrophone(_ buffer: AVAudioPCMBuffer) {
        arrivalLock.lock(); microphoneArrival = Date(); arrivalLock.unlock()
        // AVAudioEngine reuses its tap buffer after the callback returns.
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for index in source.indices {
            guard let src = source[index].mData, let dst = destination[index].mData else { return }
            memcpy(dst, src, Int(source[index].mDataByteSize))
        }
        queue.async { [weak self] in self?.receive(copy, input: .microphone) }
    }
    func appendPlayback(_ sample: CMSampleBuffer) {
        queue.async { [weak self] in
            guard let self, self.active,
                  let description = CMSampleBufferGetFormatDescription(sample) else { return }
            let format = AVAudioFormat(cmAudioFormatDescription: description)
            let count = CMSampleBufferGetNumSamples(sample)
            guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return }
            buffer.frameLength = AVAudioFrameCount(count)
            let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count), into: buffer.mutableAudioBufferList)
            guard status == noErr else {
                self.logOnce("Mac audio copy failed: \(status) format=\(format)")
                return
            }
            self.receive(buffer, input: .playback)
        }
    }
    private func receive(_ buffer: AVAudioPCMBuffer, input: Input) {
        guard active, buffer.frameLength > 0 else { return }
        switch input {
        case .microphone: _ = convert(buffer, state: &microphone)
        case .playback:
            guard convert(buffer, state: &playback) else { return }
            let now = ProcessInfo.processInfo.systemUptime
            arrivalLock.lock()
            playbackArrival = now
            // Quiet playback can prove the route works without moving the speech clock.
            if playback.level >= 0.001 { playbackSound = now }
            if playback.level >= 0.025 { playbackSignal = now }
            arrivalLock.unlock()
        }
    }
    private func convert(_ buffer: AVAudioPCMBuffer, state: inout InputState) -> Bool {
        if state.converter?.inputFormat != buffer.format { state.converter = AVAudioConverter(from: buffer.format, to: format) }
        guard let converter = state.converter,
              let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * 16_000 / buffer.format.sampleRate + 64)) else { return false }
        var delivered = false, error: NSError?
        converter.convert(to: converted, error: &error) { _, status in
            if delivered { status.pointee = .noDataNow; return nil }
            delivered = true; status.pointee = .haveData; return buffer
        }
        guard error == nil, converted.frameLength > 0, let data = converted.floatChannelData?[0] else {
            logOnce("Audio conversion produced nothing: error=\(String(describing: error)) from=\(buffer.format) frames=\(buffer.frameLength)")
            return false
        }
        let samples = Array(UnsafeBufferPointer(start: data, count: Int(converted.frameLength)))
        state.lastBuffer = Date()
        let energy = samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(samples.count)
        state.level = min(1, sqrt(energy) * 5)
        state.samples.append(contentsOf: samples)
        // A blocked consumer must not build an unbounded audio backlog.
        if state.samples.count - state.offset > 32_000 {
            state.samples = Array(state.samples.suffix(16_000)); state.offset = 0
        }
        return true
    }
    private var micGain: Float = 1
    private func mix() {
        // The 20 ms timer fires a little late, so audio slowly piles up. Past 60 ms of backlog, send it all
        // (up to 200 ms) in this tick. Otherwise latency grows and the 2-second cap drops whole seconds of speech.
        let backlog = max(microphone.samples.count - microphone.offset, playback.samples.count - playback.offset)
        let frames = backlog > 960 ? min(backlog, 3_200) : 320
        guard active else { return }
        let mic = microphone.take(frames), mac = playback.take(frames)
        if let separateInputs { separateInputs(mic, mac, frames) }
        else { outputMix(mic, mac, frames: frames) }
        tickCount += 1
        if tickCount % 500 == 0 {
            logger.info("Mixer levels mic=\(self.microphone.level, privacy: .public) mac=\(self.playback.level, privacy: .public) macQueued=\(self.playback.samples.count - self.playback.offset, privacy: .public)")
        }
        if tickCount % 5 == 0 {
            let now = Date()
            onLevels(now.timeIntervalSince(microphone.lastBuffer) < 0.5 ? microphone.level : 0,
                     now.timeIntervalSince(playback.lastBuffer) < 0.5 ? playback.level : 0)
        }
    }

    private func outputMix(_ mic: [Float], _ mac: [Float], frames: Int) {
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let data = output.floatChannelData?[0] else { return }
        output.frameLength = AVAudioFrameCount(frames)
        let micLevel = rms(mic, frameCount: frames)
        let playbackLevel = rms(mac, frameCount: frames)
        // Preserve the caller during interruptions without muting the microphone.
        // Keep unmodified input levels for speaker estimates and diagnostics.
        let target: Float = playbackLevel > 0.012 ? 0.3 : 1.0
        let gain = target < micGain ? target : min(1, micGain + 0.08)
        for index in 0..<frames {
            let mixGain = micGain + (gain - micGain) * Float(index + 1) / Float(frames)
            let value = (index < mic.count ? mic[index] * mixGain : 0) + (index < mac.count ? mac[index] : 0)
            data[index] = value.isFinite ? max(-1, min(1, value)) : 0
        }
        micGain = gain
        onBuffer(output, micLevel, playbackLevel)
    }

    private var logged: Set<String> = []
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "org.livetranscript.mac", category: "Mixer")
    /// Logs each distinct audio problem once per recording, so a failing path is visible without flooding the log.
    private func logOnce(_ message: String) {
        let key = String(message.prefix(40))
        guard !logged.contains(key) else { return }
        logged.insert(key)
        logger.error("\(message, privacy: .public)")
    }

    private func rms(_ samples: [Float], frameCount: Int) -> Double {
        guard !samples.isEmpty else { return 0 }
        let energy = samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, frameCount))
        return energy.isFinite ? sqrt(energy) : 0
    }
}
