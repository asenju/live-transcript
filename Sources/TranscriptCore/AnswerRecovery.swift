import Foundation

public enum AnswerContext {
    public static let maximumCharacters = 6_000

    public static func make(for question: MeetingQuestion, in session: TranscriptSession) -> String {
        let segments = session.segments
        let anchorIndex = segments.firstIndex(where: { $0.id == question.segmentID })
        let before: [Segment]
        let after: [Segment]
        let anchor: Segment?
        if let anchorIndex {
            before = Array(segments[max(0, anchorIndex - 12)..<anchorIndex])
            anchor = segments[anchorIndex]
            let remaining = Array(segments.dropFirst(anchorIndex + 1))
            if remaining.count > 12, let latest = segments.last?.timestamp {
                let age = latest.timeIntervalSince(question.timestamp)
                if age >= 0, age <= 180 {
                    let selected = Array(remaining.prefix(6)) + Array(remaining.suffix(6))
                    var seen = Set<UUID>()
                    after = selected.filter { seen.insert($0.id).inserted }
                } else {
                    after = Array(remaining.prefix(12))
                }
            } else {
                after = Array(remaining.prefix(12))
            }
        } else {
            before = Array(segments.suffix(12))
            anchor = nil
            after = []
        }

        func label(_ segment: Segment?) -> String {
            guard let source = segment?.source?.trimmingCharacters(in: .whitespacesAndNewlines), !source.isEmpty else { return "Unknown speaker" }
            return source
        }
        let questionLine = "Original question: [\(label(anchor))] \(question.text)"
        let targetLine: String?
        if let anchor, anchor.text != question.text {
            targetLine = "[\(label(anchor))] \(anchor.text)"
        } else {
            targetLine = nil
        }
        let beforeLines = before.map { "[\(label($0))] \($0.text)" }
        let afterLines = after.map { "[\(label($0))] \($0.text)" }
        let beforeHeader = "Before the question"
        let contextHeader = "Question and following conversation"
        let fixedPrefix = beforeHeader + "\n\n" + contextHeader + "\n"
        let availableAfterHeader = max(0, maximumCharacters - fixedPrefix.count)
        let safeQuestionLine = String(questionLine.prefix(availableAfterHeader))
        var remaining = max(0, availableAfterHeader - safeQuestionLine.count)

        // Keep the question and its anchor ahead of surrounding context.
        var contextLines = [safeQuestionLine]
        if let targetLine, remaining > 0 {
            let fitted = String(targetLine.prefix(min(1_200, remaining)))
            if !fitted.isEmpty {
                contextLines.append(fitted)
                remaining -= fitted.count
            }
        }

        // Give each side context room, then give unused room to the earliest next turns.
        let base = fixedPrefix + contextLines.joined(separator: "\n")
        remaining = max(0, maximumCharacters - base.count)
        let beforeBudget = remaining / 2
        let (selectedBefore, usedBefore) = fit(beforeLines.reversed(), budget: beforeBudget)
        let selectedBeforeChronological = selectedBefore.reversed()
        let afterBudget = remaining - usedBefore
        let (selectedAfter, _) = fit(afterLines, budget: afterBudget)

        let beforeBody = selectedBeforeChronological.isEmpty ? beforeHeader : beforeHeader + "\n" + selectedBeforeChronological.joined(separator: "\n")
        let contextBody = contextHeader + "\n" + (contextLines + selectedAfter).joined(separator: "\n")
        let result = beforeBody + "\n\n" + contextBody
        return String(result.prefix(maximumCharacters))
    }

    private static func fit<S: Sequence>(_ lines: S, budget: Int) -> ([String], Int) where S.Element == String {
        guard budget > 0 else { return ([], 0) }
        var result: [String] = []
        var used = 0
        for line in lines {
            let separator = result.isEmpty ? 0 : 1
            let capacity = budget - used - separator
            guard capacity > 0 else { break }
            if line.count <= capacity {
                result.append(line); used += separator + line.count
            } else {
                result.append(String(line.prefix(capacity)))
                used += separator + capacity
                break
            }
        }
        return (result, used)
    }
}

/// Tracks answer starts only for the lifetime of the app process.
public struct AnswerRetryTracker {
    private struct State {
        var attempts: Int
        var segmentCount: Int
        var notesSignature: String
        var startedAt: Date
    }

    private var states: [UUID: State] = [:]
    public init() {}

    public mutating func started(questionID: UUID, segmentCount: Int, notesSignature: String, at: Date) {
        let previous = states[questionID]
        states[questionID] = State(attempts: (previous?.attempts ?? 0) + 1,
                                   segmentCount: max(0, segmentCount),
                                   notesSignature: notesSignature,
                                   startedAt: at)
    }

    public mutating func reset(questionID: UUID) {
        states.removeValue(forKey: questionID)
    }

    public func attempts(for questionID: UUID) -> Int {
        states[questionID]?.attempts ?? 0
    }

    public func canRetry(question: MeetingQuestion, in session: TranscriptSession, notesSignature: String,
                         at: Date, allowConversation: Bool) -> Bool {
        guard !question.resolved,
              let currentQuestion = session.questions.first(where: { $0.id == question.id }),
              !currentQuestion.resolved,
              let state = states[question.id], state.attempts < 3 else { return false }

        if notesSignature != state.notesSignature { return true }
        guard allowConversation,
              at >= state.startedAt.addingTimeInterval(15),
              session.segments.count >= state.segmentCount else { return false }

        let newSegments = session.segments.dropFirst(state.segmentCount)
        let newWords = newSegments.reduce(0) { $0 + Self.wordCount(in: $1.text) }
        guard newWords >= 8, newSegments.count >= 2 || newWords >= 18,
              let latest = session.segments.last?.timestamp else { return false }
        let questionAge = latest.timeIntervalSince(question.timestamp)
        return questionAge >= 0 && questionAge <= 180
    }

    private static func wordCount(in text: String) -> Int {
        SpeechTranscriptBuffer.wordExpression.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }
}
