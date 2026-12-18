import Foundation
import Security
import TranscriptCore

/// The coordinator owns consent, the lookback window and each connection's
/// successful revisions. Never share that map across connection IDs or profiles.
enum GranolaSync {
    struct Document: Sendable {
        let id, title: String
        let date: Date
        let text: String
        let updatedAt: Date
        let attendeeDomains: [String]
        let calendarEventID: String?
    }

    struct Batch: Sendable {
        var documents = [Document]()
        var failures = [String: String]()
        var unchanged = 0
        var presentIDs = Set<String>()
    }

    enum Failure: Error, LocalizedError {
        case keychain
        var errorDescription: String? {
            "Can’t access this Granola connection in Keychain. Unlock your Mac or reconnect."
        }
    }

    private static func query(_ id: UUID) -> [String: Any] {
        let service = (Bundle.main.bundleIdentifier ?? "LiveTranscriptMac") + ".granola-sync"
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service, kSecAttrAccount as String: id.uuidString,
                kSecAttrSynchronizable as String: false]
    }

    /// Explicit opt-in only. A new connection gets its own item, even on reconnect.
    static func connect(key: String) throws -> UUID {
        let value = try GranolaSession.validated(key)
        let id = UUID()
        var item = query(id)
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrLabel as String] = "Granola meeting sync"
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Failure.keychain }
        return id
    }

    static func disconnect(connection: UUID) throws {
        try remove(connection: connection, delete: { SecItemDelete($0) })
    }

    static func remove(connection: UUID, delete: (CFDictionary) -> OSStatus) throws {
        let status = delete(query(connection) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain }
    }

    private static func session(for connection: UUID) throws -> GranolaSession {
        var lookup = query(connection)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let value = String(data: data, encoding: .utf8) else { throw Failure.keychain }
        return try GranolaSession(key: value)
    }

    static func fetch(connection: UUID, since: Date, known: [String: Date] = [:]) async throws -> Batch {
        try Task.checkCancellation()
        let source = try session(for: connection)
        defer { source.finish() }
        return try await withTaskCancellationHandler {
            var first = true
            return try await fetch(since: since, known: known) { url in
                // The provider's sustained limit is five requests per second.
                if !first { try await Task.sleep(for: .milliseconds(210)) }
                first = false
                return try await source.read(url)
            }
        } onCancel: { source.finish() }
    }

    /// Listing must finish before pruning the prior snapshot. Per-note failures
    /// are explicit and never advance a revision. No raw URLs or errors escape.
    static func fetch(since: Date, known: [String: Date],
                      read: (URL) async throws -> Data) async throws -> Batch {
        var picker = GranolaImport.Picker(createdAfter: since)
        do {
            while picker.hasMore {
                try Task.checkCancellation()
                try picker.append(try await read(picker.nextURL()))
            }
        } catch {
            try Task.checkCancellation()
            throw error as? GranolaImport.Failure ?? .transport
        }
        var result = Batch()
        var remainingBytes = 48 * 1024 * 1024
        var stop: String?
        for note in picker.notes {
            try Task.checkCancellation()
            guard let created = note.created_at.flatMap(GranolaImport.timestamp),
                  let updated = note.updated_at.flatMap(GranolaImport.timestamp) else {
                result.presentIDs.insert(note.id)
                result.failures[note.id] = "Missing creation or revision date."
                continue
            }
            guard created > since else { continue }
            result.presentIDs.insert(note.id)
            if known[note.id] == updated {
                result.unchanged += 1
                continue
            }
            if let stop { result.failures[note.id] = stop; continue }
            do {
                let document = try await download(note, created: created, updated: updated, read: read)
                guard document.text.utf8.count <= remainingBytes else {
                    stop = "Deferred until the next sync to limit memory use."
                    result.failures[note.id] = stop
                    continue
                }
                remainingBytes -= document.text.utf8.count
                result.documents.append(document)
            } catch {
                try Task.checkCancellation()
                let failure = error as? GranolaImport.Failure ?? .transport
                switch failure {
                case .unauthorized: throw failure
                case .throttled, .transport:
                    stop = failure.localizedDescription
                default: break
                }
                result.failures[note.id] = failure.localizedDescription
            }
        }
        try Task.checkCancellation()
        return result
    }

    private struct Detail: Decodable {
        struct Person: Decodable {
            let email: String?
            var domain: String? {
                guard let email, email.utf8.count <= 320, email.split(separator: "@").count == 2,
                      let domain = email.split(separator: "@").last?.lowercased(),
                      domain.range(of: #"^[a-z0-9-]+(?:\.[a-z0-9-]+)+$"#, options: .regularExpression) != nil
                else { return nil }
                return domain
            }
        }
        struct Event: Decodable { let calendar_event_id: String? }
        let id: String
        let updated_at: String
        let deleted_at: String?
        let owner: Person?
        let attendees: [Person]?
        let calendar_event: Event?

        var domains: [String] {
            guard let own = owner?.domain else { return [] }
            let excluded = [own, "gmail.com", "googlemail.com", "outlook.com", "hotmail.com",
                            "icloud.com", "yahoo.com", "proton.me", "protonmail.com", "me.com", "live.com"]
            return Set((attendees ?? []).compactMap(\.domain)).subtracting(excluded).sorted()
        }

        var eventID: String? {
            guard let value = calendar_event?.calendar_event_id, value.utf8.count <= 256,
                  value.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil else { return nil }
            return value
        }
    }

    private static func download(_ note: GranolaImport.Note, created: Date, updated: Date,
                                 read: (URL) async throws -> Data) async throws -> Document {
        var pages = GranolaImport.Transcript(note: note)
        let metadata: Data
        do {
            metadata = try await read(note.detailURL(includeTranscript: true))
        } catch GranolaImport.Failure.tooLarge {
            try Task.checkCancellation()
            let details = try await read(note.detailURL(includeTranscript: false))
            while pages.hasMore {
                try Task.checkCancellation()
                try pages.append(try await read(pages.nextURL()))
            }
            metadata = details
        }
        guard let detail = try? JSONDecoder().decode(Detail.self, from: metadata),
              detail.id == note.id, detail.deleted_at == nil,
              GranolaImport.timestamp(detail.updated_at) == updated else { throw GranolaImport.Failure.incomplete }
        if pages.hasMore { try pages.appendInline(metadata) }
        let title = note.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Document(id: note.id, title: title.isEmpty ? "Untitled meeting" : String(title.prefix(256)),
                        date: pages.start ?? created, text: try pages.completeText(), updatedAt: updated,
                        attendeeDomains: detail.domains, calendarEventID: detail.eventID)
    }
}
