import CryptoKit
import Foundation

/// Only the calendar coverage file says which numbered briefs are still active.
public enum DailyMeetingBriefs {
    private struct Manifest: Decodable {
        let schema_version: Int
        var events: [Event]
    }

    private struct Event: Decodable {
        let disposition, event_status, event_id, title, start, end, brief: String?
        var brief_sha256: String?
        var exclusion_reason: String?
    }

    public static var pacific: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }

    public static func candidates(on date: Date, root: URL, allowLegacy: Bool = false,
                                  cacheDirectory: URL? = nil) throws -> [BriefCandidate] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = pacific.timeZone
        formatter.dateFormat = "MMMM d"
        let day = formatter.string(from: date)
        let folder = root.resolvingSymlinksInPath().appendingPathComponent(day)
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path), folder.resolvingSymlinksInPath().path == folder.path else { return [] }
        let manifestURL = folder.appendingPathComponent("_sources/calendar-coverage.json")
        guard fm.fileExists(atPath: manifestURL.path) else {
            guard allowLegacy else { return [] }
            return try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey]).compactMap { entry in
                // Directory enumeration may add /private to a /var URL. Retain the checked parent.
                let file = folder.appendingPathComponent(entry.lastPathComponent)
                guard file.pathExtension == "md", let data = try? read(file, limit: 200_000),
                      let text = String(data: data, encoding: .utf8) else { return nil }
                return BriefMatcher.parse(markdown: text, sourceURL: file, relativePath: day + "/" + file.lastPathComponent)
            }
        }
        // Never fall back to the folder scan when a manifest is stale, malformed or empty.
        let active = try read(manifestURL, limit: 2_000_000)
        var manifest = try JSONDecoder().decode(Manifest.self, from: active)
        if manifest.schema_version == 1, manifest.events.contains(where: { $0.disposition == "brief" && $0.brief_sha256 == "" }) {
            formatter.dateFormat = "yyyy-MM-dd"
            let reviews = folder.deletingLastPathComponent().appendingPathComponent(".agent/prepublish-reviews")
            manifest = recoverUnchangedRows(manifest, data: active, reviews: reviews, day: formatter.string(from: date))
        }
        guard manifest.schema_version == 1 else { return [] }
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions.insert(.withFractionalSeconds)
        func parseTime(_ raw: String) -> Date? { fractional.date(from: raw) ?? iso.date(from: raw) }
        let events = manifest.events.compactMap { event -> (Event, Date)? in
            guard let raw = event.start, let start = parseTime(raw),
                  pacific.isDate(start, inSameDayAs: date) else { return nil }
            return (event, start)
        }
        var results: [BriefCandidate] = []
        for (event, start) in events {
            guard event.disposition == "brief", event.event_status == "confirmed",
                  let path = event.brief, let expected = event.brief_sha256,
                  let name = path.split(separator: "/").last.map(String.init), path == day + "/" + name,
                  name.range(of: #"^[1-9][0-9]*_[^/]+\.md$"#, options: .regularExpression) != nil else { continue }
            let file = folder.appendingPathComponent(name)
            let cache = copyURL(file, in: cacheDirectory)
            guard let data = matchingBytes(file, hash: expected.lowercased(), cached: cache),
                  let text = String(data: data, encoding: .utf8),
                  let parsed = BriefMatcher.parse(markdown: text, sourceURL: file, relativePath: path) else { continue }
            var ids = [event.event_id].compactMap { $0 }.filter { !$0.isEmpty }
            // Explicit duplicate invitations share the one reviewed brief. A
            // title collision or a generic excluded event never qualifies.
            let copies = events.filter { other, time in
                time == start && other.title == event.title && other.end == event.end &&
                other.event_status == "confirmed" && other.disposition == "excluded" &&
                other.exclusion_reason?.localizedCaseInsensitiveContains("calendar copy of the same") == true
            }.compactMap { $0.0.event_id }.filter { !$0.isEmpty }
            if !ids.isEmpty { ids += copies }
            var candidate = BriefCandidate(sourceURL: file, siteURL: parsed.siteURL, title: parsed.title,
                meetingTitle: event.title, date: start, calendarEventIDs: ids, attendeeEmails: [])
            candidate.manifestDigest = expected.lowercased()
            candidate.reviewedCopy = cache
            if let cache, let scheduledEnd = event.end.flatMap(parseTime), scheduledEnd > date,
               (try? read(cache, limit: 200_000)) != data {
                // Keep one verified copy per numbered slot. The live row and hash
                // remain mandatory. Never let cache failure block a valid import.
                let directory = cache.deletingLastPathComponent()
                try? fm.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
                if directory.resolvingSymlinksInPath().path == directory.path {
                    try? data.write(to: cache, options: .atomic)
                }
            }
            // The reviewed schedule can stand in for EventKit. Do not synthesize an
            // event from an incomplete row, an excluded calendar copy or a filename.
            if let id = ids.first, let title = event.title, !title.trimmingCharacters(in: .whitespaces).isEmpty,
               let end = event.end.flatMap(parseTime), end > start, end.timeIntervalSince(start) < 24 * 3600 {
                candidate.scheduledMeeting = ScheduledMeeting(
                    id: ScheduledMeeting.stableID(calendarID: "daily-meetings", externalID: id,
                                                  occurrence: start, recurring: true),
                    title: title, start: start, end: end, calendarTitle: "Daily Meeting notes", sourceEventIDs: [id])
            }
            // Two calendars can contain the same title and start with different IDs, one excluded.
            let title = BriefMatcher.normalized(event.title ?? "")
            candidate.requiresEventID = events.contains { other, time in
                time == start && other.event_id != event.event_id && !copies.contains(other.event_id ?? "") && BriefMatcher.normalized(other.title ?? "") == title
            }
            results.append(candidate)
        }
        return results.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
    }

    // The automation checkpoints its prior coverage before temporarily clearing
    // hashes. Recover only identical event rows from the same calendar check.
    // Always verify the bytes used, even if a reviewed copy is already cached.
    private static func recoverUnchangedRows(_ active: Manifest, data: Data, reviews: URL, day: String) -> Manifest {
        typealias Row = [String: Any]
        guard let current = try? JSONSerialization.jsonObject(with: data) as? Row,
              let original = current["original_run_id"] as? String, !original.isEmpty,
              let checked = current["checked_at"] as? String, !checked.isEmpty,
              let rows = current["events"] as? [Row],
              reviews.resolvingSymlinksInPath().path == reviews.path,
              let folders = try? FileManager.default.contentsOfDirectory(atPath: reviews.path) else { return active }

        var latest: (time: Date, rows: [Row])?
        for name in folders where name.hasPrefix(day + "-") {
            let url = reviews.appendingPathComponent(name).appendingPathComponent("calendar-coverage.json")
            guard let bytes = try? read(url, limit: 2_000_000),
                  let prior = try? JSONSerialization.jsonObject(with: bytes) as? Row,
                  prior["schema_version"] as? Int == 1, prior["checked_at"] as? String == checked,
                  (prior["original_run_id"] ?? prior["run_id"]) as? String == original,
                  let time = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  let previous = prior["events"] as? [Row], time > (latest?.time ?? .distantPast) else { continue }
            latest = (time, previous)
        }
        guard let prior = latest?.rows else { return active }
        var result = active
        for (i, row) in rows.enumerated() where row["brief_sha256"] as? String == "" {
            guard let id = row["event_id"] as? String, !id.isEmpty else { continue }
            let matches = prior.filter { $0["event_id"] as? String == id }
            guard matches.count == 1, var previous = matches.first,
                  let hash = previous.updateValue("", forKey: "brief_sha256") as? String,
                  (row as NSDictionary).isEqual(to: previous) else { continue }
            result.events[i].brief_sha256 = hash
        }
        return result
    }

    /// Prefer the real calendar whenever it contains the event. An overlapping
    /// unmatched event must not silently use another meeting's research.
    public static func schedule(calendar: [ScheduledMeeting], briefs: [BriefCandidate], now: Date) -> [ScheduledMeeting] {
        var meetings = calendar
        var seen = Set(calendar.map(\.id))
        for brief in briefs {
            guard let local = brief.scheduledMeeting, local.end > now,
                  !calendar.contains(where: { event in
                      (event.start < local.end && local.start < event.end) ||
                      (!event.sourceEventIDs.isEmpty && !Set(event.sourceEventIDs).isDisjoint(with: local.sourceEventIDs)
                       && pacific.isDate(event.start, inSameDayAs: local.start))
                  }), seen.insert(local.id).inserted else { continue }
            meetings.append(local)
        }
        return meetings.sorted { $0.start < $1.start }
    }

    private static func copyURL(_ file: URL, in directory: URL?) -> URL? {
        guard let directory, let prefix = file.lastPathComponent.split(separator: "_").first,
              let slot = Int(prefix), (1...32).contains(slot) else { return nil }
        guard directory.resolvingSymlinksInPath().path == directory.path else { return nil }
        return directory.appendingPathComponent("reviewed-\(slot).md")
    }

    // During an edit, only use a cached copy if the current schedule still
    // names that exact hash. A deleted, inaccessible or redirected file fails closed.
    private static func matchingBytes(_ file: URL, hash: String, cached: URL?) -> Data? {
        guard hash.count == 64, let current = try? read(file, limit: 200_000) else { return nil }
        if digest(current) == hash { return current }
        guard let cached, let data = try? read(cached, limit: 200_000), digest(data) == hash else { return nil }
        return data
    }

    private static func read(_ file: URL, limit: Int) throws -> Data {
        guard file.resolvingSymlinksInPath().path == file.path else { throw PrepError.missingLocalNote }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, (values.fileSize ?? limit + 1) <= limit else { throw PrepError.tooLarge }
        return try Data(contentsOf: file)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func approvedBytes(for document: PrepDocument, cacheDirectory: URL?) -> Data? {
        guard let approved = document.automaticDigest else { return nil }
        return matchingBytes(document.sourceURL, hash: approved, cached: copyURL(document.sourceURL, in: cacheDirectory))
    }

    /// The daily automation writes short objection answers, expandable notes
    /// and tables outside the numbered bank. Keep them local and source-linked.
    /// Match the saved version exactly, including when reopening an older meeting.
    public static func localAnswers(for document: PrepDocument, cacheDirectory: URL? = nil) -> [LibraryAnswer] {
        guard let bytes = approvedBytes(for: document, cacheDirectory: cacheDirectory),
              let text = String(data: bytes, encoding: .utf8) else { return [] }
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var answers: [LibraryAnswer] = []
        func include(_ prompt: String, _ text: String, line: Int) {
            let body = (text.components(separatedBy: " [source:").first ?? "").trimmingCharacters(in: .whitespaces)
            guard !prompt.isEmpty, !body.isEmpty, body.count <= 1800, answers.count < 48 else { return }
            let source = MeetingNoteSource(id: "library-daily-\(document.id)-\(line)", title: document.title,
                                           heading: prompt, text: body, url: document.sourceURL, line: line)
            answers.append(LibraryAnswer(questions: [prompt], source: source))
        }
        var inPlan = false, objections = false, inCode = false
        var topic = ""
        var table: [String] = []
        for (i, line) in lines.enumerated() {
            if line.hasPrefix("```") { inCode.toggle(); continue }
            if inCode { continue }
            let lower = line.lowercased()
            if lower.hasPrefix("## ") {
                inPlan = lower == "## run this meeting"
                objections = false; topic = ""; table = []
            }
            guard inPlan else { continue }
            if lower.hasPrefix("### ") {
                objections = lower.contains("pushes back") || lower.contains("pushback") || lower.contains("objections")
            }
            if lower.hasPrefix("###") { topic = line.drop(while: { $0 == "#" || $0.isWhitespace }).description }
            if line.hasPrefix("|") {
                // Keep column headings with the observation and all its qualifications.
                let cells = line.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                if table.isEmpty { table = cells; continue }
                guard table.count == cells.count, cells.count >= 2, let first = cells.first,
                      !first.hasPrefix("-"), !first.hasPrefix(":"), !first.isEmpty, first.first?.isNumber != true else { continue }
                let body = zip(table, cells).map { "\($0) · \($1)" }.joined(separator: "\n")
                include(topic + " / " + first, body, line: i + 1)
                continue
            }
            table = []
            // Research callouts often contain the study scope and its limits.
            // Keep every paragraph together and exclude operational/private notes.
            if !objections, lower.hasPrefix("> [!note]"), !lower.contains("private"),
               !lower.contains("internal"), !lower.contains("slide"), !lower.contains("reference") {
                let prompt = String(line.dropFirst(9).drop(while: { $0 == "-" || $0 == "+" || $0.isWhitespace }))
                let rows = lines.dropFirst(i + 1).prefix { $0.hasPrefix(">") && !$0.hasPrefix("> [!") }
                let body = rows.map { String($0.dropFirst()).trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                if !body.lowercased().contains("internal only") && !body.lowercased().contains("private") {
                    include(prompt, body, line: i + 2)
                }
            }
            guard objections else { continue }
            if line.hasPrefix("**“"), let end = line.range(of: "”** ") {
                let prompt = String(line[..<end.lowerBound].dropFirst(3))
                let reply = String(line[end.upperBound...])
                guard reply.first == "“", let close = reply.dropFirst().firstIndex(of: "”") else { continue }
                include(prompt, String(reply[reply.index(after: reply.startIndex)..<close]), line: i + 1)
            } else if lower.hasPrefix("> [!note]"), line.hasSuffix("?"),
                      i + 1 < lines.count, lines[i + 1].hasPrefix("> "), !lines[i + 1].hasPrefix("> [!") {
                let prompt = String(line.dropFirst(9).drop(while: { $0 == "-" || $0 == "+" || $0.isWhitespace }))
                include(prompt, String(lines[i + 1].dropFirst(2)), line: i + 2)
            }
        }
        return answers
    }

    /// Validate the bytes actually imported, even if the automation rewrote a file after discovery.
    public static func verifiedData(for candidate: BriefCandidate) throws -> Data {
        guard let expected = candidate.manifestDigest else { return try read(candidate.sourceURL, limit: 200_000) }
        guard let data = matchingBytes(candidate.sourceURL, hash: expected, cached: candidate.reviewedCopy)
        else { throw PrepError.missingLocalNote }
        return data
    }
}
