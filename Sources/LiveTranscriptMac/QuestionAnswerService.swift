import Foundation
import TranscriptCore

struct AnswerSource: Codable, Identifiable, Sendable {
    var title: String
    var url: String
    var kind: String
    var id: String { url }
}
struct SuggestedAnswer: Codable, Sendable {
    var answer: String
    var sources: [AnswerSource]
    var status: String
    var clarification: String?
    var category: QuestionCategory?
    var basis: String?
    var needsContext: Bool { clarification?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
    var displayStatus: String { needsContext ? "Not enough context yet" : status }
    var isReady: Bool {
        clarification?.isEmpty != false && !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            (!sources.isEmpty || basis == "General explanation")
    }
}
struct SuggestedFollowUp: Codable, Identifiable, Sendable {
    var text: String
    var reason: String
    var sources: [AnswerSource]
    var segmentID: UUID?
    var createdAt: Date?
    var id: String { (segmentID?.uuidString ?? "") + text }
}

enum QuestionAnswerService {
    static func answer(question: String, context: String, category: QuestionCategory, notes: [MeetingNoteSource] = [], allowContextRecovery: Bool = true) async throws -> SuggestedAnswer { throw AnalysisError.emptyKey }
    static func followUp(context: String, notes: [MeetingNoteSource], previous: [String]) async throws -> SuggestedFollowUp { throw AnalysisError.emptyKey }
    static func writeUp(_ request: WriteUpRequest) async throws -> WriteUpDraft { throw AnalysisError.emptyKey }
    static func meetingChat(_ request: MeetingChatRequest) async throws -> MeetingChatReply { throw AnalysisError.emptyKey }
    static func lookup(_ request: LookupRequest) async throws -> LookupReply { throw AnalysisError.emptyKey }
    static func sayNext(_ request: SayNextRequest) async throws -> SayNextReply { throw AnalysisError.emptyKey }
}
