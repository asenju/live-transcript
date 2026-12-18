import Foundation

public enum TranscriptExportFormat: String, CaseIterable, Identifiable, Sendable {
    case plainText = "txt", markdown = "md", srt, webVTT = "vtt", json
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .plainText: return "Plain text"
        case .markdown: return "Markdown"
        case .srt: return "Subtitles (SRT)"
        case .webVTT: return "WebVTT"
        case .json: return "JSON"
        }
    }
    public var fileExtension: String { rawValue }
}

public struct ExportSource: Codable, Equatable, Sendable {
    public var title: String
    public var url: String
    public init(title: String, url: String) { self.title = title; self.url = url }
}

public struct ExportAnswer: Codable, Equatable, Sendable {
    public var text: String
    public var sources: [ExportSource]
    public init(text: String, sources: [ExportSource]) { self.text = text; self.sources = sources }
}

/// Renders one meeting. Plain text matches the original export; the other formats add timing,
/// speakers, bookmarks and (optionally) markers, notes, questions and answers.
public struct TranscriptExport: Sendable {
    public var title: String
    public var meetingStart: Date?
    public var session: TranscriptSession
    public var notes: String
    public var answers: [UUID: ExportAnswer]
    public var includeNotesAndAnswers: Bool
    public var timeZone: TimeZone
    public var locale: Locale
    /// Included with notes and answers. `actionItems` is the merged list shown in the app.
    public var writeUp: MeetingWriteUp?
    public var actionItems: [ActionItem]
    public var lookups: [Lookup]

    public init(title: String, meetingStart: Date? = nil, session: TranscriptSession, notes: String = "",
                answers: [UUID: ExportAnswer] = [:], includeNotesAndAnswers: Bool = true,
                timeZone: TimeZone = .current, locale: Locale = .current,
                writeUp: MeetingWriteUp? = nil, actionItems: [ActionItem]? = nil, lookups: [Lookup] = []) {
        self.title = title; self.meetingStart = meetingStart; self.session = session; self.notes = notes
        self.answers = answers; self.includeNotesAndAnswers = includeNotesAndAnswers
        self.timeZone = timeZone; self.locale = locale
        self.writeUp = writeUp; self.actionItems = actionItems ?? writeUp?.actionItems ?? []
        self.lookups = lookups.filter { !$0.dismissed }
    }

    public func render(_ format: TranscriptExportFormat, exportedAt: Date = Date()) throws -> String {
        switch format {
        case .plainText: return session.plainText
        case .markdown: return markdown()
        case .srt: return subtitles(vtt: false)
        case .webVTT: return subtitles(vtt: true)
        case .json: return try json(exportedAt: exportedAt)
        }
    }

    /// Segments store when they were committed, not when speech began. Cue starts are estimated
    /// from word count (about 2.5 words a second) and never overlap the previous cue.
    public static func cueTimes(for segments: [Segment]) -> [(start: TimeInterval, end: TimeInterval)] {
        var absolute: [(start: Date, end: Date)] = []
        for segment in segments {
            let words = SpeechTranscriptBuffer.wordExpression.numberOfMatches(
                in: segment.text, range: NSRange(segment.text.startIndex..., in: segment.text))
            let duration = min(12, max(1, Double(words) / 2.5))
            var start = segment.timestamp.addingTimeInterval(-duration)
            if let previous = absolute.last?.end, start < previous { start = previous }
            let end = max(segment.timestamp, start.addingTimeInterval(duration / 2))
            absolute.append((start, end))
        }
        guard let origin = absolute.first?.start else { return [] }
        return absolute.map { ($0.start.timeIntervalSince(origin), $0.end.timeIntervalSince(origin)) }
    }

    static func timecode(_ seconds: TimeInterval, separator: Character) -> String {
        let milliseconds = max(0, Int((seconds * 1000).rounded()))
        let hours = milliseconds / 3_600_000, minutes = (milliseconds / 60_000) % 60
        let secs = (milliseconds / 1000) % 60, millis = milliseconds % 1000
        return String(format: "%02d:%02d:%02d", hours, minutes, secs) + String(separator) + String(format: "%03d", millis)
    }

    private func speaker(_ segment: Segment) -> SpeakerSide { SpeakerSide.from(source: segment.source) }

    private func cueText(_ text: String) -> String {
        text.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "-->", with: "->").trimmingCharacters(in: .whitespaces)
    }

    private func subtitles(vtt: Bool) -> String {
        let times = Self.cueTimes(for: session.segments)
        var lines: [String] = vtt ? ["WEBVTT", ""] : []
        for (index, segment) in session.segments.enumerated() {
            let side = speaker(segment)
            var text = cueText(segment.text)
            if vtt {
                text = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
                text = "<v \(side.shortLabel)>" + text
            } else if side != .unknown {
                text = side.shortLabel + ": " + text
            }
            let separator: Character = vtt ? "." : ","
            lines += ["\(index + 1)",
                      Self.timecode(times[index].start, separator: separator) + " --> " + Self.timecode(times[index].end, separator: separator),
                      text, ""]
        }
        return lines.joined(separator: "\n")
    }

    private func formatter(date: DateFormatter.Style, time: DateFormatter.Style) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale; formatter.timeZone = timeZone
        formatter.dateStyle = date; formatter.timeStyle = time
        return formatter
    }

    private func markdown() -> String {
        let time = formatter(date: .none, time: .medium)
        let heading = title.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        var lines = ["# " + (heading.isEmpty ? "Meeting" : heading)]
        if let date = meetingStart ?? session.segments.first?.timestamp {
            lines += ["", "*" + formatter(date: .full, time: .short).string(from: date) + "*"]
        }
        if includeNotesAndAnswers, let writeUp {
            lines += ["", "## Write-up", "", WriteUpMarkdown.render(writeUp, actionItems: actionItems, includeEmail: true, headingLevel: 3)
                .trimmingCharacters(in: .newlines)]
        }
        let moments = Dictionary(grouping: session.moments, by: \.segmentID)
        let bookmarked = session.bookmarkedSegmentIDs
        lines += ["", "## Transcript"]
        if session.segments.isEmpty { lines += ["", "_No speech was recorded._"] }
        for segment in session.segments {
            var label = [time.string(from: segment.timestamp), speaker(segment).shortLabel]
            if includeNotesAndAnswers { label += (moments[segment.id] ?? []).map(\.kind.title) }
            if bookmarked.contains(segment.id) { label.append("Bookmark") }
            lines += ["", "**" + label.joined(separator: " · ") + "**", segment.text]
        }
        let bookmarks = session.bookmarks.compactMap { mark in session.resolvedSegmentID(for: mark).flatMap { session.segment(withID: $0) } }
        if !bookmarks.isEmpty {
            lines += ["", "## Bookmarks", ""]
            lines += bookmarks.map { "- " + time.string(from: $0.timestamp) + " · " + excerpt($0.text) }
        }
        if includeNotesAndAnswers {
            if !session.questions.isEmpty {
                lines += ["", "## Questions and answers"]
                for question in session.questions {
                    var detail = [time.string(from: question.timestamp), session.speaker(for: question).shortLabel]
                    if question.resolved { detail.append("Answered in the meeting") }
                    lines += ["", "### " + question.text.replacingOccurrences(of: "\n", with: " "), "*" + detail.joined(separator: " · ") + "*"]
                    if let answer = answers[question.id] {
                        lines += ["", answer.text]
                        let links = answer.sources.map { "[\($0.title.replacingOccurrences(of: "]", with: ")"))](\($0.url))" }
                        if !links.isEmpty { lines += ["", "Sources: " + links.joined(separator: ", ")] }
                    }
                }
            }
            let found = lookups.filter { $0.status == .ready || $0.status == .localOnly }
            if !found.isEmpty {
                lines += ["", "## Lookups"]
                for lookup in found {
                    var detail = [lookup.kind.title, time.string(from: lookup.createdAt)]
                    if let verdict = lookup.verdict { detail.append(verdict.title) }
                    lines += ["", "### " + lookup.term.replacingOccurrences(of: "\n", with: " "), "*" + detail.joined(separator: " · ") + "*"]
                    if !lookup.summary.isEmpty { lines += ["", lookup.summary] }
                    if let reason = lookup.verdictReason { lines += ["", reason] }
                    if !lookup.facts.isEmpty { lines += [""] + lookup.facts.map { "- " + $0 } }
                    let links = lookup.sources.map { "[\($0.title.replacingOccurrences(of: "]", with: ")"))](\($0.url))" }
                    if !links.isEmpty { lines += ["", "Sources: " + links.joined(separator: ", ")] }
                    if !lookup.localMatches.isEmpty {
                        lines += [""] + lookup.localMatches.map { "- Earlier: " + $0.meetingTitle + " · " + excerpt($0.snippet) }
                    }
                }
            }
            let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedNotes.isEmpty { lines += ["", "## Notes", "", trimmedNotes] }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func excerpt(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        return flat.count > 140 ? String(flat.prefix(139)) + "…" : flat
    }

    private struct JSONDocument: Encodable {
        struct Item: Encodable {
            var id: UUID; var text: String; var source: String?; var speaker: String
            var timestamp: Date; var start: Double; var end: Double; var bookmarked: Bool
        }
        struct MomentItem: Encodable { var segmentID: UUID; var kind: String; var probability: Double }
        struct BookmarkItem: Encodable { var id: UUID; var segmentID: UUID?; var createdAt: Date }
        struct QuestionItem: Encodable {
            var id: UUID; var segmentID: UUID; var text: String; var category: String
            var timestamp: Date; var resolved: Bool; var answer: ExportAnswer?
        }
        var formatVersion = 1
        var title: String
        var meetingStart: Date?
        var exportedAt: Date
        var segments: [Item]
        var bookmarks: [BookmarkItem]
        var moments: [MomentItem]?
        var questions: [QuestionItem]?
        var notes: String?
        var writeUp: MeetingWriteUp?
        var actionItems: [ActionItem]?
        var lookups: [Lookup]?
    }

    private func json(exportedAt: Date) throws -> String {
        let times = Self.cueTimes(for: session.segments)
        let bookmarked = session.bookmarkedSegmentIDs
        let document = JSONDocument(
            title: title, meetingStart: meetingStart, exportedAt: exportedAt,
            segments: session.segments.enumerated().map { index, segment in
                .init(id: segment.id, text: segment.text, source: segment.source, speaker: speaker(segment).shortLabel,
                      timestamp: segment.timestamp, start: times[index].start, end: times[index].end,
                      bookmarked: bookmarked.contains(segment.id))
            },
            bookmarks: session.bookmarks.map { .init(id: $0.id, segmentID: session.resolvedSegmentID(for: $0), createdAt: $0.createdAt) },
            moments: includeNotesAndAnswers ? session.moments.map { .init(segmentID: $0.segmentID, kind: $0.kind.rawValue, probability: $0.probability) } : nil,
            questions: includeNotesAndAnswers ? session.questions.map {
                .init(id: $0.id, segmentID: $0.segmentID, text: $0.text, category: $0.category.rawValue,
                      timestamp: $0.timestamp, resolved: $0.resolved, answer: answers[$0.id])
            } : nil,
            notes: includeNotesAndAnswers ? notes : nil,
            writeUp: includeNotesAndAnswers ? writeUp : nil,
            actionItems: includeNotesAndAnswers && !actionItems.isEmpty ? actionItems : nil,
            lookups: includeNotesAndAnswers && !lookups.isEmpty ? lookups : nil)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(document), as: UTF8.self)
    }
}
