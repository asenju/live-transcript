import Foundation
import TranscriptCore

/// Codex's signed-in Granola connector uses XML fragments for the list and
/// character offsets for transcripts. Neither format is the public REST API.
enum GranolaConnectorPages {
    struct Item: Sendable {
        let id, title: String
        let date, updated: Date
        let domains: [String]
        let eventID: String?
    }

    struct Listing: Sendable {
        let items: [Item]
        let cursor: String?
    }

    enum Failure: LocalizedError {
        case account, listing, transcript, unavailable
        var errorDescription: String? {
            switch self {
            case .account: "The connected Granola account changed. Reconnect before syncing."
            case .listing: "Granola returned an incomplete meeting list. Previous imports were preserved."
            case .transcript: "A Granola transcript changed or a page was missing. Try again."
            case .unavailable: "Granola has no readable transcript for this meeting."
            }
        }
    }

    private static func validID(_ id: String) -> Bool {
        id.utf8.count == 18 && id.range(of: #"^not_[a-zA-Z0-9]{14}$"#, options: .regularExpression) != nil
    }

    static func list(_ raw: String, email: String) throws -> Listing {
        let expected = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard expected.split(separator: "@", omittingEmptySubsequences: false).count == 2,
              !expected.hasPrefix("@"), !expected.hasSuffix("@") else { throw Failure.account }
        // Do not admit XML declarations, DTDs, entities, or processing instructions.
        // The connector places a plain-text advisory and upcoming calendar events
        // between pagination and meetings_data. Ignore them, even on page one.
        guard raw.utf8.count <= 4 * 1024 * 1024, !raw.contains("<!"), !raw.contains("<?") else { throw Failure.listing }
        let xml = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard xml.hasPrefix("<pagination "), let end = xml.range(of: "/>"),
              let data = xml.range(of: "<meetings_data"), end.upperBound <= data.lowerBound,
              !xml[end.upperBound...].contains("<pagination") else { throw Failure.listing }
        let fragment = "<response>" + xml[..<end.upperBound] + xml[data.lowerBound...] + "</response>"
        let delegate = ListParser(expected: expected)
        let parser = XMLParser(data: Data(fragment.utf8))
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = delegate
        let parsed = parser.parse()
        if let error = delegate.failure { throw error }
        guard parsed, parser.parserError == nil, delegate.sawPagination,
              delegate.expectedCount == delegate.count, delegate.path.isEmpty else { throw Failure.listing }
        return Listing(items: delegate.items, cursor: delegate.cursor)
    }

    private final class ListParser: NSObject, XMLParserDelegate {
        let expected: String
        var failure: Failure?
        var path: [String] = []
        var sawPagination = false
        var cursor: String?
        var expectedCount: Int?
        var count = 0
        var items: [Item] = []
        private var defaultCapture: String?
        private var current: [String: String]?
        private var participants = ""
        private var omitted = false
        private var seen = Set<String>()
        private static let domain = try! NSRegularExpression(
            pattern: #"(?i)[a-z0-9._%+'-]+@([a-z0-9-]+(?:\.[a-z0-9-]+)+)(?=$|[),;\s>])"#)
        private static let generic: Set<String> = [
            "gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "icloud.com", "yahoo.com",
            "proton.me", "protonmail.com", "me.com", "live.com", "aol.com", "mac.com", "msn.com"
        ]

        init(expected: String) { self.expected = expected }

        private func domains() -> [String] {
            guard !omitted, let own = expected.split(separator: "@").last else { return [] }
            let text = participants as NSString
            let matches = Self.domain.matches(in: participants, range: NSRange(location: 0, length: text.length))
            let found = matches.map { text.substring(with: $0.range(at: 1)).lowercased() }
            return Set(found).subtracting(Self.generic).subtracting([String(own)]).sorted()
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes attrs: [String: String]) {
            path.append(name)
            guard path.count <= 12 else { failure = .listing; parser.abortParsing(); return }
            switch name {
            case "pagination":
                guard path == ["response", name], !sawPagination else { failure = .listing; break }
                sawPagination = true
                let next = attrs["next_cursor"] ?? ""
                switch (attrs["has_more"], attrs["completion_status"]) {
                case ("true", "more_available"):
                    guard !next.isEmpty, next.utf8.count <= 4096, !next.contains(where: \.isWhitespace) else {
                        failure = .listing; break
                    }
                    cursor = next
                case ("false", "complete"), ("false", "exhausted"):
                    if !next.isEmpty { failure = .listing }
                default: failure = .listing
                }
            case "meetings_data":
                guard path == ["response", name], expectedCount == nil, sawPagination,
                      let n = attrs["count"].flatMap(Int.init), (0...100).contains(n) else { failure = .listing; break }
                guard attrs["connected_user_email"]?.lowercased() == expected else { failure = .account; break }
                expectedCount = n
                let defaults = (attrs["omitted_meeting_defaults"] ?? "").split(whereSeparator: \.isWhitespace)
                let captures = defaults.filter { $0.hasPrefix("captured_by_me=") }
                guard captures.count < 2 else { failure = .listing; break }
                defaultCapture = captures.first.map { String($0.dropFirst("captured_by_me=".count)) }
            case "meeting":
                // Duplicate metadata follows the inventory and describes
                // aliases of meetings already listed, never additional rows.
                if path == ["response", "duplicate_recordings", name], attrs["other_ids"] != nil { return }
                guard path == ["response", "meetings_data", name] else { failure = .listing; break }
                count += 1
                participants = ""
                omitted = false
                current = attrs
            case "known_participants":
                if path == ["response", "meetings_data", "meeting", name], (attrs["omitted"] ?? "0") != "0" {
                    omitted = true
                }
            default: break
            }
            if failure != nil { parser.abortParsing() }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if path == ["response", "meetings_data", "meeting", "known_participants"] { participants += string }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard path.last == name else { failure = .listing; parser.abortParsing(); return }
            path.removeLast()
            guard name == "meeting", let row = current else { return }
            current = nil
            guard row["deleted_at"] == nil, row["is_upcoming"] != "true",
                  !["upcoming", "empty", "scheduled", "cancelled", "canceled", "deleted", "in_progress"]
                    .contains(row["status"] ?? "") else { return }
            // A schema drift must not turn an unknown capture into a complete
            // empty inventory, which would prune valid previously synced notes.
            switch row["captured_by_me"] ?? defaultCapture {
            case "true": break
            case "false": return
            default: failure = .listing; parser.abortParsing(); return
            }
            guard let id = row["id"], validID(id), seen.insert(id).inserted,
                  let date = (row["meeting_at"] ?? row["created_at"]).flatMap(GranolaImport.timestamp),
                  let updated = row["updated_at"].flatMap(GranolaImport.timestamp) else {
                failure = .listing; parser.abortParsing(); return
            }
            let title = row["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let event = row["calendar_event_id"].flatMap { value in
                value.range(of: #"^[A-Za-z0-9_.-]{1,256}$"#, options: .regularExpression) == nil ? nil : value
            }
            items.append(Item(id: id, title: title.isEmpty ? "Untitled meeting" : String(title.prefix(256)),
                              date: date, updated: updated, domains: domains(), eventID: event))
        }
    }

    struct Transcript: Sendable {
        private struct Page: Decodable {
            let id: String
            let transcript: String?
            let transcript_version: String?
            let include_timestamps: Bool?
            let offset, total_chars, next_offset: Int?
            let truncated, starts_mid_utterance, ends_mid_utterance: Bool?
        }

        private let id: String
        private var version: String?
        private var total: Int?
        private var offset = 0
        private var text = ""
        private var pages = 0
        private var midUtterance = false
        private var scalarOffsets = true
        private var utf16Offsets = true
        private(set) var finished = false

        init(id: String) { self.id = id }

        var arguments: [String: Any] {
            var args: [String: Any] = ["meeting_id": id, "include_timestamps": false, "max_chars": 60_000]
            if let version { args["transcript_version"] = version; args["offset"] = offset }
            return args
        }

        mutating func append(_ raw: String) throws {
            guard !finished, pages < 256, raw.utf8.count <= 1024 * 1024, validID(id),
                  let page = try? JSONDecoder().decode(Page.self, from: Data(raw.utf8)),
                  page.id == id else { throw Failure.transcript }
            guard let chunk = page.transcript, !chunk.isEmpty else { throw Failure.unavailable }
            guard page.include_timestamps == false, page.offset == offset,
                  let revision = page.transcript_version, !revision.isEmpty, revision.utf8.count <= 256,
                  !revision.contains(where: \.isWhitespace), version == nil || version == revision,
                  let size = page.total_chars, (1...8_388_608).contains(size), total == nil || total == size,
                  let truncated = page.truncated, truncated == (page.next_offset != nil),
                  (page.starts_mid_utterance ?? false) == midUtterance,
                  truncated || page.ends_mid_utterance != true,
                  text.utf8.count + chunk.utf8.count <= 8_388_608 else { throw Failure.transcript }
            let next = page.next_offset ?? size
            guard next > offset, next <= size, truncated == (next < size) else { throw Failure.transcript }
            // The connector offsets count characters, not transport bytes or
            // Swift grapheme clusters. A stream must keep one convention.
            let scalar = scalarOffsets && next - offset == chunk.unicodeScalars.count
            let utf16 = utf16Offsets && next - offset == chunk.utf16.count
            guard scalar || utf16 else { throw Failure.transcript }
            scalarOffsets = scalar
            utf16Offsets = utf16
            offset = next
            total = size
            version = revision
            pages += 1
            text += chunk
            midUtterance = page.ends_mid_utterance ?? false
            finished = !truncated
        }

        func completeText() throws -> String {
            guard finished, offset == total, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure.transcript
            }
            return text
        }
    }
}
