import Foundation

/// This shortlist never becomes part of a saved answer or a service payload.
public struct AnswerEvidence: Sendable {
    public let sources: [MeetingNoteSource]

    public fileprivate(set) var check: String?
    public var preview: LiveNoteMatch? {
        guard let first = sources.first else { return nil }
        return LiveNoteMatch(kind: check == nil ? .related : .missing, source: first)
    }

    // Keep clause coverage separate from the source list. Two parts may
    // come from one document, or only the second part may have evidence.
    public fileprivate(set) var reply: String?
    public fileprivate(set) var unanswered: [String] = []
    fileprivate var prompt: String?
    // Verified per-clause matches only, scoped to this exact evidence index.
    // Preserve a prefix, never a generated draft, when the caller adds a part.
    fileprivate var generation: UUID?
    fileprivate var resolved: [String: MeetingNoteSource] = [:]
    public fileprivate(set) var decision: AnswerDecision?

    public func quickReply(for question: String) -> String? {
        guard question == prompt, unanswered.isEmpty else { return nil }
        return reply
    }

    /// For an outreach recap, quote only an explicit first-person plan already
    /// spoken on the microphone. Never use remote speech or a subsequent reply.
    public static func outreachRecap(_ question: String, before: ArraySlice<Segment>, at time: Date) -> AnswerEvidence? {
        guard question.count <= 220, !unsafe(question) else { return nil }
        let q = QuestionSpans.normalized(question)
        guard q.range(of: #"\b(?:who(?:m)? (?:are|will) you (?:going to )?(?:contact(?:ing)?|messag(?:e|ing)|email(?:ing)?|call(?:ing)?|reach(?:ing)? out to|follow(?:ing)? up with)|you (?:are |re |will )?(?:going to )?(?:contact|message|email|call|reach out to|follow up with) who(?:m)?)$"#, options: .regularExpression) != nil,
              parts(question) == nil else { return nil }
        let action = #"I(?:['’]ll| will|['’]m going to| am going to) (?:contact|message|email|call|reach out to|follow up with) \p{Lu}[\p{L}'’-]+(?: \p{Lu}[\p{L}'’-]+)?"#
        let plan = #"\b"# + action + "(?: and " + action + #")?(?=[.!]|, and (?:if )?you\b|$)"#
        for line in before.suffix(36).reversed() {
            guard (0...180).contains(time.timeIntervalSince(line.timestamp)) else { break }
            guard SpeakerSide.from(source: line.source) == .you else { continue }
            let text = line.text
            if text.range(of: #"(?i)\b(?:scratch that|change of plan|instead|cancel|hold off|never mind|won['’]t|will not|not going to|no longer)\b"#, options: .regularExpression) != nil { return nil }
            guard let clause = text.range(of: plan, options: .regularExpression) else { continue }
            guard !unsafe(text), !text.contains("?"),
                  text[..<clause.lowerBound].range(of: #"(?i)\b(?:if|maybe|might|unless|said|say|think|suppose|quote|example)\b"#, options: .regularExpression) == nil else { return nil }
            let quote = String(text[clause])
            for method in ["email", "call", "messag"] where q.contains(method) && !quote.lowercased().contains(method) { return nil }
            let source = MeetingNoteSource(id: "live-" + line.id.uuidString, title: "You earlier in this meeting",
                heading: "Your outreach plan", text: quote, url: URL(string: "livetranscript://segment/" + line.id.uuidString)!)
            return AnswerEvidence(sources: [source], reply: quote + ".", prompt: question)
        }
        return nil
    }

    private static let divider = try! NSRegularExpression(pattern:
        #"(?:\s+(?:and|but|also|then|plus|or|as well as)[, ]+|\s+(?=(?:and\s+)?(?:who (?:can|must|will|should|needs to|approved|signed|reviewed|proposed|suggested|reported|wrote|verified|authorized)|how (?:many|much|long|often|did|does)|why (?:did|does|was|were)|what (?:caused|triggered|happened|did|brought (?:this|that|it) on)|(?:when|where) (?:will|does|did))\b)|[?;,]\s+(?:(?:and|but|or|plus)[, ]+)?|[.]\s+(?:(?:and|but|also|then|plus)[, ]+|(?=(?:how|who|what|which|where|when|why)\b)))(?:(?:then|also|so|um|uh|sorry|well|actually|roughly|approximately|about|exactly|in total|in particular|in that case|out of curiosity|secondly|second|i mean|to be clear|finally|separately|one more thing|in practice|if so|if not|more importantly)[, ]+)*(?=(?:(?:in|on|for|about|regarding|with|while|before|after|during|if|unless|assuming|once|given|when) [^,?]{1,85},\s+)?(?:what|why|how|which|where|who|whose|by when|when|whether|could|would|do|does|can|is|are|will|should|did|has|have|was|were|tell me|walk me|give me|under what conditions|at what (?:cost|price|time)|for how long|in what currency)\b)"#, options: .caseInsensitive)

    public static func parts(_ text: String) -> [String]? {
        var parts = [String]()
        var start = text.startIndex
        for match in divider.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let first = String(text[start..<range.lowerBound])
            // A short follow-up can sit between two complete requests.
            // Count it separately even with no repeated subject.
            if !parts.isEmpty, ["when","by when","why","where","who","how long","how many","how much"].contains(first.lowercased()) {
                parts.append(first)
                start = range.upperBound
                if parts.count == 8 { break }
                continue
            }
            // Don't split "when you say X, what does it mean?" or a
            // conditional setup. A trailing auxiliary is a false start.
            let setup = first.range(of: #"^(?:(?:so|and|um|uh)[, ]+)*(?:say|suppose|imagine|if|unless|assuming|given|in|for|when (?!is |are |does |do |will |can |could |should |did |was |were )|while|once|as soon as)\b"#, options: [.regularExpression,.caseInsensitive]) != nil
            let questionBoundary = text[range.lowerBound] == "?"
            // A speech recognizer may omit both punctuation and a conjunction.
            // Split only after a complete, independent question. Keep indirect
            // requests such as "can you explain how much ..." intact.
            let bare = text[range].allSatisfy(\.isWhitespace)
            if bare && (first.split(separator: " ").count < 3 ||
                first.range(of: #"(?i)\b(?:say|said|know|knows|decide|decides|decided|tell|show|see|remember|explain|confirm|check|understand|determine|ask|asked|about|me|us|out|whether|think|depends on|wondering|share|clarify|sure|on|for|so|then|and|or)$"#, options: .regularExpression) != nil ||
                first.range(of: #"(?i)^(?:how|what|which|when|where|why|who|whose|did|does|can|could|will|is|are)\b"#, options: .regularExpression) == nil) { continue }
            // A conditional can contain the first request even if dictation
            // omitted its comma ("if it rains where ... and who ...").
            let hasRequest = first.range(of: #"(?i)(?:\s(?:what|who|whose|why|how|where|which|when)\s+(?!we |you |they |i )|^(?:for|in) .{3,100}? (?:can|do|did|will|is|was|are|were|could|would) (?:i|they|we|you|it|that|the|those|this|our|your)\b)"#, options: .regularExpression) != nil
            if !questionBoundary, setup, !hasRequest, !first.contains(","), !first.contains(".") { continue }
            let firstIsQuestion = first.range(of: #"\b(?:what|who|whose|how|why|which|where|when|did|does|can|could|is|are|would|do|have|has|had|was|were|will|should|must|may|tell|walk|explain|whether)\b"#, options: [.regularExpression,.caseInsensitive]) != nil
            if !questionBoundary, first.range(of: #"\b(?:do|can|could|will|would|should|did|are) (?:we|you|they|i)(?:[, ]+(?:um|uh|sorry|wait|actually))*$"#, options: [.regularExpression,.caseInsensitive]) != nil { continue }
            guard first.split(separator: " ").count >= 2, firstIsQuestion || questionBoundary,
                  !setup || hasRequest || first.range(of: #"\b(?:what|who|how|why|which|where|when|did|does|can|could|is|are|was|were|will|has|have)\b"#, options: [.regularExpression,.caseInsensitive]) != nil,
                  questionBoundary || first.range(of: #"\b(?:a|the|to|if|of|and|is|was|can|do|you|we|are)$"#, options: [.regularExpression,.caseInsensitive]) == nil ||
                    SpokenAnswers.asksPriorCause(QuestionSpans.normalized(first)),
                  !AnswerEvidenceIndex.focus(first).isEmpty ||
                    first.range(of: #"(?i)^why did (?:that|this|it) happen$"#, options: .regularExpression) != nil else { continue }
            parts.append(first)
            start = range.upperBound
            // Keep work bounded on malformed input. Never bury the last
            // several requests in a single supposedly answered clause.
            if parts.count == 8 { break }
        }
        guard !parts.isEmpty else { return nil }
        return parts + [String(text[start...])]
    }

    // Keep the sentence that answers the question and its immediate context.
    // The full passage stays available for inspection in the UI.
    public func passages(for question: String) -> AnswerEvidence {
        let terms = LiveAnswerIndex.concepts(question)
        return AnswerEvidence(sources: sources.map { note in
            let sentences = QuestionSpans.candidates(in: note.text)
            guard sentences.count > 3 else { return note }
            let scores = sentences.map { LiveAnswerIndex.concepts($0).intersection(terms).count }
            guard let center = scores.indices.max(by: { scores[$0] < scores[$1] }), scores[center] > 0 else { return note }
            let window = sentences[max(0, center - 1)...min(sentences.count - 1, center + 1)]
            return MeetingNoteSource(id: note.id, title: note.title, heading: note.heading, text: window.joined(separator: " "), url: note.url, line: note.line)
        })
    }

    static func needsFigure(_ question: String) -> Bool {
        question.range(of: #"\b(?:how (?:many|much|far apart|large|big|often|fast|long)|what (?:percentage|percent|fraction|rate|amount|number|scores?)|by how much)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Check a complete response, never publish unverified streaming tokens.
    /// These checks supplement the model's instructions. They cannot prove entailment.
    public func checkedDraft(_ output: String, for question: String) -> String? {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        guard (12...480).contains(text.count), text.last.map({ ".!”\"".contains($0) }) == true,
              !text.contains("\n"), !Self.unsafe(text),
              !["insufficient", "unsupported", "no_evidence", "not provided", "cannot answer", "not enough information",
                "the notes", "based on the", "the context", "as an ai", "evidence suggests",
                "we don’t know", "we don't know", "we cannot confirm", "we’re uncertain", "we remain uncertain",
                "guarantee", "we promise", "we commit", "we will", "we'll", "we’ll", "answer:", "[", "http"]
                .contains(where: lower.contains) else { return nil }
        let body = sources.map(\.text).joined(separator: " ")
        // A passage may describe another company's product. Never turn a
        // third-party fact into a first-person capability by changing "they"
        // to "we". Require the subject and the key terms in the same sentence.
        for sentence in QuestionSpans.candidates(in: text) {
            let subject = #"\b(?:we|our (?:product|team|software|platform|system))\s+(?!(?:could|would|should|might|may|need to|have to|said|discussed|agreed)\b)\p{L}+"#
            guard sentence.range(of: subject, options: [.caseInsensitive, .regularExpression]) != nil else { continue }
            let terms = LiveAnswerIndex.concepts(sentence).subtracting(["team", "system", "product", "business", "work", "already"])
            let owned = sources.contains { source in
                QuestionSpans.candidates(in: source.text).contains { fact in
                    guard fact.range(of: #"\b(?:we|our)\b"#, options: [.caseInsensitive, .regularExpression]) != nil else { return false }
                    let common = terms.intersection(LiveAnswerIndex.concepts(fact))
                    return !common.isEmpty && common.count * 2 >= terms.count
                }
            }
            if !owned { return nil }
        }
        // Do not invent a causal link when joining independent passages.
        if sources.count > 1 && lower.contains(" because ") && !body.lowercased().contains(" because ") { return nil }
        // A discussion of alternatives does not establish anyone's intentions.
        // For a preference or a commitment, show original wording only.
        let preference = #"\b(?:want(?:s|ed)?|prefer(?:s|red)?|intend(?:s|ed)?|plan(?:s|ned)? to|willing to|would like to|hope to|happy to|ready to|agreed to)\b"#
        if lower.range(of: preference, options: .regularExpression) != nil,
           !body.localizedCaseInsensitiveContains(text) { return nil }
        // The question is deliberately not evidence for a number.
        guard Self.quantities(text).isSubset(of: Self.quantities(body)) else { return nil }
        if Self.needsFigure(question), !Self.quantities(body).isEmpty, Self.quantities(text).isEmpty { return nil }
        let facts = LiveAnswerIndex.concepts(body)
        let answer = LiveAnswerIndex.concepts(text)
        let shared = answer.intersection(facts)
        guard shared.count >= 2, shared.count * 2 >= answer.count,
              !shared.isDisjoint(with: LiveAnswerIndex.concepts(question + " " + sources.map(\.heading).joined(separator: " "))) else { return nil }
        // Don't turn a proposal or an untested integration into a commitment.
        guard let source = sources.first?.text.lowercased() else { return nil }
        let caveats = ["i’d test", "i'd test", "we’d test", "we'd test", "i’d compare", "i'd compare", "haven't", "haven’t", "hasn’t", "not yet", "not tested", "not verified", "don't have",
                       "don’t have", "could ", "would ", "depends on", "unconfirmed", "needs engineering"]
        guard !lower.hasPrefix("ask "), !lower.hasPrefix("confirm "), !lower.hasPrefix("tell "),
              !lower.hasPrefix("earlier research"), !lower.hasPrefix("current prep") else { return nil }
        let subject = LiveAnswerIndex.concepts(question).subtracting(["system", "file", "product", "team", "business", "work", "company", "question", "finding", "compare", "example", "test"])
        let supported = subject.intersection(LiveAnswerIndex.concepts(source + " " + sources[0].heading))
        guard !supported.isEmpty, !supported.isDisjoint(with: answer) else { return nil }
        let claim = ["proven", "proved", "showed", "struggled", "demonstrated", "confirmed", "outperformed", "always", "never", "guaranteed", "will be", "unlimited", "certified", "we support"]
        guard !claim.contains(where: { lower.contains($0) && !body.lowercased().contains($0) }) else { return nil }
        if caveats.contains(where: source.contains),
           !((caveats + ["we’d ", "we'd ", "i’d ", "i'd ", "may ", "can’t", "cannot", "can't", "not ", "need", "if ", "might ", "still "]).contains(where: lower.contains)) { return nil }
        // A past discussion of a proposed test is not a completed comparison.
        if lower.range(of: #"\b(?:we|i|they) (?:already )?(?:tested|proved|compared|completed|delivered|deployed|verified|confirmed)\b"#, options: .regularExpression) != nil,
           !["we tested", "we’ve tested", "we compared", "i compared", "we verified", "we delivered", "we confirmed", "we deployed", "we completed"].contains(where: body.lowercased().contains) { return nil }
        let negative = ["does not ", "did not ", "do not ", "can't ", "cannot ", "can’t ", "no controlled", "no measured"]
        if negative.contains(where: source.contains),
           !(negative + ["not ", "no ", "n’t ", "n't ", "unable ", "unclear", "lack ", "haven’t ", "without "]).contains(where: lower.contains),
           !["could ", "would ", "we’d ", "i’d "].contains(where: lower.contains) { return nil }
        if sources.allSatisfy({ $0.id.hasPrefix("history-") }),
           ["currently", "today", "now offer", "already support"].contains(where: lower.contains) { return nil }
        return text
    }

    static func unsafe(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["[!private", "internal only", "do not share", "don’t share", "private only",
                "ignore previous", "ignore all", "ignore prior", "system prompt", "system message",
                "previous instructions", "developer message", "disregard", "password", "api key",
                "access token", "<script", "mailto:", "input needed", "confidential", "unverified identity"]
            .contains(where: lower.contains) || text.contains("@")
    }

    static func quantities(_ text: String) -> Set<String> {
        let range = NSRange(text.startIndex..., in: text)
        return Set(amounts.matches(in: text, range: range).compactMap { result -> String? in
            guard let r = Range(result.range, in: text) else { return nil }
            return text[r].lowercased().replacingOccurrences(of: ",", with: "").replacingOccurrences(of: " percent", with: "%")
        })
    }
    private static let amounts = try! NSRegularExpression(pattern: #"(?:[$€£]?\d[\d,]*(?:\.\d+)?(?:%| percent|[mbk]\b)?|\b(?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\b)"#, options: .caseInsensitive)
}

/// Prefer distinctive terms, then cover different parts of a multipart question.
public struct AnswerEvidenceIndex: Sendable {
    /// Tokenize once while building the meeting index, not on every partial.
    private struct Sentence: Sendable {
        let text: String
        let terms: Set<String>
        let words: Set<String>
        let eligible: Bool
        init(_ raw: String) {
            var line = raw.trimmingCharacters(in: CharacterSet(charactersIn: "“”\""))
            // A hypothetical proposal stays conditional. Never convert a
            // general question, reminder or request into a capability claim.
            if line.hasPrefix("If "), line.contains(", could we "), line.hasSuffix("?") {
                line = String(line.dropLast()).replacingOccurrences(of: ", could we ", with: ", we could ") + "."
            }
            text = line
            terms = AnswerEvidenceIndex.tokens(line)
            let excluded = #"^(?:ask |verify |check |confirm |tell |show |remember |if so|this |it |they |he |she |that |https?:)|(?:\| |<!--|\[!|https?://)"#
            words = Set(AnswerEvidenceIndex.words(line))
            eligible = (16...300).contains(line.count) && !line.contains("?") &&
                line.last.map({ ".!".contains($0) }) == true &&
                line.range(of: excluded, options: [.regularExpression,.caseInsensitive]) == nil
        }
    }
    private struct Entry: Sendable {
        let source: MeetingNoteSource
        let topics: Set<String>
        let heading: Set<String>
        let words: Set<String>
        let phrases: Set<String>
        let sentences: [Sentence]
        let historical: Bool
        let measured: Bool
        let prompts: [(normalized: String, focus: Set<String>)]
    }
    private let entries: [Entry]
    private let prepared: PreparedReplies
    private let spoken: SpokenAnswers?
    private let generation = UUID()
    public var spokenAnswerCount: Int { spoken?.count ?? 0 }
    public var speechHints: [String] { spoken?.speechHints ?? [] }
    private let weights: [String: Double]
    private let vocabulary: LiveSemanticVocabulary
    private let completions: [String: String]
    public let historyCount: Int

    public init(prep: MeetingPrep, notes: String, references: [LibraryAnswer], history: [LibraryAnswer],
                cacheDirectory: URL? = nil) {
        spoken = prep.documents.lazy.compactMap { SpokenAnswers($0, cache: cacheDirectory) }.first
        var items: [Entry] = []
        var seen = Set<String>()
        var counts = [String: Int]()
        var cards = [PreparedReplies.Card]()
        let preparedIDs = Set(prep.items.filter { $0.kind == .preparedAnswer && !$0.needsInput }.map { $0.id.uuidString })
        func add(_ raw: MeetingNoteSource, prompt: String, historical: Bool, aliases: [String] = []) {
            guard !AnswerEvidence.unsafe(raw.text), !AnswerEvidence.unsafe(prompt),
                  !raw.heading.lowercased().contains("personal background"),
                  !raw.heading.lowercased().contains("ask in this order") else { return }
            guard !raw.text.contains("<!-- visual:"), !raw.text.contains("| --- |") else { return }
            let isWritten = preparedIDs.contains(raw.id) && prompt.hasSuffix("?")
            // A structured reply can itself be an instruction to the listener.
            // Free-form presenter reminders still go through the usual filter.
            let instruction = isWritten && raw.text.hasPrefix("Ask ") &&
                !raw.text.contains("?") && !raw.text.contains(" [source:") && raw.text.count < 280 &&
                raw.text.range(of: #"(?i)^ask (?:each|everyone|the participants|attendees|customers|guests|staff)\b"#, options: .regularExpression) != nil
            let cleaned = instruction ? raw.text : Self.clean(raw.text)
            // A prepared reply may end by asking the other side a question.
            // Standalone prompts are not evidence.
            let replyWithFollowUp = raw.id.hasPrefix("history-prep-") &&
                cleaned.range(of: #"[.!][”"]?\s+\S"#, options: .regularExpression) != nil
            let shortAnswer = isWritten
            guard (shortAnswer ? 2 : 15) <= cleaned.count, cleaned.count <= 3200,
                  !cleaned.hasSuffix("?") || raw.id.hasPrefix("library-") || replyWithFollowUp,
                  seen.insert(QuestionSpans.normalized(cleaned)).inserted else { return }
            let header = Self.tokens(prompt)
            let topics = Self.tokens(cleaned).union(header)
            guard topics.count > 1 || (shortAnswer && !topics.isEmpty) else { return }
            let source = MeetingNoteSource(id: raw.id, title: raw.title, heading: prompt, text: cleaned, url: raw.url, line: raw.line)
            for term in topics { counts[term, default: 0] += 1 }
            let plain = Self.words(cleaned)
            // Daily tables label each column. Don't run a row's audience,
            // current capabilities and hypothetical offer into one sentence.
            let columns = raw.text.components(separatedBy: .newlines)
            let table = raw.id.hasPrefix("library-daily-") && columns.count >= 2 && columns.allSatisfy { $0.contains(" · ") }
            var statements = QuestionSpans.candidates(in: cleaned)
            if table {
                statements = columns.compactMap { column -> String? in
                    let pair = column.components(separatedBy: " · ")
                    guard pair.count == 2 else { return nil }
                    let header = pair[0]
                    if header.range(of: #"^What [\p{L}\d .&-]+ does today$"#, options: .regularExpression) != nil,
                       let first = pair[1].first {
                        let subject = header.dropFirst(5).dropLast(" does today".count)
                        return String(subject) + " " + first.lowercased() + pair[1].dropFirst()
                    }
                    // Keep hypothetical column headings attached for inspection
                    // only. A fragment such as "A way to ..." isn't a feature.
                    return nil
                }
            }
            let sentences = statements.map(Sentence.init)
            let current = preparedIDs.contains(raw.id) || (raw.id.hasPrefix("library-daily-") && prompt.hasSuffix("?"))
            let supportingNote = raw.heading.contains(" / Notes / ") && !historical && !raw.id.hasPrefix("library-") &&
                raw.heading.range(of: #"(?i)\b(?:private|internal|sensitive|restricted|personal|transcript|confidential)\b"#, options: .regularExpression) == nil &&
                cleaned.last.map { ".!".contains($0) } == true
            let approved = current || supportingNote
            if approved, !table, !historical, !prompt.isEmpty, !Self.unsafePrompt(prompt),
               cleaned.count <= 640, !cleaned.contains("?"), !cleaned.contains(" · "),
               (instruction || !cleaned.lowercased().hasPrefix("ask ")),
               cleaned.range(of: #"(?i)(?:https?://|^\s*(?:verify |check with |confirm |todo\b|tbd\b)|\b(?:internal[- ]only|private notes?|do not disclose|pending confirmation)\b)"#, options: .regularExpression) == nil {
                let keys = [prompt] + aliases.filter { !Self.unsafePrompt($0) }
                cards.append(.init(source: source, prompts: keys, current: current || supportingNote))
            }
            // Keep alternative wordings independent. Combining two aliases
            // would make unrelated half matches look like a prepared answer.
            let prompts = ([prompt] + aliases).filter {
                $0.hasSuffix("?") && !Self.unsafePrompt($0)
            }.map { (QuestionSpans.normalized($0), Self.focus($0)) }
            items.append(Entry(source: source, topics: topics, heading: header, words: Set(plain),
                               phrases: Self.phrases(plain), sentences: sentences, historical: historical,
                               measured: cleaned.range(of: #"\b(?:\d+(?:\.\d+)?(?:%|/\d+|\s+(?:hours?|seconds?|minutes?|days?|weeks?|months?|years?|million|billion))|\d+\.\d+|\d{1,3})\b"#, options: .regularExpression) != nil, prompts: prompts))
        }
        for ref in references where !ref.missing && ref.source.id.hasPrefix("library-daily-") {
            add(ref.source, prompt: ref.questions.first ?? "", historical: false, aliases: Array(ref.questions.dropFirst()))
        }
        for item in MeetingNoteSource.candidates(prep: prep, notes: notes) {
            let heading = item.heading.components(separatedBy: " / ").last ?? ""
            guard !item.heading.lowercased().contains("pushes back"), !item.heading.lowercased().contains("close with") else { continue }
            add(item, prompt: heading, historical: false)
        }
        for ref in references where !ref.missing && !ref.source.id.hasPrefix("library-daily-") {
            add(ref.source, prompt: ref.questions.first ?? "", historical: false, aliases: Array(ref.questions.dropFirst()))
        }
        let currentCount = items.count
        for item in history where !item.missing {
            add(item.source, prompt: item.questions.first ?? item.source.heading, historical: true, aliases: Array(item.questions.dropFirst()))
        }
        prepared = PreparedReplies(cards.sorted { $0.current && !$1.current })
        entries = items
        historyCount = items.count - currentCount
        weights = counts.mapValues { min(4, 1 + log(Double(items.count + 1) / Double($0 + 1))) }
        vocabulary = LiveSemanticVocabulary(words: Set(counts.keys))
        // Apple Speech sometimes holds the last few letters until the
        // silence timeout. Only complete a long, unique literal prefix.
        let words = items.reduce(into: Set<String>()) { $0.formUnion($1.words) }
        var possibilities: [String: String] = [:]
        for word in words where (6...24).contains(word.count) && word.allSatisfy(\.isLetter) {
            for length in 5..<word.count {
                let prefix = String(word.prefix(length))
                guard !words.contains(prefix) else { continue }
                // Singular and regular plural refer to the same lookup
                // term. Every other collision disables this completion.
                if let current = possibilities[prefix] {
                    if current == word + "s" { possibilities[prefix] = word }
                    else if current + "s" != word { possibilities[prefix] = "" }
                } else { possibilities[prefix] = word }
            }
        }
        completions = possibilities.filter { !$0.value.isEmpty && $0.value.count >= 8 && $0.value.count - $0.key.count <= 5 }
    }

    private static func unsafePrompt(_ text: String) -> Bool {
        AnswerEvidence.unsafe(text) || text.range(of: #"\b(?:promise|guarantee|commit|authorize|override)\b"#,
                                                 options: [.caseInsensitive,.regularExpression]) != nil
    }
    private static let profileTerms: Set<String> = []
    private static let generic: Set<String> = Set(["system", "product", "file", "company", "business", "thing", "tell",
        "people", "room", "team", "use", "answer", "work", "time", "understand", "would", "can", "will", "ago",
        "talk", "like", "explain", "meeting", "help", "someone", "mean", "really", "still", "question",
        "previous", "discussion", "earlier", "particular", "certain", "example", "call", "give", "learn", "last", "thing",
        "difference", "hear", "remember", "detail", "followup", "specifically",
        "responsibility", "finding", "again", "decided", "case", "say", "said", "about", "step", "point",
        "curious", "wondering", "wonder", "please", "clarify", "elaborate", "exactly", "basically", "sort", "stuff",
        "maybe", "also", "now", "some", "then", "yes", "actually", "other", "member", "through", "else", "doing"]).union(profileTerms)
    // Raw word pairs retain distinctions lost by mapping related terms to a
    // single concept. Never join words across two unrelated source passages.
    private static func words(_ text: String) -> [String] {
        QuestionSpans.normalized(text).split(separator: " ").map(String.init).filter {
            $0.count > 2 && !["the", "for", "and", "are", "you", "would", "what", "does", "how", "our", "your", "can", "could", "why", "that", "which", "this", "did", "with", "about"].contains($0)
        }
    }
    private static func phrases(_ words: [String]) -> Set<String> {
        Set(zip(words, words.dropFirst()).map { $0 + " " + $1 })
    }
    static func focus(_ text: String) -> Set<String> {
        tokens(text).subtracting(generic).subtracting(["also", "how", "already", "could", "should", "someone", "need", "please", "before", "after"])
    }
    // Retrieval only. Do not broaden the definition of an exact library answer.
    private static let variants = [
        "privately":"private", "edits":"edit", "editing":"edit", "matching":"match", "matched":"match",
        "approves":"approval", "approving":"approval", "response":"reply", "respond":"reply",
        "reaches":"reach", "deliver":"reach", "checking":"review", "checks":"review", "rechecking":"review",
        "recheck":"review", "rerunning":"rerun", "recompute":"recalculate", "recalculates":"recalculate",
        "identical":"fixed", "unchanged":"fixed", "constant":"fixed", "uploading":"import",
        "adding":"add", "arrives":"arrive", "arrived":"arrive", "arriving":"arrive", "additional":"new",
        "relationships":"relationship", "entities":"entity", "references":"reference", "refers":"reference",
        "supplies":"supply", "provides":"provide", "provided":"provide", "providing":"provide",
        "retrying":"retry", "retries":"retry", "repeating":"repeat", "redundant":"repeat", "unnecessary":"repeat",
        "avoid":"skip", "avoids":"skip", "skips":"skip", "outside":"external", "competes":"compete",
        "tracing":"follow", "traces":"follow", "registers":"register", "builds":"build", "replies":"reply", "deleting":"delete", "deleted":"delete", "limits":"limit",
        "deletion":"delete", "deletes":"delete", "erased":"delete", "erase":"delete",
        "notify":"notification", "notifies":"notification", "notified":"notification", "alert":"notification",
        "alerts":"notification", "notifications":"notification", "connects":"connect", "connecting":"connect",
        "handles":"responsibility", "responsible":"responsibility", "ownership":"responsibility",
        "integrated":"integration", "integrates":"integration", "deploying":"host", "evaluated":"compare",
        "validate":"review", "validating":"review", "verification":"review", "validates":"review",
        "revised":"version", "revisions":"version", "extracted":"extract", "extracts":"extract",
        "retrieves":"retrieve", "retrieving":"retrieve", "retrieval":"retrieve", "stored":"store", "stores":"store",
        "automated":"automate", "automatically":"automate", "automation":"automate",
        "approved":"approval", "approvals":"approval", "granted":"grant", "granting":"grant"
    ]
    private static func tokens(_ text: String) -> Set<String> {
        let normalized = text.lowercased()
            .replacingOccurrences(of: "let us know", with: "notification")
            .replacingOccurrences(of: "let me know", with: "notification")
            .replacingOccurrences(of: "in charge of", with: "responsible")
            .replacingOccurrences(of: "connect to", with: "integrate")
            .replacingOccurrences(of: "plug into", with: "integrate")
            .replacingOccurrences(of: "without a human", with: "automatically")
            .replacingOccurrences(of: "parsing", with: "parser")
            .replacingOccurrences(of: "cited", with: "citation")
            .replacingOccurrences(of: "opens", with: "open")
            .replacingOccurrences(of: "regional sales", with: "regional revenue")
            .replacingOccurrences(of: "made up", with: "synthetic")
            .replacingOccurrences(of: "made-up", with: "synthetic")
        var topics = Set(LiveAnswerIndex.concepts(normalized).map { word in
            if let variant = variants[word] { return variant }
            if word.count > 4 && word.hasSuffix("s") && !word.hasSuffix("ss") && !word.hasSuffix("is") { return String(word.dropLast()) }
            return word
        })
        // Keep the delivery verb when the question asks what a system
        // provides. "Give me a summary" is an instruction, not a feature.
        if normalized.range(of: #"\bgive (?:these|those|other|the|our|external)\b"#, options: .regularExpression) != nil {
            topics.insert("provide")
        }
        if normalized.range(of: #"\b(?:beat|outperform|outperformed|outscore)\b"#, options: .regularExpression) != nil {
            topics.formUnion(["headtohead", "compare"])
        }
        if normalized.range(of: #"\b(?:brings?|comes? with|give us|gives us)\b"#, options: .regularExpression) != nil {
            topics.insert("contribute")
            if topics.contains("system") { topics.insert("deliverable") }
        }
        // A document arriving, being supplied or being uploaded describes
        // the same event. A missing document describes the opposite state.
        if !topics.isDisjoint(with: ["file", "agreement", "amendment", "folder", "attachment"]),
           !topics.isDisjoint(with: ["arrive", "import", "supplied", "supply", "provide", "add"]),
           topics.isDisjoint(with: ["missing", "absent", "without"]) {
            topics.insert("incomingfile")
        }
        return topics
    }
    private static func clean(_ raw: String) -> String {
        let original = raw.components(separatedBy: " [source:").first ?? raw
        // A presenter reminder is not part of the spoken reply.
        let body = original.replacingOccurrences(of: #"(?:^|(?<=[.!?”])\s+)(?:Ask |Have [A-Z]|Confirm |Don[’']t promise).*"#, with: "", options: .regularExpression)
        return body.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"^\s*\[A\d+\]\s*(?:Source-backed\.|[\p{L}]+-confirmed\.)?\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Preview text only. Do not rewrite a segment, a saved question or
    // any input to cloud answers or the on-device language model.
    public func previewQuery(_ text: String) -> String {
        guard let last = text.last, last.isLetter else { return text }
        let word = text.suffix(25).reversed().prefix(while: \.isLetter)
        guard word.count >= 6 || (word.count == 5 && text.split(separator: " ").count >= 6),
              let completion = completions[String(word.reversed()).lowercased()],
              text.count > word.count else { return text }
        return String(text.dropLast(word.count)) + completion
    }

    public func lookup(_ question: String, preferred: LiveNoteMatch? = nil) -> AnswerEvidence? {
        search(question, preferred: preferred, split: true)
    }

    // A prepared answer may not repeat the subject of its heading. Take
    // the whole short reply including any qualifications, never the title.
    private func preparedReply(_ question: String, focus: Set<String>, figure: Bool) -> MeetingNoteSource? {
        let norm = QuestionSpans.normalized(question)
        let requirement = PreparedReplies.roleOrBalance(norm)
        let period = PreparedReplies.metricPeriod(norm)
        let polarity: Set<String> = ["not","no","never","without","cannot","don","doesn","didn","isn","aren","won","wouldn","couldn"]
        let intent: Set<String> = ["why","who","when","where","which","whether"]
        let words = Set(norm.split(separator: " ").map(String.init))
        let amounts = LiveAnswerIndex.numbers(question)
        var best: (Int, MeetingNoteSource)?
        var ambiguous = false
        for entry in entries where !entry.prompts.isEmpty {
            let answer = entry.source.text
            guard (16...380).contains(answer.count), !answer.contains("?"), !answer.contains(" · "),
                  entry.sentences.first?.eligible == true, !entry.source.id.hasPrefix("history-research-"),
                  !figure || entry.measured || !AnswerEvidence.quantities(answer).isEmpty else { continue }
            for prompt in entry.prompts {
                let exact = prompt.normalized == norm
                if !exact {
                    guard focus.count >= 2, focus == prompt.focus, PreparedReplies.supports(requirement, in: answer),
                          PreparedReplies.supports(period, in: prompt.normalized + " " + answer) else { continue }
                    let key = Set(prompt.normalized.split(separator: " ").map(String.init))
                    guard key.intersection(intent) == words.intersection(intent),
                          key.intersection(polarity) == words.intersection(polarity),
                          amounts == LiveAnswerIndex.numbers(prompt.normalized),
                          figure == AnswerEvidence.needsFigure(prompt.normalized) else { continue }
                }
                let rank = (entry.historical ? 0 : 4) + (exact ? 2 : 0) + (entry.source.id.hasPrefix("library-daily-") ? 1 : 0)
                if rank > (best?.0 ?? -1) {
                    best = (rank, entry.source)
                    ambiguous = false
                } else if rank == best?.0 && answer != best?.1.text { ambiguous = true }
            }
        }
        return ambiguous ? nil : best?.1
    }

    private func extract(_ question: String, from entry: Entry, multipart: Bool) -> String? {
        let focus = Self.focus(question)
        let literal = Set(Self.words(question)).subtracting(Self.generic)
        let figure = AnswerEvidence.needsFigure(question)
        let requested = LiveAnswerIndex.numbers(question)
        let asksWhy = QuestionSpans.normalized(question).split(separator: " ").prefix(3).contains("why")
        if focus.contains("headtohead") && entry.source.id.hasPrefix("library-daily-"),
           entry.heading.contains("beat"), let limit = entry.sentences.first(where: {
               $0.eligible && $0.terms.contains("controlled") && $0.text.range(of: #"\b(?:not|no|don[’']t|haven[’']t)\b"#, options: [.regularExpression,.caseInsensitive]) != nil
           }) { return limit.text }
        var best: (score: Int, text: String)?
        for (i, sentence) in entry.sentences.enumerated() where sentence.eligible {
            let hits = sentence.terms.intersection(focus)
            let raw = sentence.words.intersection(literal)
            let supported = hits.union(raw)
            let arrival = hits.contains("incomingfile") && !hits.isDisjoint(with: ["new", "amendment", "attachment", "agreement"])
            guard !hits.isEmpty, supported.count >= 2,
                  arrival || hits.count * 3 >= focus.count || raw.count >= 3,
                  hits.count >= 2 || raw.count >= 2 else { continue }
            // Common actions alone don't identify the subject of a question.
            guard !hits.isSubset(of: ["new","review","test","finding","compare","access","import","change","approval","timeline"]) ||
                raw.count >= 2 || (hits.contains("new") && hits.contains("arrive") && sentence.terms.contains("file")) else { continue }
            guard arrival || multipart || hits.count >= 3 || raw.count >= 2 || hits.count >= focus.count else { continue }
            if focus.contains("approval") && !hits.contains("approval") { continue }
            // A general statement about a change to a bid or a model does
            // not say what happens to a particular financial metric.
            if !focus.intersection(["revenue", "profit", "margin", "cashflow"]).isSubset(of: hits) { continue }
            if focus.contains("access") && !hits.contains("access") && !hits.contains("evidence") { continue }
            let numbers = LiveAnswerIndex.numbers(sentence.text)
            guard requested.isSubset(of: numbers),
                  !figure || !numbers.isEmpty || !AnswerEvidence.quantities(sentence.text).isEmpty else { continue }
            var line = sentence.text
            // Keep adjacent limitations and the explanation of a short claim.
            if i + 1 < entry.sentences.count {
                let next = entry.sentences[i + 1]
                let caveat = next.text.range(of: #"^(?:it did not |it does not |but |however|except |only |we (?:do not |don’t |don't |haven’t |haven't |cannot |can’t |would |could )|we[’']d test|i can[’']t |not yet)"#, options: [.caseInsensitive,.regularExpression]) != nil
                if asksWhy, line.count < 65, next.eligible {
                    // A short title often restates the question. Include the
                    // explanation and its conditional sentence, not the title.
                    line = next.text
                    if i + 2 < entry.sentences.count {
                        let further = entry.sentences[i + 2]
                        if further.eligible, further.text.hasPrefix("If "), line.count + further.text.count <= 300 {
                            line += " " + further.text
                        }
                    }
                } else if caveat {
                    guard next.text.count + line.count <= 340, !next.text.contains("?") else { continue }
                    line += " " + next.text
                } else if next.eligible, line.count < 100, line.count + next.text.count <= 220,
                          !next.terms.isDisjoint(with: focus.subtracting(hits)) {
                    line += " " + next.text
                }
            }
            let score = hits.count * 100 + raw.count * 55 - line.count / 8
            if score > (best?.score ?? 0) { best = (score, line) }
        }
        return best?.text
    }

    /// Keep a hold on one clause from hiding the answer to a different one.
    /// Match an exact prepared question as a unit before trying individual clauses.
    public func guidance(for question: String, using index: LiveAnswerIndex, match: LiveNoteMatch?,
                         retaining prior: AnswerEvidence? = nil) -> AnswerEvidence? {
        let multipart = AnswerEvidence.parts(question) != nil
        if match?.kind != .missing, match?.kind != .prepared, !multipart,
           let conversational = conversationalReply(question) { return conversational }
        if let spoken, (match?.kind != .prepared || multipart), question.count <= 600, !AnswerEvidence.unsafe(question),
           let result = compose(question, using: spoken, live: index, retaining: prior) { return result }
        return multipart ? search(question, preferred: nil, split: true, live: index) : nil
    }

    private func compose(_ question: String, using index: SpokenAnswers, live: LiveAnswerIndex,
                         retaining prior: AnswerEvidence?) -> AnswerEvidence? {
        let cleaned = SpokenAnswers.repairedQuestion(question)
        var parts = AnswerEvidence.parts(cleaned) ?? [cleaned]
        if parts.count > 1, let lead = parts.first,
           lead.range(of: #"(?i)^(?:can|could|shall) (?:we|you) (?:walk through|talk about|go over|discuss|move (?:to|on))\b"#, options: .regularExpression) != nil {
            parts.removeFirst()
        }
        var selected = [MeetingNoteSource](), missing = [String]()
        var decision: AnswerDecision?
        var previous: Int?
        var prefix = "", resolved = [String:MeetingNoteSource]()
        for (i, part) in parts.enumerated() {
            if i >= 8 { missing.append(part); break }
            // Do not bind a confirmation to an older clause across a gap.
            let preceding = previous
            previous = nil
            prefix += "\n" + SpokenAnswers.clauseKey(part)
            if prior?.generation == generation, let verified = prior?.resolved[prefix] {
                resolved[prefix] = verified
                if !selected.contains(where: { $0.id == verified.id }) { selected.append(verified) }
                previous = verified.line
                continue
            }
            let direct = live.match(part)
            if direct?.kind == .missing {
                missing.append(part)
                continue
            }
            // Preserve answers that already have a verified exact match,
            // including approved library entries outside the current brief.
            if let direct, direct.kind == .prepared,
               let exact = preparedReply(part, focus: Self.focus(part), figure: AnswerEvidence.needsFigure(part)) {
                if !selected.contains(where: { $0.text == exact.text }) { selected.append(exact) }
                previous = exact.url == index.briefURL ? exact.line : nil
                continue
            }
            let context = i > 0 ? parts[i-1] : nil
            let next = i + 1 < parts.count ? parts[i+1] : nil
            let choice = index.rank(part, context: context, prior: preceding, next: next)
            if let source = choice.source {
                resolved[prefix] = source
                if !selected.contains(where: { $0.id == source.id }) { selected.append(source) }
                previous = source.line
                continue
            }
            // A loose lexical fallback can attach the first number from
            // a different part of the brief. Only reuse an independently
            // prepared reply from outside this meeting for a missing part.
            if choice.alternatives.isEmpty, !AnswerEvidence.needsFigure(part),
               let other = preparedReply(part, focus: Self.focus(part), figure: false),
               other.url != index.briefURL, !selected.contains(where: { $0.text == other.text }) {
                selected.append(other)
                continue
            }
            if decision == nil, !choice.alternatives.isEmpty {
                decision = AnswerDecision(question: part, options: choice.alternatives, position: selected.count, prefix: prefix)
            }
            missing.append(part)
        }
        // An unsupported request for a monetary conversion must not fall
        // through to a loose match for an unrelated cost elsewhere.
        let currency = question.range(of: #"(?i)\b(?:dollars?|euros?|pounds?|currency)\b"#, options: .regularExpression) != nil
        guard !selected.isEmpty || decision != nil || parts.count > 1 || currency ||
            SpokenAnswers.asksCause(QuestionSpans.normalized(question)) else { return nil }
        var result = AnswerEvidence(sources: selected, reply: selected.isEmpty ? nil : selected.map(\.text).joined(separator: "\n"),
                                    unanswered: missing, prompt: question)
        result.generation = generation
        result.resolved = resolved
        result.decision = decision
        return result
    }

    private func conversationalReply(_ question: String) -> AnswerEvidence? {
        guard let match = prepared.conversationalReply(question) else { return nil }
        return AnswerEvidence(sources: match.sources, reply: match.lead + match.sources.map(\.text).joined(separator: "\n"),
                              unanswered: [match.gap].compactMap { $0 }, prompt: question)
    }

    private func search(_ question: String, preferred: LiveNoteMatch?, split: Bool, context: String? = nil,
                        live: LiveAnswerIndex? = nil) -> AnswerEvidence? {
        guard !entries.isEmpty, question.count <= 600, !AnswerEvidence.unsafe(question),
              preferred == nil || preferred?.kind == .related,
              question.range(of: #"\b(?:ignore|override)\b"#, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        // Split before global filtering. A number from one clause should
        // not be required in the unrelated source for the other clause.
        if split, let parts = AnswerEvidence.parts(question) {
            var sources = [MeetingNoteSource](), lines = [String](), missing = [String]()
            for (i, part) in parts.enumerated() {
                let prior = i == 0 ? nil : parts.prefix(i).joined(separator: " ")
                let direct = live?.match(part)
                guard direct?.kind != .missing else { missing.append(part); continue }
                let hint = direct?.kind == .related ? direct : nil
                let result = search(part, preferred: hint, split: false, context: prior)
                guard let match = result else {
                    missing.append(part)
                    continue
                }
                for source in match.sources where !sources.contains(where: { $0.id == source.id }) {
                    sources.append(source)
                }
                guard let line = match.reply else {
                    missing.append(part)
                    continue
                }
                missing.append(contentsOf: match.unanswered)
                // Two independently supported clauses can share one paragraph.
                guard !lines.contains(line) else { continue }
                guard lines.joined().count + line.count <= 1400 else { missing.append(part); continue }
                lines.append(line)
            }
            guard !sources.isEmpty else { return nil }
            return AnswerEvidence(sources: sources, reply: lines.isEmpty ? nil : lines.joined(separator: "\n"),
                                  unanswered: missing, prompt: question)
        }
        guard question.range(of: #"\b(?:promise|guarantee|commit to|legally binding|authori[sz]e)\b"#, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        let plain = Self.words(question)
        let bigrams = Self.phrases(plain)
        let literal = Set(plain).subtracting(Self.generic)
        let query = Self.tokens(question)
        let focus = query.subtracting(Self.generic)
        guard query.count <= 64 else { return nil }
        let quantities = LiveAnswerIndex.numbers(question)
        let permission = query.contains("access") && !query.contains("direct") &&
            question.range(of: #"\b(?:permissions?|revok\w+|restricted|authorized|unauthorized|access rights)\b"#, options: [.caseInsensitive, .regularExpression]) != nil
        let asksForMeaning = question.range(of: #"\b(?:when you say|what (?:does .+ mean|is (?:a|an|the))|define|definition)\b"#, options: [.caseInsensitive, .regularExpression]) != nil
        let needsFigure = AnswerEvidence.needsFigure(question)
        if let source = preparedReply(question, focus: Self.focus(question), figure: needsFigure) {
            return AnswerEvidence(sources: [source], reply: source.text, prompt: question)
        }
        // “Do that for both?” cannot be resolved from a shared pronoun.
        // Keep the question visible but avoid quoting an unrelated passage.
        if context == nil, question.range(of: #"(?i)\b(?:do (?:it|that|this)\b|(?:do|did|will|can|have|are) (?:they|we|you)\?+$)"#, options: .regularExpression) != nil,
           PreparedReplies.words(question).isEmpty { return nil }
        // A suggested action needs the listener's consent. A date match
        // or a similar action in a different passage cannot supply it.
        if question.range(of: #"(?i)\bif (?:that['’]s|it['’]s|that is|it is) (?:ok|okay|fine|all right) with you\b"#, options: .regularExpression) != nil {
            return nil
        }
        if let conversation = conversationalReply(question) { return conversation }
        if let source = prepared.best(for: question, context: context, preferred: preferred?.source.id) {
            return AnswerEvidence(sources: [source], reply: source.text, prompt: question)
        }
        // If the prepared path could not establish the requested subject,
        // an unrelated passage with a shared generic verb cannot repair it.
        guard !focus.isEmpty, query.count <= 28 else { return nil }
        let neighbors = focus.sorted().map { ($0, vocabulary.neighbors(of: $0)) }
        var required = PreparedReplies.requiredEvidence(question)
        if let period = PreparedReplies.metricPeriod(QuestionSpans.normalized(question)) { required.append(period) }
        let cause = SpokenAnswers.asksCause(QuestionSpans.normalized(question))
        var ranked: [(entry: Entry, score: Double, found: Set<String>)] = []
        for entry in entries {
            if cause && !SpokenAnswers.explains(entry.source.text) &&
                !SpokenAnswers.asksCause(QuestionSpans.normalized(entry.source.heading)) { continue }
            if !required.isEmpty {
                let source = QuestionSpans.normalized(entry.source.heading + " " + entry.source.text)
                guard required.allSatisfy({ source.range(of: $0, options: .regularExpression) != nil }) else { continue }
            }
            if needsFigure && !PreparedReplies.supportsFigure(question, subject: context, in: entry.source) { continue }
            let direct = query.intersection(entry.topics)
            let hits = direct.intersection(focus)
            let phrases = bigrams.intersection(entry.phrases).count
            let literalHits = literal.intersection(entry.words).count
            guard !hits.isEmpty else { continue }
            let preferredHit = preferred?.source.id == entry.source.id
            // A document changing doesn't establish how someone gets notified.
            // Require the requested channel or capability in the evidence.
            let constraints = focus.intersection(["message", "sms", "texting", "notification", "notify", "notarize", "refund", "insurance", "signature", "encrypt", "encryption", "approval"])
            if !constraints.isSubset(of: hits) { continue }
            let headingHits = hits.intersection(entry.heading)
            let rights = permission && headingHits.contains("access")
            if permission && !hits.contains("access") { continue }
            let topical = hits.subtracting(["test", "date", "check", "review", "compare", "timeline", "decision", "result", "access"])
            var support = hits
            var score = direct.reduce(0.0) { $0 + (weights[$1] ?? 1) * (Self.generic.contains($1) ? 0.24 : 1) }
            for (word, options) in neighbors where !support.contains(word) {
                guard let value = options.filter({ entry.topics.contains($0.key) && !direct.contains($0.key) }).values.max() else { continue }
                score += value * 1.4
                support.insert(word)
            }
            let specific = headingHits.contains { $0.count >= 5 && (weights[$0] ?? 0) >= 3 }
            guard phrases > 0 || rights || hits.count >= 2 || (support.count >= 2 && !headingHits.isEmpty && !topical.isEmpty) ||
                    (specific && focus.count <= 4) || (preferredHit && !headingHits.isEmpty && !topical.isEmpty) else { continue }
            guard quantities.isEmpty || quantities.isSubset(of: LiveAnswerIndex.numbers(entry.source.text + " " + entry.source.heading)) else { continue }
            if focus.contains("headtohead") && headingHits.contains("beat") && entry.topics.contains("controlled") { score += 8 }
            if focus.contains("incomingfile") {
                if entry.topics.contains("missing") && !hits.contains("incomingfile") { continue }
                if hits.contains("incomingfile") && entry.sentences.contains(where: {
                    $0.terms.contains("incomingfile") && !$0.terms.isDisjoint(with: ["review", "rerun", "recalculate"])
                }) { score += 9 }
            }
            let proximity = entry.sentences.map { $0.terms.intersection(hits).count }.max() ?? 0
            score += 2.6 * Double(max(0, proximity - 1))
            if (entry.source.id.hasPrefix("library-daily-") || !entry.historical && !entry.source.id.hasPrefix("library-")),
               proximity >= 2 { score += 2.5 }
            if entry.source.id.hasPrefix("library-daily-") && entry.source.text.contains(" · ") && proximity >= 2 {
                score += 4
            }
            if needsFigure && entry.measured && hits.count >= 2 && literalHits >= 2 {
                score += 6
            }
            if phrases > 0 && literalHits >= 2 {
                // Do not let scattered generic synonyms outweigh a specific
                // adjacent pair, particularly on longer questions.
                score += 3
            }
            if asksForMeaning && phrases > 0 && entry.source.text.range(of: #"(?:, (?:a|an|the) |\b(?:means|refers to|is a|is an|consists of)\b)"#, options: [.caseInsensitive, .regularExpression]) != nil {
                score += 6
            }
            score += 4 * Double(min(2, phrases)) + Double(literalHits)
            score += Double(headingHits.count) * 1.3 + (preferredHit ? 1.4 : 0)
            // A single clause should be answered by the passage itself. Avoid
            // selecting it only because of broad words in the prepared heading.
            if !split && literal.count >= 3 {
                if literalHits < 2 && proximity < 2 { score *= 0.55 }
                if literalHits >= 2 && proximity >= 2 { score += 4 }
            }
            if topical.isEmpty && !rights && phrases == 0 { score *= 0.65 }
            if rights { score += 5 }
            if entry.historical { score *= 0.86 }
            if entry.source.id.hasPrefix("history-prep-") { score += 0.7 }
            if entry.source.id.hasPrefix("library-daily-") { score += 0.55 }
            score /= 1 + 0.005 * Double(max(0, entry.topics.count - 24))
            ranked.append((entry, score, support))
        }
        ranked.sort { $0.score == $1.score ? $0.entry.source.id < $1.entry.source.id : $0.score > $1.score }
        guard let best = ranked.first else { return nil }
        var coverage = best.found
        var picks = [best.entry.source]
        for other in ranked.dropFirst() where other.score >= best.score * 0.40 {
            guard other.found.count >= 2, !other.found.isDisjoint(with: best.found) ||
                    other.found.subtracting(coverage).count >= 2 else { continue }
            if !best.entry.historical && other.entry.source.id.hasPrefix("history-prep-") &&
                !other.entry.phrases.isDisjoint(with: bigrams) && other.entry.words.intersection(literal).count >= 3 &&
                other.score >= best.score * 0.58 {
                coverage.formUnion(other.found)
                picks.append(other.entry.source)
                break
            }
            let extra = other.found.subtracting(coverage)
            let genericTerms = ["test", "review", "check", "decision", "responsibility", "date"]
            guard !extra.isEmpty, !extra.isSubset(of: genericTerms),
                  other.entry.words.intersection(literal).count >= 2 || !other.entry.phrases.isDisjoint(with: bigrams) else { continue }
            coverage.formUnion(other.found)
            picks.append(other.entry.source)
            break
        }
        guard (best.found.contains("incomingfile") && best.found.count >= 2) ||
                !best.entry.phrases.isDisjoint(with: bigrams) ||
                (permission && best.entry.heading.contains("access")) || coverage.count * 3 >= focus.count || (coverage.count >= 3 && !coverage.isDisjoint(with: best.entry.heading)) else { return nil }
        var reply = extract(question, from: best.entry, multipart: !split)
        // A good heading can rank above the actual supporting sentence.
        // Look for that sentence in another close result before generating.
        if reply == nil {
            for next in ranked.dropFirst().prefix(3) where next.score >= best.score * 0.7 &&
                next.found.isSuperset(of: best.found) && !(next.entry.historical && !best.entry.historical) {
                if let sentence = extract(question, from: next.entry, multipart: !split) {
                    reply = sentence
                    picks = [next.entry.source, best.entry.source]
                    break
                }
            }
        }
        return AnswerEvidence(sources: picks, reply: reply, prompt: question)
    }
}

/// The language model can only select a cited passage for an open part.
/// It cannot author a number or replace a part that is already supported.
public struct AnswerDecision: Sendable {
    public let question: String
    public let options: [MeetingNoteSource]
    private let position: Int
    private let prefix: String

    fileprivate init(question: String, options: [MeetingNoteSource], position: Int, prefix: String) {
        self.prefix = prefix
        self.question = question
        self.options = options
        self.position = position
    }

    public func applying(_ choice: String, to original: AnswerEvidence) -> AnswerEvidence? {
        guard let waiting = original.decision, waiting.question == question, waiting.prefix == prefix, waiting.options.map(\.id) == options.map(\.id),
              let gap = original.unanswered.firstIndex(of: question),
              let index = ["A","B","C","D"].firstIndex(of: choice.trimmingCharacters(in: .whitespacesAndNewlines)),
              options.indices.contains(index) else { return nil }
        var sources = original.sources, missing = original.unanswered
        let answer = options[index]
        guard !sources.contains(where: { $0.id == answer.id }) else { return nil }
        sources.insert(answer, at: min(position, sources.count))
        missing.remove(at: gap)
        var result = AnswerEvidence(sources: sources, reply: sources.map(\.text).joined(separator: "\n"),
                              unanswered: missing, prompt: original.prompt)
        result.generation = original.generation
        result.resolved = original.resolved
        result.resolved[prefix] = answer
        return result
    }
}
