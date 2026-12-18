import SwiftUI
import TranscriptCore

/// The meeting's write-up and action-item ticks. Observed only by the Notes views.
@MainActor final class WriteUpState: ObservableObject {
    @Published var writeUp: MeetingWriteUp?
    @Published var doneCommitments: Set<UUID> = []
    @Published var generating = false
    @Published var failure: String?
    /// "notes" (your editable notes) or "writeUp".
    @Published var notesMode = "notes"
    /// A write-up finished while you were looking elsewhere.
    @Published var readyNotice = false
    var task: Task<Void, Never>?
}

/// Ask about this meeting or all meetings. History is saved with the meeting.
@MainActor final class AskState: ObservableObject {
    @Published var history: [AskExchange] = []
    @Published var scope: AskScope = .thisMeeting
    @Published var draft = ""
    @Published var asking = false
    @Published var pendingQuestion: String?
    @Published var showLatest = true
    @Published private(set) var focusRequest = UUID()
    var task: Task<Void, Never>?
    func focus() { focusRequest = UUID() }
}

/// Search across saved meetings. The index lives here so typing redraws only the sidebar.
@MainActor final class MeetingSearchState: ObservableObject {
    @Published var query = ""
    @Published var hits: [MeetingSearchHit] = []
    @Published private(set) var focusRequest = UUID()
    var index = MeetingSearchIndex()
    var indexReady = false
    /// Meetings saved since the index last saw them.
    var stale: Set<UUID> = []
    var buildTask: Task<Void, Never>?
    func focus() { focusRequest = UUID() }
}

/// The floating overlay's own state: collapsed or not, and the latest "What should I say?" reply.
@MainActor final class OverlayState: ObservableObject {
    @Published var collapsed = UserDefaults.standard.bool(forKey: PreferenceKey.overlayCollapsed) {
        didSet { UserDefaults.standard.set(collapsed, forKey: PreferenceKey.overlayCollapsed) }
    }
    @Published var sayNext: SayNextSuggestion?
    @Published var saying = false
    /// Global shortcuts macOS would not register (usually taken by another app).
    @Published var unavailableHotKeys: [String] = []
    var task: Task<Void, Never>?
}

/// Sample content for "Preview an example". No recording, no network.
enum DemoContent {
    static let notes = "Mac first, iPhone later\nTest the mic flow"

    static func writeUp(for session: TranscriptSession, at date: Date) -> MeetingWriteUp {
        let ids = session.segments.map(\.id)
        func cite(_ index: Int) -> [UUID] { ids.indices.contains(index) ? [ids[index]] : [] }
        return MeetingWriteUp(
            summary: "The team agreed to ship the Mac version first with on-device transcription as the default. Microphone testing is next, and the right microphone for a six-person room is still open.",
            summarySegmentIDs: cite(1) + cite(3),
            sections: [
                WriteUpSection(title: "Key points", items: [
                    WriteUpItem(text: "Mac first, iPhone later", origin: .yourNotes, segmentIDs: cite(1)),
                    WriteUpItem(text: "On-device transcription is the default, so audio stays on the Mac", origin: .transcript, segmentIDs: cite(1)),
                    WriteUpItem(text: "Exports should include WebVTT so captions work in the browser", origin: .transcript, segmentIDs: cite(5))
                ]),
                WriteUpSection(title: "Context and details", items: [
                    WriteUpItem(text: "Each meeting keeps its transcript and notes together", origin: .transcript, segmentIDs: cite(4))
                ])
            ],
            decisions: [WriteUpItem(text: "Ship the Mac version first", origin: .transcript, segmentIDs: cite(1))],
            actionItems: [ActionItem(text: "Test the microphone flow and send the results", owner: "You", due: "Tomorrow morning",
                                     origin: .yourNotes, segmentIDs: cite(2))],
            openQuestions: [WriteUpItem(text: "Which microphone to recommend for a room with six people", origin: .transcript, segmentIDs: cite(3))],
            followUpEmail: FollowUpEmail(subject: "Desktop release: next steps",
                                         body: "Hi all,\n\nThanks for today. We agreed to ship the Mac version first, with on-device transcription as the default. I'll test the microphone flow and send the results tomorrow morning. We still need to pick a microphone for six-person rooms.\n\nThanks,"),
            templateName: "General", generatedAt: date)
    }

    static func sayNext(for session: TranscriptSession, at date: Date) -> SayNextSuggestion {
        SayNextSuggestion(text: "For a six-person room, I'd test one boundary microphone in the middle of the table first. I'll include that in tomorrow's results.",
                          segmentIDs: session.segments.indices.contains(3) ? [session.segments[3].id] : [], createdAt: date)
    }

    static func askAnswer(question: String, session: TranscriptSession, meetingID: UUID) -> AskExchange {
        let segment = session.segments.indices.contains(1) ? session.segments[1] : session.segments.first
        let label = AskContextLabel.time(segment?.timestamp ?? Date())
        return AskExchange(question: question, scope: .thisMeeting,
                           answer: "In this example, the team agreed to ship the Mac version first, with on-device transcription as the default.",
                           citations: segment.map { [AskCitation(meetingID: meetingID, segmentID: $0.id, label: label, kind: .transcript)] } ?? [])
    }
}

enum AskContextLabel {
    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
}
