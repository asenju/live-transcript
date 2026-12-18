import Foundation
import CryptoKit
import TranscriptCore

/// A refresh never runs on the speech callback. Replace a source as a unit,
/// so deletions, revoked access and new revisions cannot leave old claims active.
enum SourceRefresh {
    typealias Doc = ConnectedAnswers.Document

    static func rebuild(_ snapshot: ConnectedAnswers, records: [MeetingRecord],
                        now: Date = Date(), upcoming: [ScheduledMeeting] = []) async throws -> ConnectedAnswers {
        let settings = snapshot.settings
        var result = snapshot
        result.notices = []
        let since = Calendar.current.date(byAdding: .day, value: -90, to: now) ?? now
        var next = [Doc]()
        if settings.importedMeetings == true && settings.granola == nil {
            next += snapshot.documents.filter { $0.source == .granola && $0.updated >= since }
        }
        if settings.history {
            let cache = Dictionary(snapshot.documents.filter { $0.source == .savedMeeting }.map { ($0.origin, $0) },
                                   uniquingKeysWith: { a,_ in a })
            for record in records where !record.session.segments.isEmpty && record.updatedAt >= since {
                try Task.checkCancellation()
                if let doc = cache[record.id], doc.updated == record.updatedAt,
                   doc.extractionVersion == Doc.currentExtraction, doc.matchesAudience(of: record.event) {
                    next.append(doc)
                } else {
                    var doc = Doc.saved(record)
                    doc.extractionVersion = Doc.currentExtraction
                    next.append(doc)
                }
            }
        }
        // The lightweight branch poll has its own schedule, including during calls.
        if snapshot.watchesMain { next += snapshot.documents.filter { $0.source == .github } }
        if let folder = settings.repository, folder.isFileURL {
            do {
                let review = try GitHubAnswerSource.read(folder)
                next.append(Doc(identifier: "checkout", updated: now, source: .github, title: folder.lastPathComponent,
                                drafts: review.drafts))
                if review.reachedLimit { result.notices.append("GitHub scan reached its limit after \(review.scanned) files.") }
                if review.drafts.isEmpty { result.notices.append("No supported limits or routes found in this checkout.") }
            } catch { result.notices.append("Repository unavailable. Check the folder and its Git revision.") }
        }
        try Task.checkCancellation()
        if let folder = settings.notes {
            do {
                let notes = try KnowledgeFolder.read(folder)
                next.append(Doc(identifier: "notes", updated: now, source: .knowledge, title: folder.lastPathComponent,
                                drafts: notes.drafts))
                if notes.limited || notes.skipped > 0 {
                    result.notices.append("Read \(notes.files) notes, skipped \(notes.skipped)." + (notes.limited ? " Scan limit reached." : ""))
                }
                if notes.drafts.isEmpty { result.notices.append("No answers found. Try a folder with Markdown FAQs.") }
            } catch { result.notices.append("Reference notes unavailable. Check folder access.") }
        }
        try Task.checkCancellation()
        if settings.usesConnector {
            do {
                let batch = try await GranolaBackground.refresh(snapshot, since: since, now: now, upcoming: upcoming)
                next.removeAll { $0.source == .granola }
                result.settings.importedMeetings = nil
                result.granolaProgress = batch.progress
                next += batch.docs
                if !batch.progress.failed.isEmpty {
                    let n = batch.progress.failed.count
                    result.notices.insert("Granola couldn’t read \(n) full \(n == 1 ? "transcript" : "transcripts"). Will retry automatically.", at:0)
                }
            } catch {
                try Task.checkCancellation()
                var progress = snapshot.granolaProgress ?? .init(account:Data())
                progress.unavailable = true
                result.granolaProgress = progress
                next += snapshot.documents.filter { $0.source == .granolaConnected }
                let message: String
                switch error {
                case GranolaConnector.Failure.accountChanged, GranolaConnectorPages.Failure.account:
                    message = "Granola account or workspace changed. Switch back, or disconnect and reconnect to use the new one."
                case GranolaConnector.Failure.notInstalled:
                    message = "Install the ChatGPT or Codex desktop app on this Mac, then sign in and refresh."
                case GranolaConnector.Failure.access:
                    message = "Sign in to Codex and connect Granola with the same account, then choose Refresh now."
                default:
                    message = "Granola couldn’t sync through Codex. Live Transcript will retry in five minutes."
                }
                result.notices.insert(message + " Synced answers are hidden.", at: 0)
            }
        }
        if let connection = settings.granola {
            let cached = snapshot.documents.filter { $0.source == .granolaConnected && $0.extractionVersion == Doc.currentExtraction }
            let known = Dictionary(cached.map { ($0.identifier, $0.updated) }, uniquingKeysWith: { a,_ in a })
            do {
                let batch = try await GranolaSync.fetch(connection: connection, since: since, known: known)
                let changed = Set(batch.documents.map(\.id)).union(batch.failures.keys)
                next += cached.filter { batch.presentIDs.contains($0.identifier) && !changed.contains($0.identifier) }
                for doc in batch.documents {
                    try Task.checkCancellation()
                    next.append(.transcript(id: doc.id, updated: doc.updatedAt, date: doc.date,
                        source: .granolaConnected, title: doc.title, domains: doc.attendeeDomains,
                        eventID: doc.calendarEventID, text: doc.text))
                }
                if !batch.failures.isEmpty {
                    result.notices.append("Couldn’t read \(batch.failures.count) full transcripts. Will retry.")
                }
            } catch { result.notices.append("Granola unavailable. Check your connection and transcript access.") }
        }
        try Task.checkCancellation()
        // Keep IDs stable across unchanged scans, so comparisons can be reused.
        var ids = [Data: PersonalAnswerDraft]()
        for doc in snapshot.documents {
            for draft in doc.drafts { ids[identity(draft)] = draft }
        }
        for i in next.indices {
            next[i].drafts = next[i].drafts.map { ids[identity($0)] ?? $0 }
        }
        result.documents = next
        result.filterExcluded()
        result.lastSync = now
        return result
    }

    private static func identity(_ d: PersonalAnswerDraft) -> Data {
        var hash = SHA256()
        hash.update(data: ConnectedAnswers.digest(d))
        hash.update(data: Data([d.title,d.excerpt,String(describing: d.date),String(describing: d.lines)].joined(separator: "\u{0}").utf8))
        return Data(hash.finalize())
    }

}
