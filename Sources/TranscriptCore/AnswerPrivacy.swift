import Foundation

/// The reveal lives in a single window, never in the meeting or user defaults.
public struct AnswerPrivacy {
    private var revealed: UUID?

    public init() {}

    public static func requiresReveal(personal: Bool, match: MeetingNoteSource?, evidence: [MeetingNoteSource],
                                      local: [MeetingNoteSource], pending: [MeetingNoteSource]) -> Bool {
        func linked(_ note: MeetingNoteSource) -> Bool { note.id.hasPrefix("library-local-") }
        return personal || match.map(linked) == true || evidence.contains(where: linked)
            || local.contains(where: linked) || pending.contains(where: linked)
    }

    public mutating func reveal(_ answer: UUID) { revealed = answer }
    public mutating func hide() { revealed = nil }

    public func canShow(_ answer: UUID, active: Bool, overlay: Bool) -> Bool {
        active && !overlay && revealed == answer
    }
}
