import Foundation

/// Request data for "What should I say?": the last few minutes, your notes and prep.
public struct SayNextRequest: Encodable, Equatable, Sendable {
    public struct Line: Encodable, Equatable, Sendable { public var id: String; public var speaker: String; public var text: String }
    public struct Passage: Encodable, Equatable, Sendable {
        public var id: String; public var title: String; public var heading: String; public var text: String
    }
    public var mode = "say_next"
    public var context: [Line]
    public var notes: [NoteLine]
    public var prep: [Passage]
    /// Short ID to segment, for the lines sent.
    public private(set) var segmentIDs: [String: UUID] = [:]
    enum CodingKeys: String, CodingKey { case mode, context, notes, prep }

    /// Lines from the last `window` seconds of speech (at least four, at most `maximumLines`).
    public static func make(session: TranscriptSession, notes: String, prep: [MeetingNoteSource],
                            window: TimeInterval = 180, maximumLines: Int = 16) -> SayNextRequest {
        let segments = session.segments
        let latest = segments.last?.timestamp ?? Date()
        var start = max(0, segments.count - maximumLines)
        while start < segments.count - 4, latest.timeIntervalSince(segments[start].timestamp) > window { start += 1 }
        var request = SayNextRequest(context: [], notes: WriteUpNotes.lines(from: notes, limit: 40), prep: [])
        for index in start..<segments.count {
            let id = TranscriptExcerpt.shortID(index)
            request.context.append(Line(id: id, speaker: SpeakerSide.from(source: segments[index].source).shortLabel,
                                        text: String(segments[index].text.prefix(1_200))))
            request.segmentIDs[id] = segments[index].id
        }
        for source in prep where !source.isMeetingNotes && request.prep.count < 12 {
            request.prep.append(Passage(id: "p\(request.prep.count + 1)", title: String(source.title.prefix(200)),
                                        heading: String(source.heading.prefix(200)), text: String(source.text.prefix(800))))
        }
        return request
    }
}

public struct SayNextReply: Decodable, Sendable {
    public var text: String
    public var sourceIDs: [String]
    enum CodingKeys: String, CodingKey { case text, sourceIDs = "source_ids" }
    public init(text: String, sourceIDs: [String]) { self.text = text; self.sourceIDs = sourceIDs }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        sourceIDs = try c.decodeIfPresent([String].self, forKey: .sourceIDs) ?? []
    }
    public func suggestion(for request: SayNextRequest, at date: Date = Date()) -> SayNextSuggestion {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<UUID>()
        let lines = sourceIDs.compactMap { request.segmentIDs[$0] }.filter { seen.insert($0).inserted }
        return SayNextSuggestion(text: trimmed, segmentIDs: lines, usedNotes: sourceIDs.contains { !$0.hasPrefix("s") },
                                 createdAt: date, note: trimmed.isEmpty ? "Nothing useful to add right now." : nil)
    }
}

/// A reply you could say next, shown in the overlay.
public struct SayNextSuggestion: Equatable, Sendable {
    public var text: String
    public var segmentIDs: [UUID]
    public var usedNotes: Bool
    public var createdAt: Date
    public var note: String?
    public init(text: String, segmentIDs: [UUID] = [], usedNotes: Bool = false, createdAt: Date = Date(), note: String? = nil) {
        self.text = text; self.segmentIDs = segmentIDs; self.usedNotes = usedNotes; self.createdAt = createdAt; self.note = note
    }
}

/// The overlay's feed: newest first, filtered by the overlay switches.
public struct OverlayFeedEntry: Equatable, Sendable {
    public enum Kind: String, Sendable { case answer, lookup, followUp, sayNext }
    public var id: String
    public var kind: Kind
    public var date: Date
    /// You asked for it (a lookup cue, a shortcut, or What should I say?).
    public var requested: Bool
    public init(id: String, kind: Kind, date: Date, requested: Bool) {
        self.id = id; self.kind = kind; self.date = date; self.requested = requested
    }
}

public enum OverlayFeed {
    /// Without proactive suggestions the overlay shows only what you asked for. Quiet mode hides follow-ups.
    public static func arrange(_ entries: [OverlayFeedEntry], proactive: Bool, showLookups: Bool, showFollowUps: Bool,
                               quiet: Bool, limit: Int = 6) -> [OverlayFeedEntry] {
        let kept = entries.filter { entry in
            switch entry.kind {
            case .lookup: guard showLookups else { return false }
            case .followUp: guard showFollowUps && !quiet else { return false }
            case .answer, .sayNext: break
            }
            return proactive || entry.requested
        }
        return Array(kept.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }.prefix(max(1, limit)))
    }
}
