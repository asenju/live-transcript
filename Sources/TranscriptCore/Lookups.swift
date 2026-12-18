import Foundation

public enum LookupKind: String, Codable, CaseIterable, Sendable {
    case person, organization, claim, term
    public var title: String {
        switch self {
        case .person: return "Person"
        case .organization: return "Company or product"
        case .claim: return "Claim"
        case .term: return "Term"
        }
    }
    public var symbol: String {
        switch self {
        case .person: return "person"
        case .organization: return "building.2"
        case .claim: return "number"
        case .term: return "text.book.closed"
        }
    }
}

public enum LookupTrigger: String, Codable, Sendable {
    case automatic, voiceCue, shortcut
    public var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .voiceCue: return "Asked aloud"
        case .shortcut: return "Shortcut"
        }
    }
    public var isExplicit: Bool { self != .automatic }
}

public enum LookupStatus: String, Codable, Sendable {
    case lookingUp, ready, nothingFound, localOnly, notSearched, failed
}

public enum LookupVerdict: String, Codable, Sendable {
    case supported, disputed, unclear
    public var title: String {
        switch self {
        case .supported: return "Supported"
        case .disputed: return "Disputed"
        case .unclear: return "Unclear"
        }
    }
}

public enum LookupDepth: String, Codable, CaseIterable, Sendable {
    case fast, thorough
    public var title: String { self == .fast ? "Fast" : "Thorough" }
}

public struct LookupSource: Codable, Equatable, Hashable, Sendable {
    public var title: String
    public var url: String
    public init(title: String, url: String) { self.title = title; self.url = url }
}

/// One "pull that up" card. Saved with the meeting.
public struct Lookup: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var term: String
    public var kind: LookupKind
    public var trigger: LookupTrigger
    public var segmentID: UUID?
    public var disambiguator: String?
    public var status: LookupStatus
    public var title: String
    public var summary: String
    public var facts: [String]
    public var verdict: LookupVerdict?
    public var verdictReason: String?
    public var sources: [LookupSource]
    /// Earlier mentions in saved meetings, notes and prep, found locally before the web result.
    public var localMatches: [MeetingSearchHit]
    public var pinned: Bool
    public var dismissed: Bool
    public var createdAt: Date
    /// Why nothing was searched or what failed.
    public var detail: String?

    public init(id: UUID = UUID(), term: String, kind: LookupKind, trigger: LookupTrigger, segmentID: UUID? = nil,
                disambiguator: String? = nil, status: LookupStatus = .lookingUp, title: String = "", summary: String = "",
                facts: [String] = [], verdict: LookupVerdict? = nil, verdictReason: String? = nil, sources: [LookupSource] = [],
                localMatches: [MeetingSearchHit] = [], pinned: Bool = false, dismissed: Bool = false,
                createdAt: Date = Date(), detail: String? = nil) {
        self.id = id; self.term = term; self.kind = kind; self.trigger = trigger; self.segmentID = segmentID
        self.disambiguator = disambiguator; self.status = status; self.title = title; self.summary = summary
        self.facts = facts; self.verdict = verdict; self.verdictReason = verdictReason; self.sources = sources
        self.localMatches = localMatches; self.pinned = pinned; self.dismissed = dismissed
        self.createdAt = createdAt; self.detail = detail
    }
    public var key: String { LookupDetector.key(term) }
    public var isFinished: Bool { status != .lookingUp }

    /// Applies the helper's reply. Facts, sources and verdicts are bounded again here.
    public func applying(_ reply: LookupReply) -> Lookup {
        var result = self
        switch reply.status {
        case "ready":
            let summary = reply.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let sources = reply.sources.filter { $0.url.hasPrefix("https://") && !$0.title.isEmpty }
            guard !summary.isEmpty, !sources.isEmpty else { result.status = .nothingFound; return result }
            result.status = .ready
            result.title = reply.title.trimmingCharacters(in: .whitespacesAndNewlines)
            result.summary = summary
            result.facts = Array(reply.facts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(3))
            result.sources = Array(sources.prefix(4))
            if kind == .claim, let raw = reply.verdict, let verdict = LookupVerdict(rawValue: raw) {
                result.verdict = verdict
                let reason = reply.verdictReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                result.verdictReason = reason.isEmpty ? nil : reason
            }
        case "skipped":
            result.status = .notSearched
            result.detail = reply.reason ?? "This may be private, so it was not searched."
        default:
            result.status = .nothingFound
        }
        return result
    }
}

/// Request data for a web lookup: the term and a short disambiguator, never transcript text.
public struct LookupRequest: Encodable, Equatable, Sendable {
    public var mode = "lookup"
    public var term: String
    public var kind: String
    public var disambiguator: String
    public var depth: String
    public init(term: String, kind: LookupKind, disambiguator: String?, depth: LookupDepth) {
        self.term = term; self.kind = kind.rawValue; self.disambiguator = disambiguator ?? ""; self.depth = depth.rawValue
    }
}

public struct LookupReply: Decodable, Sendable {
    public var status: String
    public var title: String
    public var summary: String
    public var facts: [String]
    public var verdict: String?
    public var verdictReason: String?
    public var sources: [LookupSource]
    public var reason: String?
    enum CodingKeys: String, CodingKey { case status, title, summary, facts, verdict, sources, reason, verdictReason = "verdict_reason" }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decode(String.self, forKey: .status)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        facts = try c.decodeIfPresent([String].self, forKey: .facts) ?? []
        verdict = try c.decodeIfPresent(String.self, forKey: .verdict)
        verdictReason = try c.decodeIfPresent(String.self, forKey: .verdictReason)
        sources = try c.decodeIfPresent([LookupSource].self, forKey: .sources) ?? []
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
    }
}

/// Mirrors the helper's public-query rules so private text is never handed to it.
public enum LookupPrivacy {
    public static func isPublic(term: String, disambiguator: String?) -> Bool {
        return false
    }
    public static func query(term: String, disambiguator: String?) -> String {
        let extra = disambiguator?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let base = term.trimmingCharacters(in: .whitespacesAndNewlines)
        return extra.isEmpty ? base : base + " " + extra
    }
    private static func words(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }
}

/// At most `maximumPerWindow` automatic lookups per window and one per `minimumSpacing`.
/// Voice cues and Command-J are not limited and are not counted.
public struct LookupRateLimiter: Equatable, Sendable {
    public var maximumPerWindow: Int
    public var window: TimeInterval
    public var minimumSpacing: TimeInterval
    public private(set) var starts: [Date] = []
    public init(maximumPerWindow: Int = 8, window: TimeInterval = 600, minimumSpacing: TimeInterval = 20) {
        self.maximumPerWindow = max(1, maximumPerWindow); self.window = max(1, window); self.minimumSpacing = max(0, minimumSpacing)
    }
    public func allows(at now: Date) -> Bool {
        let recent = starts.filter { now.timeIntervalSince($0) < window }
        if let last = recent.last, now.timeIntervalSince(last) < minimumSpacing { return false }
        return recent.count < maximumPerWindow
    }
    /// Records an automatic start when allowed.
    @discardableResult public mutating func tryStart(at now: Date) -> Bool {
        starts.removeAll { now.timeIntervalSince($0) >= window }
        guard allows(at: now) else { return false }
        starts.append(now)
        return true
    }
    public mutating func reset() { starts.removeAll() }
}

/// Lookups waiting for the web, two at a time. Explicit requests go ahead of automatic ones.
public struct LookupQueue: Equatable, Sendable {
    public let maximumRunning: Int
    public private(set) var pending: [UUID] = []
    public private(set) var running: Set<UUID> = []
    private var urgent: Set<UUID> = []
    public init(maximumRunning: Int = 2) { self.maximumRunning = max(1, maximumRunning) }
    public mutating func enqueue(_ id: UUID, urgent isUrgent: Bool) {
        guard !pending.contains(id), !running.contains(id) else { return }
        if isUrgent {
            urgent.insert(id)
            let position = pending.firstIndex { !urgent.contains($0) } ?? pending.count
            pending.insert(id, at: position)
        } else { pending.append(id) }
    }
    /// The next lookup to start, if a slot is free.
    public mutating func next() -> UUID? {
        guard running.count < maximumRunning, !pending.isEmpty else { return nil }
        let id = pending.removeFirst()
        urgent.remove(id)
        running.insert(id)
        return id
    }
    public mutating func finished(_ id: UUID) { running.remove(id) }
    public mutating func remove(_ id: UUID) { pending.removeAll { $0 == id }; urgent.remove(id); running.remove(id) }
    public mutating func removeAll() { pending.removeAll(); running.removeAll(); urgent.removeAll() }
    public var isIdle: Bool { pending.isEmpty && running.isEmpty }
}

/// Lookup settings read from UserDefaults (defaults are registered at launch).
public struct LookupSettings: Equatable, Sendable {
    public var automatic: Bool
    public var enabledKinds: Set<LookupKind>
    public var cuePhrases: [String]
    public var commandJ: Bool
    public var maximumPerWindow: Int
    public var minimumSpacing: TimeInterval
    public var depth: LookupDepth
    public var localOnly: Bool
    public var showInMiniWindow: Bool

    public static func load(_ defaults: UserDefaults) -> LookupSettings {
        func flag(_ key: String) -> Bool {
            defaults.object(forKey: key) as? Bool ?? (Preferences.defaults[key] as? Bool ?? false)
        }
        var kinds = Set<LookupKind>()
        if flag(PreferenceKey.lookupPeople) { kinds.insert(.person) }
        if flag(PreferenceKey.lookupCompanies) { kinds.insert(.organization) }
        if flag(PreferenceKey.lookupClaims) { kinds.insert(.claim) }
        if flag(PreferenceKey.lookupTerms) { kinds.insert(.term) }
        let cues = defaults.string(forKey: PreferenceKey.lookupCuePhrases) ?? Preferences.defaultCuePhrases
        let maximum = (defaults.object(forKey: PreferenceKey.lookupMaxPerWindow) as? Int) ?? Preferences.defaultLookupsPerWindow
        let spacing = (defaults.object(forKey: PreferenceKey.lookupSpacing) as? Double) ?? Preferences.defaultLookupSpacing
        return LookupSettings(automatic: flag(PreferenceKey.automaticLookups), enabledKinds: kinds,
                              cuePhrases: LookupDetector.parseCuePhrases(cues), commandJ: flag(PreferenceKey.lookupShortcut),
                              maximumPerWindow: min(30, max(1, maximum)), minimumSpacing: min(300, max(0, spacing)),
                              depth: LookupDepth(rawValue: defaults.string(forKey: PreferenceKey.lookupDepth) ?? "") ?? .fast,
                              localOnly: flag(PreferenceKey.lookupLocalOnly), showInMiniWindow: flag(PreferenceKey.lookupMiniWindow))
    }
}
