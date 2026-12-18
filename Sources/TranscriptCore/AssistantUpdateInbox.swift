import Foundation

public enum AssistantUpdateKind: String, Codable, Sendable {
    case answer
    case followUp
    case lookup
}

public struct AssistantUpdate: Codable, Identifiable, Equatable, Sendable {
    public let itemID: String
    public let kind: AssistantUpdateKind
    public let createdAt: Date

    public var id: String { kind.rawValue + ":" + itemID }

    public init(itemID: String, kind: AssistantUpdateKind, createdAt: Date) {
        self.itemID = itemID
        self.kind = kind
        self.createdAt = createdAt
    }
}

public struct AssistantUpdateInbox: Codable, Equatable, Sendable {
    public private(set) var items: [AssistantUpdate]

    public init(items: [AssistantUpdate] = []) {
        self.items = Self.normalized(items)
    }

    public var newest: AssistantUpdate? { items.first }

    public func count(for kind: AssistantUpdateKind) -> Int {
        items.lazy.filter { $0.kind == kind }.count
    }

    /// Returns true only when this receipt adds a previously unread update.
    @discardableResult
    public mutating func receive(itemID: String, kind: AssistantUpdateKind, at date: Date) -> Bool {
        guard !contains(itemID: itemID, kind: kind) else { return false }
        items.append(AssistantUpdate(itemID: itemID, kind: kind, createdAt: date))
        items = Self.normalized(items)
        return true
    }

    public mutating func markRead(itemID: String, kind: AssistantUpdateKind) {
        let id = kind.rawValue + ":" + itemID
        items.removeAll { $0.id == id }
    }

    /// Keeps updates whose items still exist. Lookups are kept unless `lookupIDs` is given.
    public mutating func retain(answerIDs: Set<String>, followUpIDs: Set<String>, lookupIDs: Set<String>? = nil) {
        items.removeAll { update in
            switch update.kind {
            case .answer: return !answerIDs.contains(update.itemID)
            case .followUp: return !followUpIDs.contains(update.itemID)
            case .lookup: return lookupIDs.map { !$0.contains(update.itemID) } ?? false
            }
        }
    }

    public func contains(itemID: String, kind: AssistantUpdateKind) -> Bool {
        let id = kind.rawValue + ":" + itemID
        return items.contains { $0.id == id }
    }

    private static func normalized(_ updates: [AssistantUpdate]) -> [AssistantUpdate] {
        var seen = Set<String>()
        let unique = updates.filter { seen.insert($0.id).inserted }
        return unique.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.id < $1.id
        }
    }

    private enum CodingKeys: String, CodingKey {
        case items
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.items = Self.normalized(try container.decode([AssistantUpdate].self, forKey: .items))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(items, forKey: .items)
    }
}
