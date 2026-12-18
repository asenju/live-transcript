import Foundation

public struct BriefEvent: Equatable, Sendable {
    public let id: String
    public let title: String
    public let start: Date
    public let attendeeEmails: [String]
    public let sourceEventIDs: [String]

    public init(id: String, title: String, start: Date, attendeeEmails: [String], sourceEventIDs: [String]) {
        self.id = id; self.title = title; self.start = start
        self.attendeeEmails = attendeeEmails; self.sourceEventIDs = sourceEventIDs
    }
}

public struct BriefCandidate: Equatable, Sendable {
    public let sourceURL: URL
    public let siteURL: URL
    public let title: String
    public let meetingTitle: String?
    public let date: Date?
    public let calendarEventIDs: [String]
    public let attendeeEmails: [String]
    public internal(set) var manifestDigest: String?
    public internal(set) var scheduledMeeting: ScheduledMeeting?
    var reviewedCopy: URL?
    var requiresEventID = false

    public init(sourceURL: URL, siteURL: URL, title: String, meetingTitle: String?, date: Date?, calendarEventIDs: [String], attendeeEmails: [String]) {
        self.sourceURL = sourceURL; self.siteURL = siteURL; self.title = title
        self.meetingTitle = meetingTitle; self.date = date
        self.calendarEventIDs = calendarEventIDs; self.attendeeEmails = attendeeEmails
    }
}

public enum BriefMatch: Equatable, Sendable {
    case matched(BriefCandidate)
    case ambiguous([BriefCandidate])
    case missing
}

public enum BriefMatcher {

    public static func match(event: BriefEvent, candidates: [BriefCandidate], calendar: Calendar) -> BriefMatch {
        let eventIDs = Set(event.sourceEventIDs.map { $0.lowercased() })
        let exactID = candidates.filter { candidate in
            guard let date = candidate.date, calendar.isDate(date, inSameDayAs: event.start) else { return false }
            return !eventIDs.isDisjoint(with: candidate.calendarEventIDs.map { $0.lowercased() })
        }
        if !exactID.isEmpty { return result(exactID) }

        let sameDay = candidates.filter { candidate in
            guard let date = candidate.date else { return false }
            return calendar.isDate(date, inSameDayAs: event.start)
        }
        let title = normalized(event.title)
        let sameTitle = sameDay.filter { candidate in
            guard candidate.meetingTitle.map({ normalized($0) }) == title else { return false }
            guard candidate.manifestDigest != nil else { return true }
            return !title.isEmpty && !candidate.requiresEventID && candidate.date == event.start
        }
        if !sameTitle.isEmpty { return result(sameTitle) }

        let emails = Set(event.attendeeEmails.map(normalizedEmail).filter(isNonSelfAttendee))
        let sharedAttendees = sameDay.filter {
            $0.manifestDigest == nil && !emails.isDisjoint(with: $0.attendeeEmails.map(normalizedEmail).filter(isNonSelfAttendee))
        }
        return sharedAttendees.isEmpty ? .missing : result(sharedAttendees)
    }

    /// Parses only the brief's top-level metadata and calendar source citations.
    public static func parse(markdown: String, sourceURL: URL, relativePath: String) -> BriefCandidate? {
        let filename = URL(fileURLWithPath: relativePath).lastPathComponent
        if filename == "0_Index.md" || !filename.lowercased().hasSuffix(".md") { return nil }
        let lines = markdown.components(separatedBy: .newlines)
        let title = lines.first(where: { $0.hasPrefix("# ") }).map {
            String($0.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        } ?? URL(fileURLWithPath: relativePath).deletingPathExtension().lastPathComponent

        var meetingTitle: String?
        var date: Date?
        var eventIDs = Set<String>()
        var emails = Set<String>()
        for line in lines.prefix(while: { !$0.hasPrefix("## ") }) {
            if let match = line.firstMatch(#"^\*\*Meeting:\*\*\s*(.*?)\s*$"#) { meetingTitle = match[1] }
            if let match = line.firstMatch(#"^\*\*When:\*\*\s*(.*?)\s*$"#) { date = parsePacificDate(match[1]) }
            for citation in line.matches(#"\[source:\s*calendar\b[^\]]*\]"#, options: .caseInsensitive) {
                for id in citation.matches(#"\b(?:id|event):([A-Za-z0-9_-]+)"#) { eventIDs.insert(id.lowercased()) }
                for email in citation.matches(#"\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b"#, options: .caseInsensitive) { emails.insert(email.lowercased()) }
            }
            if line.range(of: #"^\*\*(Attendees|Attendee emails):\*\*"#, options: [.regularExpression, .caseInsensitive]) != nil {
                for email in line.matches(#"\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b"#, options: .caseInsensitive) { emails.insert(email.lowercased()) }
            }
        }
        let siteURL = sourceURL
        return BriefCandidate(sourceURL: sourceURL, siteURL: siteURL, title: title, meetingTitle: meetingTitle, date: date,
                              calendarEventIDs: eventIDs.sorted(), attendeeEmails: emails.sorted())
    }


    private static func result(_ matches: [BriefCandidate]) -> BriefMatch {
        matches.count == 1 ? .matched(matches[0]) : .ambiguous(matches)
    }

    static func normalized(_ value: String) -> String {
        value.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }
    private static func normalizedEmail(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    private static func isNonSelfAttendee(_ email: String) -> Bool {
        // EventKit already removed the current attendee from the event.
        return !email.isEmpty
    }

    private static func parsePacificDate(_ value: String) -> Date? {
        guard let datePart = value.firstMatch(#"([A-Za-z]+,\s+[A-Za-z]+\s+\d{1,2},\s+\d{4})"#)?[1],
              let timePart = value.firstMatch(#"\b(\d{1,2}:\d{2})"#)?[1],
              let ampm = value.firstMatch(#"\b\d{1,2}:\d{2}\s*([APap]\.?(?:[Mm])\.?)"#)?[1] else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "America/Los_Angeles")
        formatter.dateFormat = "EEEE, MMMM d, yyyy h:mm a"
        let normalizedAMPM = ampm.replacingOccurrences(of: ".", with: "").uppercased()
        return formatter.date(from: "\(datePart) \(timePart) \(normalizedAMPM)")
    }
}

private extension String {
    func matches(_ pattern: String, options: NSRegularExpression.Options = []) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let ns = self as NSString
        return regex.matches(in: self, range: NSRange(location: 0, length: ns.length)).map {
            let capture = $0.numberOfRanges > 1 ? $0.range(at: 1) : $0.range(at: 0)
            return ns.substring(with: capture)
        }
    }
    func firstMatch(_ pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: self, range: NSRange(location: 0, length: (self as NSString).length)) else { return nil }
        let ns = self as NSString
        return (0..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : ns.substring(with: match.range(at: $0)) }
    }
}
