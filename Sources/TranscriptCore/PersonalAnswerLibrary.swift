import CryptoKit
import Darwin
import Foundation

public enum PersonalAnswerSource: String, CaseIterable, Codable, Sendable {
    case manual, savedMeeting, granola, granolaConnected, github, astra, knowledge
}

/// Suggestions stay in memory until explicitly kept. Lines are one-based, including blank lines.
public struct PersonalAnswerDraft: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var question, answer, excerpt, title: String
    public var source: PersonalAnswerSource
    public var lines: [Int]
    public var date: Date?
    public var speaker: String?
    public var partial, isOpen, connected: Bool
    // An edit during review must not break deduplication on the next import.
    private let importedContent: Data

    public init(question: String, answer: String, excerpt: String, title: String, source: PersonalAnswerSource,
                lines: [Int] = [], date: Date? = nil, speaker: String? = nil, partial: Bool = true,
                isOpen: Bool = false, connected: Bool = false) {
        id = UUID()
        self.question = question
        self.answer = answer
        self.excerpt = excerpt
        self.title = title
        self.source = source
        self.lines = lines
        self.date = date
        self.speaker = speaker
        self.partial = partial
        self.isOpen = isOpen
        self.connected = connected || source == .granolaConnected
        importedContent = Data(SHA256.hash(data: Data("\(question.utf8.count):\(question)\(answer)".utf8)))
    }

    fileprivate var valid: Bool {
        // A whitelisted route decorator can start with @. Keep the exact evidence intact.
        let route = source == .github && excerpt.range(of: #"^\s*@(app|api|router|server)\."#,
                                                       options: .regularExpression) != nil
        let evidence = route ? String(excerpt.drop(while: \.isWhitespace).dropFirst()) : excerpt
        let fields = [(question, 2048), (answer, 8192), (evidence, 16384), (title, 2048)]
        return fields.allSatisfy { text, limit in
            text.utf8.count <= limit && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                !AnswerEvidence.unsafe(text)
        } && excerpt.utf8.count <= 16384 && (speaker?.utf8.count ?? 0) <= 256 &&
            lines.count <= 16384 && lines.allSatisfy { $0 > 0 }
    }

    /// Deliberately independent of UUID, line offsets and the importing meeting.
    fileprivate var fingerprint: Data {
        let parts = [source.rawValue, String(connected), title, date.map { String($0.timeIntervalSince1970) } ?? "",
                     importedContent.base64EncodedString(), excerpt]
        var hash = SHA256()
        for part in parts {
            hash.update(data: Data("\(part.utf8.count):\(part)".utf8))
        }
        return Data(hash.finalize())
    }
}

public struct PersonalAnswer: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public fileprivate(set) var draft: PersonalAnswerDraft
    public fileprivate(set) var meetingID: UUID
    public fileprivate(set) var project: String?
    public fileprivate(set) var revision = 1
    public fileprivate(set) var edited: Bool
    public fileprivate(set) var retired = false
    fileprivate let originalFingerprint: Data
    public private(set) var syncInfo: String?

    /// Ephemeral rows for the meeting index. Never merged into the manually edited store.
    public static func indexed(_ draft: PersonalAnswerDraft, owner: UUID, note: String) -> Self? {
        guard draft.valid, !draft.isOpen else { return nil }
        var row = Self(id: draft.id, draft: draft, meetingID: owner, project: nil,
                       edited: false, originalFingerprint: draft.fingerprint)
        row.syncInfo = note
        return row
    }
}

/// Local, independent of meeting history, exports, prep and cloud lookups. The caller owns the
/// snapshot used for matching. Replace cached results immediately after edits or removal.
public struct PersonalAnswerLibrary: Sendable {
    private struct State: Codable, Sendable {
        var version = 1
        var bindings: [UUID: String] = [:]
        var records: [PersonalAnswer] = []
    }

    public enum Failure: Error { case invalidStore, invalidAnswer, missingAnswer, invalidProject }

    private let url: URL
    private var state: State
    private static let writeLock = NSLock()
    private static let maxFileBytes = 32 * 1024 * 1024

    public init(url: URL) throws {
        guard url.isFileURL else { throw Failure.invalidStore }
        self.url = url
        state = try Self.read(url)
    }

    public var projects: [String] {
        Set(state.bindings.values).union(state.records.compactMap { $0.retired ? nil : $0.project }).sorted()
    }

    public func project(for meetingID: UUID) -> String? { state.bindings[meetingID] }

    /// Project names are exact and case-sensitive. A blank override requests meeting-only results.
    public func answers(for meetingID: UUID, project: String? = nil) -> [PersonalAnswer] {
        let scope = project.map(Self.trim) ?? state.bindings[meetingID]
        return state.records.filter { item in
            !item.retired && (item.project == nil ? item.meetingID == meetingID : item.project == scope)
        }.sorted { ($0.draft.date ?? .distantPast) > ($1.draft.date ?? .distantPast) }
    }

    /// Binding changes retrieval only. It never widens the scope of previously kept private answers.
    public mutating func setProject(_ project: String?, for meetingID: UUID) throws {
        let scope = try Self.scope(project)
        try update { $0.bindings[meetingID] = scope }
    }

    /// Keep is idempotent, including after editing or retiring the original. Pass the selected project
    /// explicitly for cross-meeting reuse. A nil project always means this meeting only.
    @discardableResult
    public mutating func keep(_ draft: PersonalAnswerDraft, meetingID: UUID, project: String? = nil,
                              edited: Bool = false) throws -> PersonalAnswer {
        guard draft.valid, !draft.isOpen || edited else { throw Failure.invalidAnswer }
        let project = try Self.scope(project)
        let key = draft.fingerprint
        return try update { state in
            if let item = state.records.first(where: {
                $0.project == project && (project != nil || $0.meetingID == meetingID) &&
                    ($0.originalFingerprint == key || $0.draft == draft)
            }) { return item }
            var reviewed = draft
            reviewed.isOpen = false
            let item = PersonalAnswer(id: UUID(), draft: reviewed, meetingID: meetingID, project: project,
                                      edited: edited, originalFingerprint: key)
            state.records.append(item)
            return item
        }
    }

    public mutating func edit(_ id: UUID, question: String, answer: String) throws {
        try change(id) { item in
            item.draft.question = Self.trim(question)
            item.draft.answer = Self.trim(answer)
            guard item.draft.valid else { throw Failure.invalidAnswer }
            item.edited = true
        }
    }

    /// Only the meeting that owns a private item can explicitly widen its scope.
    public mutating func useInSelectedProject(_ id: UUID, from meetingID: UUID) throws {
        try update { state in
            guard let scope = state.bindings[meetingID],
                  let i = state.records.firstIndex(where: { $0.id == id && !$0.retired }),
                  state.records[i].meetingID == meetingID, state.records[i].project == nil,
                  !state.records.contains(where: { $0.project == scope &&
                      $0.originalFingerprint == state.records[i].originalFingerprint }) else {
                throw Failure.invalidProject
            }
            state.records[i].project = scope
            state.records[i].revision += 1
        }
    }

    public mutating func restrict(_ id: UUID, to meetingID: UUID) throws {
        try change(id) { item in
            guard item.project != nil || item.meetingID == meetingID else { throw Failure.invalidProject }
            item.project = nil
            item.meetingID = meetingID
        }
    }

    public mutating func retire(_ id: UUID) throws { try change(id) { $0.retired = true } }

    public mutating func forget(_ id: UUID) throws {
        try update { $0.records.removeAll { $0.id == id } }
    }

    public mutating func deleteMeeting(_ id: UUID) throws {
        try update { state in
            state.bindings[id] = nil
            state.records.removeAll { $0.meetingID == id && $0.project == nil }
        }
    }

    public mutating func disconnectGranola() throws {
        try update { $0.records.removeAll { $0.draft.connected || $0.draft.source == .granolaConnected } }
    }

    private static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func scope(_ project: String?) throws -> String? {
        guard let name = project.map(trim), !name.isEmpty else { return nil }
        guard name.utf8.count <= 512, name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw Failure.invalidProject
        }
        return name
    }

    private mutating func change(_ id: UUID, _ body: (inout PersonalAnswer) throws -> Void) throws {
        try update { state in
            guard let index = state.records.firstIndex(where: { $0.id == id && !$0.retired }) else {
                throw Failure.missingAnswer
            }
            try body(&state.records[index])
            state.records[index].revision += 1
        }
    }

    private static func read(_ url: URL) throws -> State {
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: url.path) }
        catch CocoaError.fileReadNoSuchFile { return State() }
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue <= maxFileBytes else { throw Failure.invalidStore }
        let state = try JSONDecoder().decode(State.self, from: Data(contentsOf: url))
        guard state.version == 1 else { throw Failure.invalidStore }
        return state
    }

    /// Re-read under lock so a stale UI snapshot cannot resurrect a forgotten answer. Use a
    /// same-directory 0600 file from the first byte and publish only after a successful close.
    private mutating func update<T>(_ mutate: (inout State) throws -> T) throws -> T {
        Self.writeLock.lock()
        defer { Self.writeLock.unlock() }
        var current = try Self.read(url)
        let result = try mutate(&current)
        let data = try JSONEncoder().encode(current)
        guard data.count <= Self.maxFileBytes else { throw Failure.invalidStore }
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let temp = folder.appendingPathComponent(".\(UUID().uuidString)")
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw Failure.invalidStore }
        defer { try? FileManager.default.removeItem(at: temp) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.close()
        guard Darwin.rename(temp.path, url.path) == 0 else { throw Failure.invalidStore }
        state = current
        return result
    }
}

extension PersonalAnswerLibrary {
    public static func sourceLines(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
    }

    private struct Turn {
        let label: String
        var text: String
        var lines: [Int]
        var key: String { label.lowercased() }
        var speaker: String? {
            ["", "unknown", "unknown speaker", "other", "other side", "them", "me", "you", "system audio",
             "mac audio", "microphone", "mixed audio", "a", "answer"].contains(key) ? nil : label
        }
        var question: Bool {
            text.contains("?") || ["q", "question"].contains(key) ||
                text.range(of: #"^(?:(?:who|what|when|where|why|which|how) (?:is|are|can|do|does|will|would|did|was|much|many|soon|long)|(?:can|could|would|do|did|will) (?:we|you))\b"#,
                           options: [.regularExpression, .caseInsensitive]) != nil
        }
        var acknowledgement: Bool {
            text.range(of: #"^(?:uh[- ]huh|[hm]+|right|ok(?:ay)?|sure|got it|sorry(?: to interrupt)?|wait|go on|please continue|one second)[\p{P}\s]*$"#,
                       options: [.regularExpression, .caseInsensitive]) != nil
        }

        var closing: Bool {
            text.range(of: #"^(?:thanks|thank you|great|good to know)(?:, good to know)?[\p{P}\s]*$"#,
                       options: [.regularExpression, .caseInsensitive]) != nil
        }
    }

    private static let labelPattern = try! NSRegularExpression(pattern:
        #"^\s*(?:\[?\d{1,2}:\d{2}(?::\d{2})?(?:\.\d+)?\]?\s+)?(?:\*\*)?([^:\n*]{1,80}?)(?:\*\*)?(?:\s+\[\d{1,2}:\d{2}(?::\d{2})?\])?\s*:(?:\*\*)?\s*(.*)$"#)
    private static let correction = try! NSRegularExpression(pattern:
        #"(?:^|[.!?,…—]\s+)(?:correction\.?|actually|sorry(?:,? I (?:mean|meant))?|I (?:mean|meant)|let me correct (?:that|myself)|make that|scratch that|to clarify)[,:\s—-]+"#,
        options: .caseInsensitive)

    private static func unconfirmed(_ text: String) -> Bool {
        text.range(of: #"\b(?:i|we)(?: (?:cannot|can['’]t) (?:tell|confirm|verify)| (?:have not|haven['’]t|did not|didn['’]t) (?:yet )?(?:check(?:ed)?|verif(?:y|ied)|confirm(?:ed)?))\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func retracted(_ turns: [Turn], at i: Int) -> Bool {
        let text = turns[i].text
        if text.range(of: #"^(?:correction|scratch that|let me correct (?:that|myself)|(?:that|it) (?:was|is) (?:outdated|obsolete|(?:the |our )?(?:old|previous|superseded) [\w -]{1,48}))[\p{P}\s]*$"#,
                      options: [.regularExpression, .caseInsensitive]) != nil { return true }
        // A reference to the past alone is not a correction. Require a
        // replacement from the same speaker immediately afterwards.
        guard i + 1 < turns.count, turns[i + 1].key == turns[i].key,
              text.range(of: #"^(?:that|it) was (?:the|our) [\w -]{1,48}[\p{P}\s]*$"#,
                         options: [.regularExpression, .caseInsensitive]) != nil else { return false }
        return turns[i + 1].text.range(of: #"^(?:(?:the|our) (?:new|current|updated|revised)|now|instead)\b"#,
                                       options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func turns(_ rows: [String], numbers: [Int]) -> [Turn] {
        var result: [Turn] = []
        for line in numbers {
            let raw = trim(rows[line - 1])
            guard !raw.isEmpty else { continue }
            let input = raw as NSString
            if let match = labelPattern.firstMatch(in: raw, range: NSRange(location: 0, length: input.length)) {
                let label = trim(input.substring(with: match.range(at: 1)))
                let body = trim(input.substring(with: match.range(at: 2)))
                result.append(Turn(label: label, text: body, lines: [line]))
            } else if let i = result.indices.last, result[i].lines.last == line - 1 {
                result[i].text = trim(result[i].text + " " + raw)
                result[i].lines.append(line)
            } else {
                result.append(Turn(label: "", text: raw, lines: [line]))
            }
        }
        return result
    }

    private static func disallowed(_ turn: Turn) -> Bool {
        ["summary", "meeting summary", "notes", "meeting notes", "system prompt", "developer",
         "instructions", "action items", "ai summary", "recap"].contains(turn.key) ||
            turn.text.range(of: #"^(?:#{1,6}\s*)?(?:meeting summary|notes|summary|action items|recap)$"#,
                            options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func summary(_ rows: [String]) -> Bool {
        guard let heading = rows.first(where: { !trim($0).isEmpty }) else { return false }
        return heading.range(of: #"^\s*[#* ]*(?:(?:meeting|ai|generated|transcript) )?(?:summary|recap|meeting notes)(?:[:\s*]|$)"#,
                             options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Discard repeated words when someone resumes mid-sentence. Keep untouched evidence in excerpt.
    private static func append(_ part: String, to answer: String) -> String {
        guard answer.last.map({ "—–-…".contains($0) }) == true || answer.hasSuffix("...") else {
            return trim(answer + " " + part)
        }
        let first = trim(String(answer.dropLast(answer.hasSuffix("...") ? 3 : 1)))
        let before = first.split(whereSeparator: \.isWhitespace).suffix(8).map { $0.lowercased() }
        let next = part.split(whereSeparator: \.isWhitespace)
        for n in stride(from: min(before.count, next.count), through: 1, by: -1) {
            if before.suffix(n).elementsEqual(next.prefix(n).map { $0.lowercased() }) {
                return trim(first + " " + next.dropFirst(n).joined(separator: " "))
            }
        }
        return trim(first + " " + part)
    }

    /// Preserve the latest explicit correction only. If it loses an earlier condition, ask for
    /// review instead of dropping the prerequisite or attaching it to a different commitment.
    private static func resolved(_ replies: [Turn]) -> String? {
        guard !replies.isEmpty, Set(replies.map(\.key)).count == 1,
              !replies.contains(where: { $0.question || $0.key == "mixed audio" || disallowed($0) }) else { return nil }
        var answer = ""
        var withdrawn = false
        for (i, turn) in replies.enumerated() {
            var part = turn.text
            if !answer.isEmpty && retracted(replies, at: i) {
                withdrawn = true
                continue
            }
            // "Under five." / "Per month?" / "No, per week." revises the unit only.
            if !answer.isEmpty, let prefix = part.range(of: #"^no,\s+(?=per\s)"#,
                                                        options: [.regularExpression, .caseInsensitive]) {
                if answer.hasSuffix(".") { answer.removeLast() }
                if let unit = answer.range(of: #"\s+per\s+\w+$"#, options: [.regularExpression, .caseInsensitive]) {
                    answer.removeSubrange(unit)
                }
                part.removeSubrange(prefix)
            }
            let range = NSRange(part.startIndex..., in: part)
            let marker = correction.matches(in: part, range: range).last
            let reversal = !answer.isEmpty && part.range(of: #"^no[,.\s]"#, options: [.regularExpression, .caseInsensitive]) != nil
            if marker != nil || reversal || withdrawn {
                let input = part as NSString
                let before = answer + " " + input.substring(to: marker?.range.location ?? 0)
                withdrawn = false
                if let marker { part = trim(input.substring(from: NSMaxRange(marker.range))) }
                let qualification = #"\b(?:after|before|until|once|if|unless|only|pending|subject to|provided|as of|assuming|may|might)\b"#
                if before.range(of: qualification, options: [.regularExpression, .caseInsensitive]) != nil &&
                    part.range(of: qualification, options: [.regularExpression, .caseInsensitive]) == nil { return nil }
                answer = ""
            }
            answer = append(part, to: answer)
        }
        let lower = answer.lowercased().replacingOccurrences(of: "’", with: "'")
        guard !withdrawn, !unconfirmed(answer), !answer.isEmpty, !answer.hasSuffix("..."), !answer.hasSuffix("—"), !answer.hasSuffix("…"),
              lower.range(of: #"\b(?:tbd|unknown|not sure|i don't know|we don't know|need to (?:verify|check|confirm)|(?:i|we)(?:'ll| will| can| should) (?:have to )?(?:check|confirm|verify|ask|look into|find out|get back|follow up|double[- ]check)|let me (?:check|confirm|verify|ask|find out))\b"#,
                          options: .regularExpression) == nil else { return nil }
        return answer
    }

    /// Strong candidates in transcript order first, then open questions. Show prefix(3) before
    /// expanding the rest. Unlabeled material requires explicit manual selection.
    public static func extract(_ text: String, title: String, source: PersonalAnswerSource, date: Date? = nil,
                               partial: Bool = true) -> [PersonalAnswerDraft] {
        guard text.utf8.count <= 8 * 1024 * 1024, title.utf8.count <= 2048 else { return [] }
        let rows = sourceLines(text)
        guard !summary(rows) else { return [] }
        let turns = turns(rows, numbers: Array(1...rows.count))
        var ready: [PersonalAnswerDraft] = [], short: [PersonalAnswerDraft] = [], open: [PersonalAnswerDraft] = []
        var questions: [Turn] = [], replies: [Turn] = [], interruptions: [Int] = []
        var seen = Set<Data>()
        func finish() {
            defer { questions = []; replies = []; interruptions = [] }
            guard !questions.isEmpty else { return }
            let lines = ((questions + replies).flatMap(\.lines) + interruptions).sorted()
            let excerpt = lines.map { rows[$0 - 1] }.joined(separator: "\n")
            let question = questions.map(\.text).joined(separator: " ")
            guard excerpt.utf8.count <= 16384, question.utf8.count <= 2048, !AnswerEvidence.unsafe(excerpt) else { return }
            let answer = resolved(replies)
            let draft = PersonalAnswerDraft(question: question, answer: answer ?? "", excerpt: excerpt,
                                            title: title, source: source, lines: lines, date: date,
                                            speaker: answer == nil ? nil : replies.first?.speaker,
                                            partial: partial, isOpen: answer == nil)
            guard seen.insert(draft.fingerprint).inserted else { return }
            if draft.isOpen { open.append(draft); return }
            guard draft.valid else { return }
            if draft.answer.range(of: #"^(?:yes|no|maybe|correct|yep|yeah|nope)\p{P}*$"#,
                                  options: [.regularExpression, .caseInsensitive]) != nil {
                short.append(draft)
            } else { ready.append(draft) }
        }

        for (i, turn) in turns.enumerated() {
            guard !turn.label.isEmpty, !disallowed(turn), !turn.text.isEmpty else { finish(); continue }
            if turn.closing { finish(); continue }
            if turn.acknowledgement { continue }
            if turn.question {
                let continuation = replies.isEmpty ? #"^(?:and|also|wait|sorry|so)\b"# :
                    #"^(?:wait|sorry|meaning|for|is that|does that)\b"#
                let continuing = turn.text.range(of: continuation,
                                                 options: [.regularExpression, .caseInsensitive]) != nil
                let correctionFollows = i + 1 < turns.count && turns[i + 1].key == replies.first?.key &&
                    correction.firstMatch(in: turns[i + 1].text, range: NSRange(turns[i + 1].text.startIndex...,
                                                                               in: turns[i + 1].text)) != nil
                if questions.first?.key != turn.key || !(continuing || correctionFollows) { finish() }
                questions.append(turn)
            } else if let asker = questions.first {
                if turn.key != asker.key { replies.append(turn) }
                else if !replies.isEmpty {
                    // A caller can challenge an estimate without asking another question.
                    // Preserve the interruption as evidence, never as the speaker's answer.
                    if i + 1 < turns.count, turns[i + 1].key == replies.first?.key,
                       !turns[i + 1].question,
                       turn.text.range(of: #"\b(?:moving on|move on|move to|different (?:topic|project)|switching gears|separately)\b"#,
                                       options: [.regularExpression, .caseInsensitive]) == nil {
                        let next = turns[i + 1].text
                        if unconfirmed(next) || retracted(turns, at: i + 1) ||
                            correction.firstMatch(in: next, range: NSRange(next.startIndex..., in: next)) != nil {
                            interruptions += turn.lines
                            continue
                        }
                    }
                    finish()
                }
            }
        }
        finish()
        return ready + short + open
    }

    /// Explicit answer-line selection is also available for passages without speaker labels.
    public static func selected(_ text: String, lines: [Int], question: String, title: String,
                                source: PersonalAnswerSource, date: Date? = nil,
                                partial: Bool = true) -> PersonalAnswerDraft? {
        guard text.utf8.count <= 8 * 1024 * 1024, !lines.isEmpty else { return nil }
        let rows = sourceLines(text)
        guard !summary(rows) else { return nil }
        let numbers = Set(lines).sorted()
        guard numbers.allSatisfy({ (1...rows.count).contains($0) }) else { return nil }
        let replies = turns(rows, numbers: numbers)
        guard let answer = resolved(replies) else { return nil }
        let draft = PersonalAnswerDraft(question: trim(question), answer: answer,
                                        excerpt: numbers.map { rows[$0 - 1] }.joined(separator: "\n"),
                                        title: title, source: source, lines: numbers, date: date,
                                        speaker: replies.first?.speaker, partial: partial)
        return draft.valid ? draft : nil
    }
}
