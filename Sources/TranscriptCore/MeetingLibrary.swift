import Foundation

public struct ScheduledMeeting: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    public var calendarTitle: String
    public var attendeeEmails: [String]
    public var sourceEventIDs: [String]
    // Only an opaque comparison value for each matching occurrence, never its guest list.
    var priorInviteKeys: Set<Data>?
    public var meetingAppBundleIdentifier: String?
    public init(id: String, title: String, start: Date, end: Date, calendarTitle: String,
                attendeeEmails: [String] = [], sourceEventIDs: [String] = [], meetingAppBundleIdentifier: String? = nil) {
        self.id = id; self.title = title; self.start = start; self.end = end
        self.calendarTitle = calendarTitle; self.attendeeEmails = attendeeEmails; self.sourceEventIDs = sourceEventIDs
        self.meetingAppBundleIdentifier = meetingAppBundleIdentifier
    }
    public var briefEvent: BriefEvent {
        BriefEvent(id: id, title: title, start: start, attendeeEmails: attendeeEmails, sourceEventIDs: sourceEventIDs)
    }
    public static func stableID(calendarID: String, externalID: String, occurrence: Date?, recurring: Bool) -> String {
        let suffix = recurring ? occurrence.map { "|\(Int($0.timeIntervalSince1970))" } ?? "" : ""
        return calendarID + "|" + externalID + suffix
    }
    public static func suggested(in meetings: [Self], now: Date) -> Self? {
        let current = meetings.filter { $0.start <= now && $0.end > now }
        if current.count == 1 { return current[0] }
        guard current.isEmpty, let next = meetings.filter({ $0.start > now }).min(by: { $0.start < $1.start }),
              meetings.filter({ $0.start == next.start }).count == 1 else { return nil }
        return next
    }
}

public struct MeetingRecord: Codable, Identifiable, Sendable {
    public var id: UUID { session.id }
    public var title: String
    /// A name the user chose. Calendar refreshes never replace it. Absent in older files.
    public var customTitle: String?
    public var event: ScheduledMeeting?
    public var session: TranscriptSession
    public var prep: MeetingPrep
    public var notes: String
    public var answersData: Data?
    public var updatedAt: Date
    /// Added December 2026. Older files decode without them and nothing is written when empty.
    public var writeUp: MeetingWriteUp?
    public var lookups: [Lookup]?
    public var askHistory: [AskExchange]?
    /// Ticked commitments that the write-up does not cover, by segment ID.
    public var doneCommitments: [UUID]?
    public init(title: String = "Untitled meeting", event: ScheduledMeeting? = nil,
                session: TranscriptSession = TranscriptSession(), prep: MeetingPrep? = nil,
                notes: String = "", answersData: Data? = nil, updatedAt: Date = Date(), customTitle: String? = nil,
                writeUp: MeetingWriteUp? = nil, lookups: [Lookup]? = nil, askHistory: [AskExchange]? = nil,
                doneCommitments: [UUID]? = nil) {
        self.title = title; self.event = event; self.session = session
        self.prep = prep ?? MeetingPrep(sessionID: session.id)
        self.notes = notes; self.answersData = answersData; self.updatedAt = updatedAt
        self.customTitle = customTitle
        self.writeUp = writeUp; self.lookups = lookups; self.askHistory = askHistory; self.doneCommitments = doneCommitments
    }
    public var displayTitle: String { customTitle ?? title }
    public var hasContent: Bool { !session.segments.isEmpty || !notes.isEmpty || !prep.documents.isEmpty }
    public var summary: MeetingSummary {
        MeetingSummary(id: id, title: displayTitle, event: event, updatedAt: updatedAt, hasContent: hasContent)
    }
}

/// What the sidebar needs, without the transcript.
public struct MeetingSummary: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var event: ScheduledMeeting?
    public var updatedAt: Date
    public var hasContent: Bool
    public init(id: UUID, title: String, event: ScheduledMeeting?, updatedAt: Date, hasContent: Bool) {
        self.id = id; self.title = title; self.event = event; self.updatedAt = updatedAt; self.hasContent = hasContent
    }
    /// Equal for display: same text and the same minute.
    public func looksSame(as other: MeetingSummary) -> Bool {
        id == other.id && title == other.title && event == other.event && hasContent == other.hasContent &&
            Int(updatedAt.timeIntervalSince1970 / 60) == Int(other.updatedAt.timeIntervalSince1970 / 60)
    }
}

/// Each meeting is one atomic snapshot; legacy files remain untouched during migration.
public struct MeetingLibrary: Sendable {
    public let directory: URL
    public init(directory: URL) { self.directory = directory }
    public var trashDirectory: URL { directory.appendingPathComponent("Trash", isDirectory: true) }
    public func fileURL(for id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }
    /// Encodes and writes atomically (temporary file, then rename). Safe to call off the main thread.
    public func save(_ record: MeetingRecord) throws {
        guard record.prep.sessionID == record.id else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: fileURL(for: record.id), options: .atomic)
    }
    /// Moves a meeting into the Trash subfolder, where it is kept and never loaded.
    @discardableResult public func moveToTrash(_ id: UUID, at date: Date = Date()) throws -> URL {
        let source = fileURL(for: id)
        try FileManager.default.createDirectory(at: trashDirectory, withIntermediateDirectories: true)
        var destination = trashDirectory.appendingPathComponent(id.uuidString + ".json")
        if FileManager.default.fileExists(atPath: destination.path) {
            destination = trashDirectory.appendingPathComponent("\(id.uuidString)-\(Int(date.timeIntervalSince1970)).json")
        }
        try FileManager.default.moveItem(at: source, to: destination)
        return destination
    }
    public func load() throws -> (records: [MeetingRecord], unreadable: Int) {
        guard FileManager.default.fileExists(atPath: directory.path) else { return ([], 0) }
        var records: [MeetingRecord] = [], unreadable = 0
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
            do {
                let record = try JSONDecoder().decode(MeetingRecord.self, from: Data(contentsOf: file))
                guard record.id.uuidString == file.deletingPathExtension().lastPathComponent, record.prep.sessionID == record.id else {
                    unreadable += 1; continue
                }
                records.append(record)
            } catch { unreadable += 1 }
        }
        return (records.sorted { $0.updatedAt > $1.updatedAt }, unreadable)
    }
}
