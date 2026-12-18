import XCTest
@testable import TranscriptCore

final class SpeechSourceTimelineTests: XCTestCase {
    func testTurnEstimateToleratesSilenceButDoesNotGuessThroughCrosstalk() {
        var timeline = SpeechSourceTimeline(sampleRate: 100)
        timeline.append(sampleCount: 50, microphoneRMS: 0, playbackRMS: 0.2)
        timeline.append(sampleCount: 100, microphoneRMS: 0, playbackRMS: 0)
        timeline.append(sampleCount: 50, microphoneRMS: 0.2, playbackRMS: 0)
        XCTAssertEqual(timeline.untimedSource(from: 0, through: 1.5), .other)
        XCTAssertEqual(timeline.untimedSource(from: 1.5, through: 2), .you)
        XCTAssertEqual(timeline.untimedSource(from: 0, through: 2), .mixed)
        XCTAssertEqual(timeline.untimedSource(from: 1, through: 1.55), .unknown)
        XCTAssertEqual(timeline.untimedSource(from: 1, through: 3), .unknown)
    }
    func testUntimedPreviewRequiresRecentActivityOnOneChannel() {
        var timeline = SpeechSourceTimeline(sampleRate: 100)
        timeline.append(sampleCount: 6, microphoneRMS: 0, playbackRMS: 0.1)
        XCTAssertEqual(timeline.previewSource, .unknown)
        timeline.append(sampleCount: 25, microphoneRMS: 0, playbackRMS: 0.1)
        timeline.append(sampleCount: 70, microphoneRMS: 0, playbackRMS: 0)
        XCTAssertEqual(timeline.previewSource, .other)
        XCTAssertEqual(timeline.source(for: 0, through: 1), .unknown)
        timeline.append(sampleCount: 30, microphoneRMS: 0.1, playbackRMS: 0)
        XCTAssertEqual(timeline.previewSource, .mixed)
        timeline.append(sampleCount: 65, microphoneRMS: 0, playbackRMS: 0)
        XCTAssertEqual(timeline.previewSource, .you)
        timeline.append(sampleCount: 160, microphoneRMS: 0, playbackRMS: 0)
        XCTAssertEqual(timeline.previewSource, .unknown)
    }

    func testDominantInputLabelsWithoutClaimingVoiceIdentity() {
        var timeline = SpeechSourceTimeline(sampleRate: 100)
        timeline.append(sampleCount: 100, microphoneRMS: 0.20, playbackRMS: 0)
        XCTAssertEqual(timeline.source(for: 0, through: 1), .you)

        timeline.reset()
        timeline.append(sampleCount: 100, microphoneRMS: 0, playbackRMS: 0.25)
        XCTAssertEqual(timeline.source(for: 0, through: 1), .other)
        XCTAssertEqual(SpeakerSide.you.sourceLabel, "You · microphone")
        XCTAssertEqual(SpeakerSide.other.sourceLabel, "Other side · Mac audio")
    }

    func testOverlapAndChangingSourcesRemainMixed() {
        var timeline = SpeechSourceTimeline(sampleRate: 100)
        timeline.append(sampleCount: 40, microphoneRMS: 0.20, playbackRMS: 0)
        timeline.append(sampleCount: 20, microphoneRMS: 0.20, playbackRMS: 0.18)
        timeline.append(sampleCount: 40, microphoneRMS: 0, playbackRMS: 0.20)
        XCTAssertEqual(timeline.source(for: 0, through: 1), .mixed)

        timeline.reset()
        timeline.append(sampleCount: 50, microphoneRMS: 0.20, playbackRMS: 0)
        timeline.append(sampleCount: 50, microphoneRMS: 0, playbackRMS: 0.20)
        XCTAssertEqual(timeline.source(for: 0, through: 1), .mixed)
    }

    func testInsufficientAndClippedEvidenceStayUnknown() {
        var timeline = SpeechSourceTimeline(sampleRate: 100)
        timeline.append(sampleCount: 30, microphoneRMS: 0.20, playbackRMS: 0)
        XCTAssertEqual(timeline.source(for: 0, through: 1), .unknown)

        timeline.reset()
        timeline.append(sampleCount: 100, microphoneRMS: 0, playbackRMS: 0)
        XCTAssertEqual(timeline.source(for: 0, through: 1), .unknown)
    }

    func testSourceParsingSupportsCurrentAndLegacyLabels() {
        XCTAssertEqual(SpeakerSide.from(source: "You · microphone"), .you)
        XCTAssertEqual(SpeakerSide.from(source: "Other side · Mac audio"), .other)
        XCTAssertEqual(SpeakerSide.from(source: "Microphone + playback"), .mixed)
        XCTAssertEqual(SpeakerSide.from(source: "Playback"), .other)
        XCTAssertEqual(SpeakerSide.from(source: nil), .unknown)
    }

    func testTimelineKeepsOnlyBoundedRecentEvidenceAndResetClearsClock() {
        var timeline = SpeechSourceTimeline(sampleRate: 10, maxDuration: 2)
        timeline.append(sampleCount: 20, microphoneRMS: 0, playbackRMS: 0.2)
        timeline.append(sampleCount: 10, microphoneRMS: 0.2, playbackRMS: 0)
        XCTAssertEqual(timeline.duration, 3)
        XCTAssertEqual(timeline.source(for: 0, through: 1), .unknown)
        XCTAssertEqual(timeline.source(for: 2, through: 3), .you)
        timeline.reset()
        XCTAssertEqual(timeline.duration, 0)
    }

    func testStableSequentialTurnsSplitWithoutLosingWhitespaceOrPunctuation() {
        let text = "I can start, then you take over."
        let words = timedWords(in: text, sources: [.you, .you, .you, .you, .other, .other, .other])
        let runs = try! XCTUnwrap(SpeechSourceTextSplitter.stableRuns(for: words, textLengthUTF16: (text as NSString).length))
        let nsText = text as NSString
        let fragments = runs.map { nsText.substring(with: NSRange(location: $0.startUTF16, length: $0.endUTF16 - $0.startUTF16)) }
        XCTAssertEqual(fragments, ["I can start, then ", "you take over."])
        XCTAssertEqual(runs.map(\.source), [.you, .other])
        XCTAssertEqual(fragments.joined(), text)
    }

    func testSingleWordSourceBlipDoesNotCreateAFalseTurn() {
        let text = "I can start now today."
        let words = timedWords(in: text, sources: [.you, .you, .other, .you, .you])
        XCTAssertNil(SpeechSourceTextSplitter.stableRuns(for: words, textLengthUTF16: (text as NSString).length))
    }

    func testUncertainOverlapStaysItsOwnLabelBetweenStableTurns() {
        let text = "I can, and you respond."
        let words = timedWords(in: text, sources: [.you, .you, .mixed, .other, .other])
        let runs = try! XCTUnwrap(SpeechSourceTextSplitter.stableRuns(for: words, textLengthUTF16: (text as NSString).length))
        XCTAssertEqual(runs.map(\.source), [.you, .mixed, .other])
        let nsText = text as NSString
        let fragments = runs.map { nsText.substring(with: NSRange(location: $0.startUTF16, length: $0.endUTF16 - $0.startUTF16)) }
        XCTAssertEqual(fragments.joined(), text)
        XCTAssertEqual(fragments[1], "and ")
    }

    func testShortSideRunsDoNotTriggerSplit() {
        let text = "I can start then you take over."
        let words = timedWords(in: text, sources: [.you, .you, .you, .you, .other, .other, .other], durations: [0.07, 0.07, 0.07, 0.07, 0.2, 0.2, 0.2])
        XCTAssertNil(SpeechSourceTextSplitter.stableRuns(for: words, textLengthUTF16: (text as NSString).length))
    }

    private func timedWords(in text: String, sources: [SpeakerSide], durations: [Double]? = nil) -> [SpeechTimedWordSource] {
        let expression = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+(?:['’][\p{L}\p{N}]+)*"#)
        let matches = expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
        XCTAssertEqual(matches.count, sources.count)
        var time = 0.0
        return zip(matches, sources).enumerated().map { index, pair in
            let (match, source) = pair
            let duration = durations?[index] ?? 0.16
            let word = SpeechTimedWordSource(startUTF16: match.range.location,
                                             endUTF16: match.range.location + match.range.length,
                                             startTime: time, endTime: time + duration, source: source)
            time += duration + 0.02
            return word
        }
    }
}
