import CryptoKit
import Foundation

/// The user's own word list: terms that mean the same thing in their conversations.
/// Plain text, one group per line, entries separated by commas. Every entry on a
/// line is read as the first one. A line with a single entry is a name or term to
/// listen for. Lines starting with "#" are notes. Nothing in the list is built in.
public struct PersonalVocabulary: Equatable, Sendable {
    public static let fileName = "vocabulary.txt"
    public static let maxCharacters = 20_000
    static let maxGroups = 300, maxEntries = 12, maxWords = 5, maxEntryLength = 60

    /// Entries as the user wrote them.
    public private(set) var groups: [[String]] = []
    private struct Rule: Equatable, Sendable { var words: [String]; var replacement: [String] }
    private var rules: [String: [Rule]] = [:]

    public static let empty = PersonalVocabulary("")
    public var isEmpty: Bool { groups.isEmpty }

    public init(_ text: String) {
        var claimed = Set<String>()
        for line in text.prefix(Self.maxCharacters).split(whereSeparator: \.isNewline) where groups.count < Self.maxGroups {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("#") { continue }
            var entries: [String] = [], forms: [[String]] = []
            for raw in line.split(separator: ",").prefix(Self.maxEntries) {
                let entry = raw.trimmingCharacters(in: .whitespaces)
                let words = Self.words(entry)
                guard !words.isEmpty, words.count <= Self.maxWords, entry.count <= Self.maxEntryLength,
                      !words.allSatisfy(Self.common.contains),
                      claimed.insert(words.joined(separator: " ")).inserted else { continue }
                entries.append(entry)
                forms.append(words)
            }
            guard let first = forms.first else { continue }
            groups.append(entries)
            guard forms.count > 1 else { continue } // A standalone speech hint must not rewrite a question.
            for words in forms {
                for form in Self.inflections(words) where form != first && (form == words || claimed.insert(form.joined(separator: " ")).inserted) {
                    rules[form[0], default: []].append(Rule(words: form, replacement: first))
                }
            }
        }
        // Prefer the longest entry that starts at a word.
        for key in rules.keys { rules[key]?.sort { $0.words.count > $1.words.count } }
    }

    /// `text` is lowercase words separated by single spaces, as `QuestionSpans.normalized` returns.
    func rewrite(_ text: String) -> String {
        guard !rules.isEmpty else { return text }
        let words = text.split(separator: " ").map(String.init)
        var output: [String] = []
        var index = 0, changed = false
        while index < words.count {
            if let rule = rules[words[index]]?.first(where: {
                index + $0.words.count <= words.count && words[index..<index + $0.words.count].elementsEqual($0.words)
            }) {
                output += rule.replacement
                index += rule.words.count
                changed = true
            } else {
                output.append(words[index])
                index += 1
            }
        }
        return changed ? output.joined(separator: " ") : text
    }

    public func equates(_ first: String, _ second: String) -> Bool {
        rewrite(Self.words(first).joined(separator: " ")) == rewrite(Self.words(second).joined(separator: " "))
    }

    /// The list text with `heard` filed beside `saved`, on its line if it has one.
    public static func adding(_ heard: String, to saved: String, in text: String) -> String {
        let current = PersonalVocabulary(text)
        guard !current.equates(heard, saved) else { return text }
        let target = words(saved)
        var lines = text.components(separatedBy: "\n")
        if let row = lines.firstIndex(where: { line in
            !line.trimmingCharacters(in: .whitespaces).hasPrefix("#") && line.split(separator: ",").contains { words(String($0)) == target }
        }) {
            lines[row] = lines[row].trimmingCharacters(in: .whitespaces) + ", " + heard
            return lines.joined(separator: "\n")
        }
        let existing = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (existing.isEmpty ? "" : existing + "\n") + saved + ", " + heard
    }

    // Matching reads the list from many places at once. The app replaces it as a whole.
    private final class Store: @unchecked Sendable {
        let lock = NSLock()
        var value = PersonalVocabulary("")
    }
    private static let store = Store()
    public static var current: PersonalVocabulary {
        get { store.lock.withLock { store.value } }
        set { store.lock.withLock { store.value = newValue } }
    }

    private static func words(_ text: String) -> [String] {
        QuestionSpans.normalized(text).split(separator: " ").map(String.init)
    }

    // An entry made only of these would rewrite ordinary questions.
    private static let common = Set("""
        a an and are can could did do does for how i in is it no not of on or our should that the they this to was we
        what when where which who why will would yes you your
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// The entry, plus its last word in the other number.
    private static func inflections(_ words: [String]) -> [[String]] {
        guard let last = words.last, last.count > 2, last.allSatisfy(\.isLetter) else { return [words] }
        let other: String
        if last.hasSuffix("s") && !last.hasSuffix("ss") {
            guard last.count > 3, !last.hasSuffix("us"), !last.hasSuffix("is") else { return [words] }
            other = String(last.dropLast())
        } else if ["ss", "x", "z", "ch", "sh"].contains(where: last.hasSuffix) {
            other = last + "es"
        } else if last.hasSuffix("y"), let before = last.dropLast().last, !"aeiou".contains(before) {
            other = last.dropLast() + "ies"
        } else {
            other = last + "s"
        }
        return [words, words.dropLast() + [other]]
    }
}

/// Two wordings the user may want read as the same. Nothing changes until they accept it.
public struct VocabularySuggestion: Equatable, Identifiable, Sendable {
    /// Words from a question that found no saved answer.
    public var heard: String
    /// Words from the saved question whose answer the user then gave.
    public var saved: String
    // Dismissals live in preferences. Do not write transcript fragments there.
    public var id: String {
        Data(SHA256.hash(data: Data((heard + "\u{1F}" + saved).utf8))).base64EncodedString()
    }

    public init(heard: String, saved: String) {
        self.heard = heard
        self.saved = saved
    }
}

extension PersonalVocabulary {
    /// `missed` holds questions that found no saved answer, with the reply the user gave. When that
    /// reply repeats a saved answer, offer the words that differ between the two questions.
    public static func suggestions(missed: [(question: String, reply: String)], saved: [(question: String, answer: String)],
                                   dismissed: Set<String> = [], limit: Int = 5) -> [VocabularySuggestion] {
        let vocabulary = current
        guard !missed.isEmpty, !saved.isEmpty, limit > 0 else { return [] }
        var library: [(question: String, words: Set<String>)] = []
        for entry in saved {
            guard !Task.isCancelled else { return [] }
            let words = SpokenAnswers.words(entry.answer)
            if words.count >= 3 { library.append((entry.question, words)) }
        }
        var result: [VocabularySuggestion] = []
        for item in missed where result.count < limit {
            guard !Task.isCancelled else { return [] }
            guard !LiveQuestions.isChatter(item.question), !AnswerEvidence.unsafe(item.question) else { continue }
            let reply = SpokenAnswers.words(item.reply)
            var best: (question: String, score: Double)?
            var ambiguous = false
            for entry in library {
                let shared = Double(reply.intersection(entry.words).count)
                let score = shared / Double(entry.words.count)
                guard shared >= 3, score >= 0.6 else { continue }
                if score > (best?.score ?? 0) {
                    best = (entry.question, score)
                    ambiguous = false
                } else if let best, best.score == score, best.question != entry.question { ambiguous = true }
            }
            guard !ambiguous, let match = best, !AnswerEvidence.unsafe(match.question), let heard = difference(item.question, from: match.question),
                  let known = difference(match.question, from: item.question) else { continue }
            let suggestion = VocabularySuggestion(heard: heard, saved: known)
            guard heard != known, !vocabulary.equates(heard, known), !dismissed.contains(suggestion.id),
                  !result.contains(suggestion) else { continue }
            result.append(suggestion)
        }
        return result
    }

    /// The one short run of words in `question` that `other` has no word for.
    private static func difference(_ question: String, from other: String) -> String? {
        let negatives: Set<String> = ["no", "not", "never", "without", "except", "cannot", "unless", "t"]
        guard negatives.intersection(words(question)) == negatives.intersection(words(other)),
              !question.contains("@"), !question.contains("://"),
              LiveAnswerIndex.numbers(question) == LiveAnswerIndex.numbers(other) else { return nil }
        let known = SpokenAnswers.words(other)
        var runs: [[String]] = [[]]
        for word in words(question) {
            let meaning = SpokenAnswers.words(word)
            if meaning.isEmpty || !meaning.isDisjoint(with: known) {
                if runs.last?.isEmpty == false { runs.append([]) }
                continue
            }
            // A different number is a different fact.
            if (word + meaning.joined()).contains(where: \.isNumber) { return nil }
            runs[runs.count - 1].append(word)
        }
        runs.removeAll(where: \.isEmpty)
        guard runs.count == 1, runs[0].count <= 3 else { return nil }
        return runs[0].joined(separator: " ")
    }
}
