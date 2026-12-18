import CryptoKit
import Darwin
import Foundation

extension ScheduledMeeting {
    // EventKit exposes the series UID and occurrence separately. Granola uses
    // the Google instance ID, including the original UTC start of moved calls.
    public static func googleSeries(_ external: String) -> String? {
        let uid = external.prefix { $0 != "/" }
        guard uid.hasSuffix("@google.com") else { return nil }
        let series = uid.dropLast("@google.com".count)
        guard series.count >= 8, series.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return String(series)
    }

    private func inviteKey(_ occurrenceID: String) -> Data {
        let guests = Set(attendeeEmails.map { $0.lowercased() }).sorted()
        let fields = [id, title, occurrenceID] + guests
        return Data(SHA256.hash(data: Data(fields.joined(separator: "\u{0}").utf8)))
    }

    public mutating func verifyPriorInvite(external: String, originalStart: Date, name: String, guests: [String]) {
        guard let series = Self.googleSeries(external), let current = sourceEventIDs.first,
              Self.googleSeries(current) == series, originalStart < start,
              !attendeeEmails.isEmpty, !name.isEmpty, QuestionSpans.normalized(name) == QuestionSpans.normalized(title),
              Set(guests.map { $0.lowercased() }) == Set(attendeeEmails.map { $0.lowercased() }) else { return }
        let timestamp = ISO8601DateFormatter().string(from: originalStart)
            .replacingOccurrences(of: "-", with: "").replacingOccurrences(of: ":", with: "")
        let key = inviteKey(series + "_" + timestamp)
        if priorInviteKeys == nil { priorInviteKeys = [] }
        priorInviteKeys?.insert(key)
    }

    fileprivate func verifiedPriorInvite(_ occurrenceID: String, named name: String) -> Bool {
        guard let keys = priorInviteKeys, QuestionSpans.normalized(name) == QuestionSpans.normalized(title) else { return false }
        return keys.contains(inviteKey(occurrenceID))
    }
}

/// This cache is replaceable. A source must still be connected and applicable to
/// the selected meeting. Raw transcripts and credentials don't belong in it.
public struct ConnectedAnswers: Codable, Sendable {
    public struct Settings: Codable, Equatable, Sendable {
        public var history = false
        public var importedMeetings: Bool?
        public var granola: UUID?
        public var granolaViaCodex: Bool?
        public var usesConnector: Bool { granolaViaCodex == true && granola == nil }

        public mutating func disconnectGranola() {
            granola = nil
            granolaViaCodex = nil
            importedMeetings = nil
        }
        public var repository: URL?
        public var notes: URL?
        public var automaticDaily: Bool?
        public var dailyNotes: URL?
        public var separateDailyFolder: Bool {
            guard let dailyNotes else { return true }
            guard automaticDaily != true else { return false }
            guard dailyNotes.isFileURL, dailyNotes.path != "/" else { return false }
            let path = dailyNotes.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            return [notes, repository].compactMap { $0 }.allSatisfy {
                let other = $0.resolvingSymlinksInPath().standardizedFileURL.pathComponents
                return !path.starts(with: other) && !other.starts(with: path)
            }
        }
        public var enabled: Bool {
            if dailyNotes != nil || automaticDaily == true { return true }
            return history || importedMeetings == true || granola != nil || usesConnector || repository != nil || notes != nil
        }
        public init() {}
    }
    public struct Document: Codable, Sendable {
        public let identifier: String
        public let updated: Date
        public let origin: UUID
        public let source: PersonalAnswerSource
        public let domains: [String]
        public let eventID: String?
        public let title: String
        public var extractionVersion: Int?
        public static let currentExtraction = 2
        // Store an audience comparison value, never the attendee list in this index.
        private var savedAudience: Data?
        private static func audience(_ event: ScheduledMeeting?) -> Data? {
            let emails = Set((event?.attendeeEmails ?? []).map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }.filter { !$0.isEmpty })
            guard !emails.isEmpty else { return nil }
            return Data(SHA256.hash(data: Data(emails.sorted().joined(separator: "\u{0}").utf8)))
        }
        public func matchesAudience(of event: ScheduledMeeting?) -> Bool {
            savedAudience == Self.audience(event)
        }
        public var drafts: [PersonalAnswerDraft]
        public init(identifier: String, updated: Date, source: PersonalAnswerSource, title: String,
                    domains: [String] = [], eventID: String? = nil, origin: UUID = UUID(),
                    drafts: [PersonalAnswerDraft]) {
            self.identifier = identifier; self.updated = updated; self.source = source
            self.title = title; self.domains = domains; self.eventID = eventID; self.origin = origin
            self.drafts = drafts.filter {
                $0.source == source && !$0.isOpen && $0.answer.count >= 8 &&
                PersonalAnswer.indexed($0, owner: origin, note: "") != nil
            }
        }

        public static func transcript(id: String, updated: Date, date: Date, source: PersonalAnswerSource,
                                      title: String, domains: [String], eventID: String?, text: String) -> Document {
            let drafts = PersonalAnswerLibrary.extract(text, title: title, source: source, date: date, partial: false)
            var doc = Document(identifier: id, updated: updated, source: source, title: title, domains: domains,
                               eventID: eventID, drafts: drafts)
            doc.extractionVersion = currentExtraction
            return doc
        }

        public static func saved(_ record: MeetingRecord) -> Document {
            let text = record.session.segments.map { line in
                let side = SpeakerSide.from(source: line.source)
                let name = side == .you ? "Microphone" : side == .other ? "System audio" : "Mixed audio"
                return name + ": " + line.text.replacingOccurrences(of: "\n", with: " ")
            }.joined(separator: "\n")
            let drafts = PersonalAnswerLibrary.extract(text, title: record.displayTitle, source: .savedMeeting,
                date: record.event?.start ?? record.session.segments.first?.timestamp, partial: false)
            // Never assume the remote participant's reply was the user's.
            var document = Document(identifier: record.id.uuidString, updated: record.updatedAt, source: .savedMeeting,
                            title: record.displayTitle, eventID: record.event?.id, origin: record.id,
                            drafts: drafts.filter { $0.excerpt.contains("\nMicrophone: ") &&
                                !$0.excerpt.hasPrefix("Microphone: ") && !$0.excerpt.contains("Mixed audio: ") })
            document.savedAudience = audience(record.event)
            return document
        }
        public func applies(to meeting: UUID, title: String, event: ScheduledMeeting?, project: String?) -> Bool {
            if source == .github || source == .knowledge { return true }
            guard origin != meeting else { return false }
            if source == .savedMeeting && !matchesAudience(of: event) { return false }
            let current = Set((event?.attendeeEmails ?? []).compactMap {
                $0.contains("@") ? $0.lowercased().split(separator: "@").last.map(String.init) : nil
            })
            if !domains.isEmpty {
                let candidates = Set(domains)
                return candidates.count == 1 && current == candidates
            }
            if let eventID, !eventID.isEmpty, let event, event.id == eventID || event.sourceEventIDs.contains(eventID) { return true }
            if source == .granolaConnected, let eventID, let event, event.verifiedPriorInvite(eventID, named: self.title) {
                return true
            }
            // A repeated title is not evidence of a shared audience when
            // Granola omitted attendees and this call has an external guest.
            if (source == .granolaConnected || source == .granola) && !current.isEmpty { return false }
            let key = QuestionSpans.normalized(self.title)
            // Free-form account labels and common words alone are not a tenant boundary.
            let generic: Set<String> = ["untitled","meeting","sync","test","weekly","monthly","review","call",
                "with","check","in","intro","standup","project","planning","team","update","daily","and","new"]
            let tokens = Set(key.split(separator: " ").map(String.init).filter { $0.count >= 3 }).subtracting(generic)
            guard !tokens.isEmpty, key.count >= 6 else { return false }
            if let project, key == QuestionSpans.normalized(project) { return true }
            return tokens.count >= 2 && key == QuestionSpans.normalized(title)
        }
    }
    public struct SyncProgress: Codable, Sendable {
        public let account: Data
        public var completed: Date?
        public var pending: Int
        public var failed: [String]
        public var unavailable = false
        public init(account: Data, completed: Date? = nil, pending: Int = 0, failed: [String] = []) {
            self.account = account
            self.completed = completed
            self.pending = pending
            self.failed = failed
        }
    }
    public var granolaProgress: SyncProgress?
    public var settings = Settings()
    public var documents = [Document]()
    public var lastSync: Date?
    public var notices = [String]()
    public var links = [[UUID]]()
    public var reviewDigest: Data?
    private var hidden = Set<Data>()
    public init() {}
    public var hasGranolaBinding: Bool {
        settings.usesConnector && granolaProgress?.account.count == SHA256.Digest.byteCount
    }

    /// Count verified imports separately from queued or unreadable transcripts.
    public var granolaCounts: (synced: Int, pending: Int, failed: Int, total: Int)? {
        guard hasGranolaBinding, let progress = granolaProgress, !progress.unavailable,
              progress.completed != nil else { return nil }
        let synced = documents.lazy.filter {
            $0.source == .granolaConnected && $0.extractionVersion == Document.currentExtraction
        }.count
        let failed = progress.failed.count
        return (synced, progress.pending, failed, synced + progress.pending + failed)
    }

    public var mainPending: Bool?
    public var mainCheckedAt: Date?
    public var mainStatus: String?

    public var watchesMain: Bool { settings.repository?.isFileURL == false }

    // Source refreshes can outlive a GitHub poll. Never restore its earlier snapshot.
    public mutating func retainMain(from latest: Self) {
        guard watchesMain, settings.repository == latest.settings.repository else { return }
        documents.removeAll { $0.source == .github }
        documents += latest.documents.filter { $0.source == .github }
        mainPending = latest.mainPending
        mainStatus = latest.mainStatus
        mainCheckedAt = latest.mainCheckedAt
        filterExcluded()
    }

    public var visibleDocuments: [Document] {
        let pending = mainPending == true && settings.repository?.isFileURL == false
        let documents = pending ? self.documents.filter { $0.source != .github } : self.documents
        guard settings.usesConnector && (!hasGranolaBinding || granolaProgress?.unavailable != false ||
                                         granolaProgress?.completed == nil) else { return documents }
        return documents.filter { $0.source != .granolaConnected }
    }

    public var count: Int { visibleDocuments.reduce(0) { $0 + $1.drafts.count } }

    public mutating func configure(_ new: Settings) {
        if new != settings {
            let switched = new.usesConnector != settings.usesConnector || new.granola != settings.granola
            if switched { granolaProgress = nil }
            if new.repository != settings.repository {
                mainCheckedAt = nil
                mainStatus = nil
                mainPending = new.repository?.isFileURL == false ? true : nil
            }
            documents.removeAll { doc in
                switch doc.source {
                case .granolaConnected: return switched || (new.granola == nil && !new.usesConnector)
                case .granola: return new.importedMeetings != true
                case .savedMeeting: return !new.history
                case .github: return new.repository == nil || new.repository != settings.repository
                case .knowledge: return new.notes == nil || new.notes != settings.notes
                default: return true
                }
            }
            links = []; reviewDigest = nil; lastSync = nil; notices = []
        }
        settings = new
    }

    public static func digest(_ draft: PersonalAnswerDraft) -> Data {
        Data(SHA256.hash(data: Data([draft.source.rawValue, draft.question, draft.answer].joined(separator: "\u{0}").utf8)))
    }
    public mutating func exclude(_ draft: PersonalAnswerDraft) {
        hidden.insert(Self.digest(draft))
        filterExcluded()
    }
    public mutating func filterExcluded() {
        guard !hidden.isEmpty else { return }
        for i in documents.indices { documents[i].drafts.removeAll { hidden.contains(Self.digest($0)) } }
    }

    /// Reconciliation is per audience, even when an offline comparison linked
    /// two differently phrased questions. No model can substitute new answer prose.
    public func rows(for id: UUID, title: String, event: ScheduledMeeting?, project: String?) -> [PersonalAnswer] {
        let eligible = visibleDocuments.filter { doc in
            if doc.source == .granolaConnected && granolaProgress?.unavailable == true { return false }
            if doc.source == .granolaConnected && settings.granolaViaCodex == true {
                guard settings.usesConnector, granolaProgress?.account.count == SHA256.Digest.byteCount,
                      granolaProgress?.completed != nil else { return false }
            }
            return doc.applies(to: id, title: title, event: event, project: project)
        }
        let pairs = eligible.flatMap { doc in
            doc.drafts.compactMap { draft -> (UUID, PersonalAnswerDraft)? in
                if [.granolaConnected, .granola, .savedMeeting].contains(draft.source),
                   LiveQuestions.isChatter(draft.question) { return nil }
                return (doc.origin, draft)
            }
        }
        var related = [UUID: [PersonalAnswerDraft]]()
        if !links.isEmpty {
            let lookup = Dictionary(pairs.map { ($0.1.id, $0.1) }, uniquingKeysWith: { a, _ in a })
            for link in links {
                let visible = link.compactMap { lookup[$0] }
                if visible.count > 1 { for d in visible { related[d.id] = visible } }
            }
        }
        let groups = Dictionary(grouping: pairs.map(\.1)) { QuestionSpans.normalized($0.question) }
        var rows = [PersonalAnswer]()
        var seen = Set<String>()
        for (owner, draft) in pairs {
            let key = QuestionSpans.normalized(draft.question)
            guard seen.insert(draft.id.uuidString + key).inserted else { continue }
            let group = groups[key] ?? []
            let linked = (related[draft.id] ?? []).filter { QuestionSpans.normalized($0.question) != key }
            let all = group + linked
            let sources = Set(all.map(\.title))
            let disagrees = all.contains { $0.answer != draft.answer }
            let info = disagrees ? "Different answers found. Check the sources before quoting." :
                sources.count > 1 ? "Same wording in \(sources.count) sources." :
                draft.source == .github ? (watchesMain ? "GitHub main. Confirm production settings." : "Local code only. Confirm production settings.") :
                draft.source == .knowledge ? "From your reference notes." : "Past reply. Confirm that it still applies."
            if let row = PersonalAnswer.indexed(draft, owner: owner, note: info) { rows.append(row) }
            // An alias participates only in checking; the excerpt still contains the original exchange.
            for var peer in linked {
                guard seen.insert(peer.id.uuidString + key).inserted else { continue }
                peer.question = draft.question
                if let row = PersonalAnswer.indexed(peer, owner: owner, note: info) { rows.append(row) }
            }
        }
        return rows
    }

    public static func read(_ file: URL) throws -> Self {
        guard FileManager.default.fileExists(atPath: file.path) else { return Self() }
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.size] as? NSNumber)?.intValue ?? .max <= 32_000_000 else { throw CocoaError(.fileReadCorruptFile) }
        var saved = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        // Keep the cached answers for a matching SHA, but verify access again on launch.
        if saved.settings.repository?.isFileURL == false { saved.mainPending = true; saved.mainStatus = nil }
        // A different account may have signed in since this file was saved.
        // Keep the revision cache, but require a fresh account check before lookup.
        if saved.settings.usesConnector {
            saved.granolaProgress?.unavailable = true
            // A failed first sync in an earlier version must not enroll a later login.
            if !saved.hasGranolaBinding {
                var settings = saved.settings
                settings.disconnectGranola()
                saved.configure(settings)
                saved.notices = ["Confirm your Granola email in Answer sources to resume syncing."]
            }
        }
        return saved
    }
    public func save(_ file: URL) throws {
        let data = try JSONEncoder().encode(self)
        guard data.count <= 32_000_000 else { throw CocoaError(.fileWriteOutOfSpace) }
        let dir = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temp = dir.appendingPathComponent(UUID().uuidString)
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { try? FileManager.default.removeItem(at: temp) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        guard Darwin.rename(temp.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
