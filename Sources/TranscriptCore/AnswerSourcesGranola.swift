import Foundation

/// Public, read-only Granola API. The transport holds the user's temporary key.
/// The endpoint and path are fixed here, never supplied by a note or a cursor.
public enum GranolaImport {
    public enum Failure: Error, LocalizedError, Equatable {
        case unauthorized, unavailable, throttled, incomplete, tooLarge, transport
        public var errorDescription: String? {
            switch self {
            case .unauthorized: return "Granola rejected the key. Check your personal API key and workspace access."
            case .unavailable: return "Granola can’t share this meeting or its transcript. Check your plan and workspace permissions, or paste an exchange."
            case .throttled: return "Granola is limiting requests. Wait a minute and try again."
            case .incomplete: return "Granola returned an incomplete response. Nothing was imported. Retry or paste an exchange."
            case .tooLarge: return "The transcript exceeds the import limit. Nothing was imported. Paste a shorter exchange."
            case .transport: return "Couldn’t finish reading Granola. Nothing was imported. Try again or paste an exchange."
            }
        }

        public static func check(status: Int) throws {
            switch status {
            case 200: return
            case 401: throw unauthorized
            case 403, 404: throw unavailable
            case 413: throw tooLarge
            case 429: throw throttled
            default: throw transport
            }
        }
    }

    public struct Note: Decodable, Identifiable, Sendable {
        public let id: String
        public let title: String?
        public let created_at: String?
        public let updated_at: String?
        public let deleted_at: String?

        public func detailURL(includeTranscript: Bool) throws -> URL {
            guard GranolaImport.validID(id) else { throw Failure.incomplete }
            var url = URLComponents()
            url.scheme = "https"
            url.host = "public-api.granola.ai"
            url.path = "/v1/notes/" + id
            if includeTranscript { url.queryItems = [URLQueryItem(name: "include", value: "transcript")] }
            guard let result = url.url else { throw Failure.incomplete }
            return result
        }

        public var label: String {
            let name = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let day = created_at.map { String($0.prefix(10)) + " · " } ?? ""
            return day + (name.isEmpty ? "Untitled meeting" : String(name.prefix(128))) + " · " + id
        }
    }

    private struct NotePage: Decodable {
        let notes: [Note]
        let hasMore: Bool
        let cursor: String?
    }

    private struct TranscriptPage: Decodable {
        struct Speaker: Decodable {
            let name, source, diarization_label: String?
            var label: String {
                for name in [name, diarization_label].compactMap({ $0 }) {
                    if !name.isEmpty, name.count <= 60, !name.contains(":"),
                       name.rangeOfCharacter(from: .controlCharacters) == nil { return name }
                }
                switch source {
                case "microphone": return "Microphone"
                case "speaker": return "System audio"
                default: return "Unknown speaker"
                }
            }
        }
        struct Turn: Decodable {
            let speaker: Speaker?
            let text: String
            let start_time: String?
        }
        let transcript: [Turn]?
        let hasMore: Bool
        let cursor: String?
    }

    private struct Pages: Sendable {
        var cursor: String?
        var seen: Set<String> = []
        var finished = false

        mutating func advance(more: Bool, next: String?) throws {
            guard !finished else { throw Failure.incomplete }
            guard more else {
                guard next == nil else { throw Failure.incomplete }
                finished = true
                return
            }
            guard let next, !next.isEmpty, next.utf8.count <= 4096, !seen.contains(next) else {
                throw Failure.incomplete
            }
            guard seen.count < 99 else { throw Failure.tooLarge }
            seen.insert(next)
            cursor = next
        }

        func endpoint(noteID: String? = nil, createdAfter: Date? = nil) throws -> URL {
            guard !finished else { throw Failure.incomplete }
            var url = URLComponents()
            url.scheme = "https"
            url.host = "public-api.granola.ai"
            url.path = "/v1/notes"
            if let noteID {
                guard GranolaImport.validID(noteID) else { throw Failure.incomplete }
                url.path += "/\(noteID)/transcript"
            }
            url.queryItems = [URLQueryItem(name: "page_size", value: noteID == nil ? "30" : "100")]
            if let createdAfter {
                let stamp = ISO8601DateFormatter().string(from: createdAfter)
                url.queryItems?.append(URLQueryItem(name: "created_after", value: stamp))
            }
            if let cursor {
                url.queryItems?.append(URLQueryItem(name: "cursor", value: cursor))
                url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            }
            guard let result = url.url else { throw Failure.incomplete }
            return result
        }
    }

    private static func validID(_ id: String) -> Bool {
        id.utf8.count == 18 && id.range(of: #"^not_[a-zA-Z0-9]{14}$"#, options: .regularExpression) != nil
    }

    /// A user can request another page of metadata without requesting any transcript.
    public struct Picker: Sendable {
        private var pages = Pages()
        private let createdAfter: Date?
        public private(set) var notes: [Note] = []
        public var hasMore: Bool { !pages.finished }

        public init(createdAfter: Date? = nil) { self.createdAfter = createdAfter }
        public func nextURL() throws -> URL { try pages.endpoint(createdAfter: createdAfter) }

        public mutating func append(_ data: Data) throws {
            guard let page = try? JSONDecoder().decode(NotePage.self, from: data),
                  page.notes.allSatisfy({ validID($0.id) }) else { throw Failure.incomplete }
            try pages.advance(more: page.hasMore, next: page.cursor)
            var known = Set(notes.map(\.id))
            notes += page.notes.filter { $0.deleted_at == nil && known.insert($0.id).inserted }
        }
    }

    /// A failed page leaves the import unreviewable. A full page sequence only
    /// establishes that we have every available turn, not continuous audio.
    public struct Transcript: Sendable {
        private var pages = Pages()
        private var text = ""
        private var firstTime: String?
        private let note: Note
        public var hasMore: Bool { !pages.finished }
        public var pageNumber: Int { pages.seen.count + 1 }

        public init(note: Note) { self.note = note }
        public func nextURL() throws -> URL { try pages.endpoint(noteID: note.id) }

        /// The get-note response guarantees the whole transcript or HTTP 413.
        /// Never append an inline result to a partially downloaded transcript.
        public mutating func appendInline(_ data: Data) throws {
            struct Inline: Decodable {
                let id: String
                let transcript: [TranscriptPage.Turn]?
                let hasMore: Bool?
                let cursor: String?
            }
            guard pages.seen.isEmpty, let inline = try? JSONDecoder().decode(Inline.self, from: data),
                  inline.id == note.id, inline.hasMore != true, inline.cursor == nil else { throw Failure.incomplete }
            try accept(TranscriptPage(transcript: inline.transcript, hasMore: false, cursor: nil))
        }

        public mutating func append(_ data: Data) throws {
            guard let page = try? JSONDecoder().decode(TranscriptPage.self, from: data) else {
                throw Failure.incomplete
            }
            try accept(page)
        }

        private mutating func accept(_ page: TranscriptPage) throws {
            guard let turns = page.transcript else { throw Failure.unavailable }
            var section = ""
            for turn in turns {
                let content = turn.text.components(separatedBy: .newlines).joined(separator: " ")
                guard !content.trimmingCharacters(in: .whitespaces).isEmpty else { throw Failure.incomplete }
                section += "\(turn.speaker?.label ?? "Unknown speaker"): \(content)\n"
            }
            guard text.utf8.count + section.utf8.count <= 8 * 1024 * 1024 else { throw Failure.tooLarge }
            try pages.advance(more: page.hasMore, next: page.cursor)
            if text.isEmpty { firstTime = turns.first?.start_time }
            text += section
        }

        public func completeText() throws -> String {
            guard pages.finished else { throw Failure.incomplete }
            guard !text.isEmpty else { throw Failure.unavailable }
            return text
        }

        public var start: Date? { firstTime.flatMap(GranolaImport.timestamp) }

        public func suggestions() throws -> [PersonalAnswerDraft] {
            PersonalAnswerLibrary.extract(try completeText(), title: "Granola · " + note.label,
                                          source: .granolaConnected, date: start, partial: false)
        }
    }

    public static func timestamp(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions.insert(.withFractionalSeconds)
        return formatter.date(from: value)
    }
}
