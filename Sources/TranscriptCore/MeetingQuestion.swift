import Foundation

public enum QuestionCategory: String, CaseIterable, Codable, Sendable {
    case repositoryCode = "repository_code"
    case knowledgeBase = "knowledge_base"
    case meetingNotes = "meeting_notes"
    case web, conversation, general, uncertain

    public var title: String {
        switch self {
        case .repositoryCode: return "Repository"
        case .knowledgeBase: return "Knowledge base"
        case .meetingNotes: return "Meeting notes"
        case .web: return "Web"
        case .conversation: return "This meeting"
        case .general: return "General knowledge"
        case .uncertain: return "Choose a source"
        }
    }
    public var symbol: String {
        switch self {
        case .repositoryCode: return "chevron.left.forwardslash.chevron.right"
        case .knowledgeBase: return "books.vertical"
        case .meetingNotes: return "doc.text"
        case .web: return "globe"
        case .conversation: return "text.bubble"
        case .general: return "lightbulb"
        case .uncertain: return "arrow.triangle.branch"
        }
    }
    public var lookupStatus: String {
        switch self {
        case .repositoryCode: return "Checking code references…"
        case .knowledgeBase: return "Searching your knowledge base…"
        case .meetingNotes: return "Checking this meeting’s notes…"
        case .web: return "Preparing a public web search…"
        case .conversation: return "Checking the meeting transcript…"
        case .general: return "Checking notes…"
        case .uncertain: return "Choosing the right source…"
        }
    }
}

public struct QuestionJudgment: Equatable, Sendable {
    public var text: String
    public var category: QuestionCategory
    public var probability: Double
    public init(text: String, category: QuestionCategory, probability: Double) {
        self.text = text; self.category = category; self.probability = probability
    }
}

public struct MeetingQuestion: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var segmentID: UUID
    public var text: String
    public var category: QuestionCategory
    public var timestamp: Date
    public var resolved: Bool
    public init(id: UUID = UUID(), segmentID: UUID, text: String, category: QuestionCategory,
                timestamp: Date, resolved: Bool = false) {
        self.id = id; self.segmentID = segmentID; self.text = text
        self.category = category; self.timestamp = timestamp; self.resolved = resolved
    }
}

public enum QuestionSpans {
    /// Keep original words. Jev selects spans; it never generates the question text.
    public static func candidates(in text: String) -> [String] {
        let bounded = String(text.prefix(6000))
        var spans: [String] = []
        var tailStart: String.Index?
        bounded.enumerateSubstrings(in: bounded.startIndex..<bounded.endIndex, options: .bySentences) { value, range, _, _ in
            if let value {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    if spans.count == 7 { tailStart = range.lowerBound }
                    spans.append(trimmed)
                }
            }
        }
        if spans.isEmpty, !bounded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            spans = [bounded.trimmingCharacters(in: .whitespacesAndNewlines)]
        }
        // Keep the tail represented without allowing long recognition chunks to grow the API request.
        if spans.count > 8, let tailStart {
            spans = Array(spans.prefix(7)) + [String(bounded[tailStart...]).trimmingCharacters(in: .whitespacesAndNewlines)]
        }
        return spans
    }
    public static func detectionThreshold(for text: String) -> Double {
        let explicit = text.contains("?") || text.range(of: #"\b(what|which|who|whose|how|when|where|why)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        return explicit ? 0.65 : 0.8
    }
    static func normalized(_ text: String) -> String {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }
}
