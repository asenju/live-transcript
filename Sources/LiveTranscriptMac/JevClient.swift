import Foundation
import TranscriptCore

// The local build links neither the credential reader nor the remote transport.
enum Keychain {
    static func read() -> String { "" }
}

struct JevClient {
    func evaluate(_ ticket: AnalysisTicket, key: String) async throws -> Judgment { throw AnalysisError.emptyKey }
    func evaluate(_ ticket: MeetingNotesTicket, key: String) async throws -> MeetingNoteSource? { throw AnalysisError.emptyKey }
}
