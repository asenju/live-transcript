import Foundation

public extension TranscriptSession {
    func speaker(for question: MeetingQuestion) -> SpeakerSide {
        SpeakerSide.from(source: segment(withID: question.segmentID)?.source)
    }
}

public enum QuestionQueue {
    /// Live questions from the other side take priority. A user's own question is opt-in.
    public static func ordered(in session: TranscriptSession, excluding: Set<UUID> = [], requested: Set<UUID> = []) -> [MeetingQuestion] {
        let open = session.questions.filter { !$0.resolved && !excluding.contains($0.id) }
        let speakers = Dictionary(open.map { ($0.id, session.speaker(for: $0)) }, uniquingKeysWith: { first, _ in first })
        return open.filter { speakers[$0.id] != .you || requested.contains($0.id) }.sorted {
            let left = speakers[$0.id] == .other, right = speakers[$1.id] == .other
            if left != right { return left }
            return $0.timestamp > $1.timestamp
        }
    }
}

public enum PrepSuggestions {
    public static func next(in prep: MeetingPrep, recentSegments: [Segment]) -> PrepItem? {
        let current = recentSegments.suffix(6).contains { $0.id == prep.matchedSegment }
        let unasked = prep.items.filter { $0.kind == .question && !$0.covered && $0.askedSegment == nil && $0.discussedSegment == nil }
        if current, let best = unasked.filter({ prep.relevant[$0.id] != nil }).max(by: {
            (prep.relevant[$0.id] ?? 0) < (prep.relevant[$1.id] ?? 0)
        }) { return best }
        return unasked.first
    }
}
