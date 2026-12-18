import Foundation

public enum SpeakerSide: Hashable {
    case you
    case other
    case mixed
    case unknown

    public var sourceLabel: String {
        switch self {
        case .you: return "You · microphone"
        case .other: return "Other side · Mac audio"
        case .mixed: return "Mixed audio"
        case .unknown: return "Unknown speaker"
        }
    }

    /// Compact label for exports and narrow views.
    public var shortLabel: String {
        switch self {
        case .you: return "You"
        case .other: return "Other side"
        case .mixed: return "Mixed audio"
        case .unknown: return "Unknown speaker"
        }
    }

    /// Parses current and older source labels without assigning voice identity.
    public static func from(source: String?) -> SpeakerSide {
        switch source?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "you · microphone", "microphone": return .you
        case "other side · mac audio", "playback": return .other
        case "mixed audio", "microphone + playback", "microphone + mac audio": return .mixed
        case "unknown speaker": return .unknown
        default: return .unknown
        }
    }
}

public struct SpeechTimedWordSource: Equatable {
    public let startUTF16: Int
    public let endUTF16: Int
    public let startTime: TimeInterval
    public let endTime: TimeInterval
    public let source: SpeakerSide

    public init(startUTF16: Int, endUTF16: Int, startTime: TimeInterval, endTime: TimeInterval, source: SpeakerSide) {
        self.startUTF16 = startUTF16
        self.endUTF16 = endUTF16
        self.startTime = startTime
        self.endTime = endTime
        self.source = source
    }
}

public struct SpeechSourceTextRun: Equatable {
    public let startUTF16: Int
    public let endUTF16: Int
    public let source: SpeakerSide

    public init(startUTF16: Int, endUTF16: Int, source: SpeakerSide) {
        self.startUTF16 = startUTF16
        self.endUTF16 = endUTF16
        self.source = source
    }
}

/// Splits only when both sides have a stable, consecutive word run.
public enum SpeechSourceTextSplitter {
    private struct WordRun {
        var words: [SpeechTimedWordSource]
        var source: SpeakerSide
        var isStableSide: Bool
        var stableDuration: TimeInterval
    }

    public static func stableRuns(for words: [SpeechTimedWordSource], textLengthUTF16: Int,
                                  minimumWords: Int = 2, minimumDuration: TimeInterval = 0.30) -> [SpeechSourceTextRun]? {
        let ordered = words.filter {
            $0.startUTF16 >= 0 && $0.endUTF16 > $0.startUTF16 &&
            $0.endUTF16 <= textLengthUTF16 && $0.startTime.isFinite && $0.endTime > $0.startTime
        }.sorted { $0.startUTF16 < $1.startUTF16 }
        guard !ordered.isEmpty else { return nil }

        var runs: [WordRun] = []
        for word in ordered {
            if runs.last?.source == word.source {
                runs[runs.count - 1].words.append(word)
            } else {
                runs.append(WordRun(words: [word], source: word.source, isStableSide: false, stableDuration: 0))
            }
        }
        for index in runs.indices {
            guard runs[index].source == .you || runs[index].source == .other else { continue }
            let duration = runs[index].words.reduce(0) { $0 + ($1.endTime - $1.startTime) }
            runs[index].stableDuration = duration
            runs[index].isStableSide = runs[index].words.count >= minimumWords && duration >= minimumDuration
        }

        // A short opposite-side blip between two stable words from the same
        // speaker is treated as uncertain timing noise, not a new turn.
        for index in runs.indices where !runs[index].isStableSide && (runs[index].source == .you || runs[index].source == .other) {
            let previous = runs[..<index].reversed().first(where: { $0.isStableSide })?.source
            let next = runs[(index + 1)...].first(where: { $0.isStableSide })?.source
            if previous == next, let previous {
                runs[index].source = previous
            } else {
                runs[index].source = .unknown
            }
        }

        let stableSides = Set(runs.filter(\.isStableSide).map(\.source))
        guard stableSides.contains(.you), stableSides.contains(.other) else { return nil }

        var merged: [WordRun] = []
        for run in runs {
            if merged.last?.source == run.source {
                merged[merged.count - 1].words.append(contentsOf: run.words)
            } else {
                merged.append(run)
            }
        }
        var cursor = 0
        var textRuns: [SpeechSourceTextRun] = []
        for index in merged.indices {
            let start = cursor
            let end = index + 1 < merged.count ? merged[index + 1].words[0].startUTF16 : textLengthUTF16
            guard end > start else { continue }
            textRuns.append(SpeechSourceTextRun(startUTF16: start, endUTF16: end, source: merged[index].source))
            cursor = end
        }
        guard cursor == textLengthUTF16, !textRuns.isEmpty else { return nil }
        return textRuns
    }
}

/// Request-relative input-source evidence sampled alongside each mixed audio block.
/// It contains only levels and frame positions, never audio samples.
public struct SpeechSourceTimeline {
    private struct Block {
        var start: Int
        var end: Int
        var microphoneRMS: Double
        var playbackRMS: Double
    }

    public let sampleRate: Double
    private let maxSamples: Int
    private var blocks: [Block] = []
    private var nextSample = 0
    private var firstSample = 0

    public init(sampleRate: Double = 16_000, maxDuration: TimeInterval = 60) {
        self.sampleRate = max(1, sampleRate)
        maxSamples = max(1, Int(maxDuration * max(1, sampleRate)))
    }

    public var duration: TimeInterval { Double(nextSample) / sampleRate }

    public mutating func append(sampleCount: Int, microphoneRMS: Double, playbackRMS: Double) {
        guard sampleCount > 0 else { return }
        let start = nextSample
        nextSample += sampleCount
        blocks.append(Block(start: start, end: nextSample,
                            microphoneRMS: finiteLevel(microphoneRMS),
                            playbackRMS: finiteLevel(playbackRMS)))
        let cutoff = max(firstSample, nextSample - maxSamples)
        while let first = blocks.first, first.end <= cutoff { blocks.removeFirst() }
        if let first = blocks.first, first.start < cutoff { blocks[0].start = cutoff }
        firstSample = cutoff
    }

    /// Partial speech can arrive with zero timestamps. For previews only, accept
    /// recent speech on a single input, allowing brief pauses between words.
    public var previewSource: SpeakerSide {
        let cutoff = nextSample - Int(1.6 * sampleRate)
        var mic = 0, playback = 0
        for block in blocks.reversed() {
            guard block.end > cutoff else { break }
            let samples = block.end - max(cutoff, block.start)
            if block.microphoneRMS >= 0.015 { mic += samples }
            if block.playbackRMS >= 0.015 { playback += samples }
        }
        if mic > 0 && playback > 0 { return .mixed }
        let threshold = max(1, Int(0.14 * sampleRate))
        if mic >= threshold { return .you }
        if playback >= threshold { return .other }
        return .unknown
    }

    /// Estimate a whole turn only when word timings are missing. Unlike a word
    /// interval, the range can include long silences. Keep overlaps visible.
    public func untimedSource(from start: TimeInterval, through end: TimeInterval) -> SpeakerSide {
        guard start.isFinite, end.isFinite, start >= 0, start < end, end <= duration else { return .unknown }
        let lower = Int(start * sampleRate), upper = Int(end * sampleRate)
        guard lower >= firstSample else { return .unknown }
        var mic = 0, playback = 0
        for block in blocks.reversed() {
            guard block.end > lower else { break }
            let size = max(0, min(upper, block.end) - max(lower, block.start))
            if block.microphoneRMS >= 0.015 { mic += size }
            if block.playbackRMS >= 0.015 { playback += size }
        }
        let minimum = max(1, Int(sampleRate * 0.22))
        guard max(mic, playback) >= minimum else { return .unknown }
        if min(mic, playback) > Int(sampleRate * 0.08) { return .mixed }
        return mic > playback ? .you : .other
    }

    /// Classifies only the requested recognition-segment interval.
    /// Mixed or weakly supported source evidence is never forced to one side.
    public func source(for startTime: TimeInterval, through endTime: TimeInterval) -> SpeakerSide {
        guard startTime.isFinite, endTime.isFinite, endTime > startTime else { return .unknown }
        let requestedStart = max(0, Int(startTime * sampleRate))
        let requestedEnd = max(requestedStart, Int(endTime * sampleRate))
        guard requestedEnd > requestedStart else { return .unknown }

        var micSamples = 0
        var playbackSamples = 0
        var mixedSamples = 0
        var coveredSamples = 0
        for block in blocks {
            let overlap = min(block.end, requestedEnd) - max(block.start, requestedStart)
            guard overlap > 0 else { continue }
            let micActive = block.microphoneRMS >= 0.015
            let playbackActive = block.playbackRMS >= 0.015
            if micActive && playbackActive {
                mixedSamples += overlap
            } else if micActive {
                micSamples += overlap
            } else if playbackActive {
                playbackSamples += overlap
            }
            if micActive || playbackActive { coveredSamples += overlap }
        }

        let requestedSamples = requestedEnd - requestedStart
        // A source needs broad coverage of the speech segment. Sparse or clipped
        // timeline evidence remains unknown instead of being inferred from mode.
        guard Double(coveredSamples) / Double(requestedSamples) >= 0.60 else { return .unknown }
        guard coveredSamples > 0 else { return .unknown }
        if Double(mixedSamples) / Double(coveredSamples) >= 0.10 { return .mixed }
        let microphoneShare = Double(micSamples) / Double(coveredSamples)
        let playbackShare = Double(playbackSamples) / Double(coveredSamples)
        if microphoneShare >= 0.80 { return .you }
        if playbackShare >= 0.80 { return .other }
        return .mixed
    }

    public mutating func reset() {
        blocks.removeAll(keepingCapacity: true)
        nextSample = 0
        firstSample = 0
    }

    private func finiteLevel(_ value: Double) -> Double {
        value.isFinite ? max(0, value) : 0
    }
}
