import Foundation
import CryptoKit
import TranscriptCore

enum GranolaBackground {
    typealias Document = ConnectedAnswers.Document
    typealias Progress = ConnectedAnswers.SyncProgress
    typealias Failure = GranolaConnector.Failure
    struct Batch {
        var docs: [Document]
        var progress: Progress
    }
    private struct Account: Decodable {
        struct Workspace: Decodable { let id: String }
        let email: String
        let active_workspace: Workspace
        var digest: Data {
            Data(SHA256.hash(data:Data((email.lowercased() + "\u{0}" + active_workspace.id).utf8)))
        }
    }

    private static func currentAccount(_ read: (GranolaConnector.Read, [String:Any]) async throws -> String) async throws -> Account {
        let text = try await read(.account, [:])
        guard let account = try? JSONDecoder().decode(Account.self, from: Data(text.utf8)),
              account.email.contains("@"), !account.active_workspace.id.isEmpty else { throw Failure.access }
        return account
    }

    // The browser used to grant access can belong to a different user from
    // the desktop session. Check identity before enumerating a single note.
    static func verifiedAccount(email: String,
                                read: (GranolaConnector.Read, [String:Any]) async throws -> String) async throws -> Data {
        let expected = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let account = try await currentAccount(read)
        guard !expected.isEmpty, expected == account.email.lowercased() else { throw Failure.accountChanged }
        return account.digest
    }

    static func verify(email: String) async throws -> Data {
        let client = GranolaConnector()
        defer { client.close() }
        try client.start()
        return try await verifiedAccount(email: email, read: client.read)
    }

    static func refresh(_ snapshot: ConnectedAnswers, since: Date, now: Date,
                        upcoming: [ScheduledMeeting] = []) async throws -> Batch {
        let client = GranolaConnector()
        defer { client.close() }
        try client.start()
        return try await collect(snapshot, since: since, now: now, upcoming: upcoming, read: client.read)
    }

    // Require a complete inventory before pruning anything. The next pass
    // resumes from committed revisions, so recording can safely cancel a scan.
    static func collect(_ snapshot: ConnectedAnswers, since: Date, now: Date, limit: Int = 16,
                        upcoming: [ScheduledMeeting] = [],
                        read: (GranolaConnector.Read, [String:Any]) async throws -> String) async throws -> Batch {
        guard snapshot.hasGranolaBinding else { throw Failure.accountChanged }
        let account = try await currentAccount(read)
        let old = snapshot.granolaProgress
        if let old, !old.account.isEmpty, account.digest != old.account { throw Failure.accountChanged }
        let stamp = ISO8601DateFormatter()
        var args: [String:Any] = ["from_date":stamp.string(from:since), "to_date":stamp.string(from:now),
                                  "limit":60, "captured_by_me_only":true]
        var cursors = Set<String>(), items = [GranolaConnectorPages.Item]()
        var listed = Set<String>()
        while true {
            try Task.checkCancellation()
            let page = try GranolaConnectorPages.list(try await read(.list, args), email:account.email)
            for note in page.items {
                guard listed.insert(note.id).inserted else { throw Failure.response }
                if note.date < since || note.date > now { continue }
                // Don't turn rehearsals from this app into evidence on future calls.
                if note.title.lowercased().hasPrefix("live transcript test ") { continue }
                items.append(note)
            }
            guard let cursor = page.cursor else { break }
            guard cursors.count < 100, cursors.insert(cursor).inserted else { throw Failure.response }
            args = ["cursor":cursor]
        }

        let trusted = old?.account == account.digest
        let cache = Dictionary(snapshot.documents.filter { trusted && $0.source == .granolaConnected }
            .map { ($0.identifier,$0) }, uniquingKeysWith: { a,_ in a })
        let retry = Set(old?.failed ?? [])
        var docs = [Document]()
        var upgrades = [String:Document]()
        var changes = items.filter { note in
            if let doc = cache[note.id], doc.updated == note.updated, doc.domains == note.domains,
               doc.title == note.title, doc.eventID == note.eventID {
                // A legacy excerpt can omit a later correction. Re-read the
                // full conversation once through the normal bounded queue.
                if doc.extractionVersion != Document.currentExtraction {
                    upgrades[note.id] = doc
                    return true
                }
                docs.append(doc)
                return false
            }
            return true
        }
        // Use the same audience boundaries as live search. Calendar information
        // stays on the Mac and affects ordering only, never the network query.
        let priority = upcoming.filter { $0.end > now }.sorted { $0.start < $1.start }.prefix(8)
        var ranks = [String: Int]()
        if !priority.isEmpty {
            let owner = UUID()
            for note in changes {
                let metadata = Document(identifier: note.id, updated: note.updated, source: .granolaConnected,
                                        title: note.title, domains: note.domains, eventID: note.eventID, drafts: [])
                ranks[note.id] = priority.firstIndex {
                    metadata.applies(to: owner, title: $0.title, event: $0, project: nil)
                }
            }
        }
        changes.sort {
            if retry.contains($0.id) != retry.contains($1.id) { return !retry.contains($0.id) }
            let a = ranks[$0.id] ?? Int.max, b = ranks[$1.id] ?? Int.max
            return a != b ? a < b : $0.date > $1.date
        }
        var attempted = 0, failures = [String](), consecutiveFailures = 0
        for note in changes.prefix(limit) {
            try Task.checkCancellation()
            attempted += 1
            do {
                var transcript = GranolaConnectorPages.Transcript(id: note.id)
                while !transcript.finished {
                    try Task.checkCancellation()
                    let raw = try await read(.transcript, transcript.arguments)
                    try transcript.append(raw)
                }
                let text = try transcript.completeText()
                var doc = Document.transcript(id: note.id, updated: note.updated, date: note.date, source: .granolaConnected,
                                              title: note.title, domains: note.domains, eventID: note.eventID, text: text)
                // Speaker identity is not implied by note ownership. Only use
                // replies from the mic to a remote speaker, never the reverse.
                doc.drafts.removeAll { draft in
                    !draft.excerpt.hasPrefix("System audio: ") || !draft.excerpt.contains("\nMicrophone: ") ||
                    draft.excerpt.components(separatedBy:"\n").last?.hasPrefix("Microphone: ") != true
                }
                docs.append(doc)
                consecutiveFailures = 0
            } catch {
                try Task.checkCancellation()
                failures.append(note.id)
                consecutiveFailures += 1
                if consecutiveFailures >= 3 { break }
            }
        }
        let deferred = changes.dropFirst(attempted)
        failures += deferred.map(\.id).filter { retry.contains($0) }
        let pending = items.count - docs.count - failures.count
        // Keep only unchanged, same-audience entries while their recheck is
        // queued. A failed, deleted or edited recording never gets this fallback.
        docs += deferred.compactMap { retry.contains($0.id) ? nil : upgrades[$0.id] }
        // Workspace changes during a paginated download invalidate the entire batch.
        try Task.checkCancellation()
        guard try await currentAccount(read).digest == account.digest else { throw Failure.accountChanged }
        return Batch(docs: docs, progress: Progress(account:account.digest, completed:now, pending:pending, failed:failures))
    }
}
