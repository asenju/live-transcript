import Foundation

/// Groups consecutive lines from one side, so the transcript names the speaker once per turn.
public enum TranscriptTurns {
    /// Lines that start a turn: the first line, a change of speaker, or `interval` since the last labeled line.
    public static func starts(in segments: [Segment], interval: TimeInterval = 120) -> Set<UUID> {
        var starts: Set<UUID> = []
        var side: SpeakerSide?
        var labeled = Date.distantPast
        for segment in segments {
            let next = SpeakerSide.from(source: segment.source)
            guard next != side || segment.timestamp.timeIntervalSince(labeled) >= interval else { continue }
            starts.insert(segment.id)
            side = next
            labeled = segment.timestamp
        }
        return starts
    }
}
