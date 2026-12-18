import Foundation

/// Commits a quiet utterance without cancelling the ongoing recognition request.
public struct SpeechTranscriptBuffer {
    private var committedWords: [String] = []
    private var latestWords: [String] = []
    public private(set) var pending = ""
    private var orphaned = ""
    /// The words of the utterance most recently set aside, until the next commit.
    private var setAside: [String] = []
    public init() {}
    /// Compiled once; matching runs on every partial result.
    public static let wordExpression = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+(?:['’][\p{L}\p{N}]+)*"#)
    public mutating func update(_ fullText: String) {
        let matches = Self.wordExpression.matches(in: fullText, range: NSRange(fullText.startIndex..., in: fullText))
        let ranges = matches.compactMap { Range($0.range, in: fullText) }
        let words = ranges.map { fullText[$0].lowercased() }
        if words.starts(with: committedWords) {
            // At the start of a request nothing is committed yet, so a new utterance also lands here.
            if committedWords.isEmpty {
                // Words just set aside can come back at the front of the next result; they are already saved.
                if !setAside.isEmpty, words.count > setAside.count, words.starts(with: setAside) {
                    committedWords = setAside
                } else {
                    keepIfReplaced(pending, by: words)
                }
            }
            latestWords = words
            if words.count > committedWords.count {
                pending = String(fullText[ranges[committedWords.count].lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else { pending = "" }
        } else if committedWords.starts(with: words) {
            // A shorter stale partial must not repeat already committed speech.
            pending = ""
        } else if let boundary = revisedBoundary(in: words) ?? tailAnchoredBoundary(in: words) ?? reorderedBoundary(in: words) {
            // Speech can revise a few already committed words in a cumulative partial.
            // Keep the saved speech intact and emit only the genuinely new tail.
            latestWords = words
            pending = boundary < ranges.count ? String(fullText[ranges[boundary].lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
            if !pending.isEmpty { committedWords = Array(words.prefix(boundary)) }
        } else {
            // On-device recognition can begin a new utterance within the same request. When someone replies
            // faster than the pause timer, the previous utterance is still uncommitted: keep those words
            // (unless the new text simply continues them) so a quick reply cannot erase a sentence.
            keepIfReplaced(pending, by: words)
            committedWords = []; latestWords = words
            pending = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
    /// Sets aside uncommitted words when the new result is a different utterance rather than a revision of
    /// them: none of their first four words (ignoring one- and two-letter words) opens the new result.
    /// Fragments under three words ("Most" before "Mostly…", "That" before "That's…") are partial words, not sentences.
    private mutating func keepIfReplaced(_ text: String, by words: [String]) {
        let previous = Self.words(in: text)
        guard previous.count >= 3, !words.isEmpty else { return }
        let opening = Set(previous.prefix(4).filter { $0.count > 2 })
        let continues = opening.isEmpty ? words.first == previous.first : words.prefix(6).contains(where: opening.contains)
        guard !continues else { return }
        orphaned = [orphaned, text].filter { !$0.isEmpty }.joined(separator: " ")
        setAside = previous
    }
    /// Words of an earlier utterance that the recognizer moved past before they were committed.
    /// Take them to commit as their own line; anything not taken is included in the next `commit()`.
    public mutating func takeOrphaned() -> String? {
        guard !orphaned.isEmpty else { return nil }
        defer { orphaned = "" }
        return orphaned
    }
    private static func words(in text: String) -> [String] {
        wordExpression.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text).map { text[$0].lowercased() } }
    }
    private func revisedBoundary(in words: [String]) -> Int? {
        let count = committedWords.count
        guard count >= 5, words.count >= 4 else { return nil }
        let sharedStart = zip(committedWords, words).prefix { $0 == $1 }.count
        guard sharedStart >= 3 else { return nil }
        let allowedEdits = max(1, min(12, count / 6))
        let limit = min(words.count, count + allowedEdits)
        var previous = Array(0...limit)
        for i in 1...count {
            var row = [i] + Array(repeating: 0, count: limit)
            if limit > 0 {
                for j in 1...limit {
                    row[j] = min(previous[j] + 1, row[j - 1] + 1,
                                 previous[j - 1] + (committedWords[i - 1] == words[j - 1] ? 0 : 1))
                }
            }
            previous = row
        }
        let lower = max(1, count - allowedEdits)
        guard lower <= limit else { return nil }
        let boundary = (lower...limit).min { left, right in
            previous[left] == previous[right] ? abs(count - left) < abs(count - right) : previous[left] < previous[right]
        }!
        return previous[boundary] <= allowedEdits ? boundary : nil
    }
    /// A revision that changed more words than `revisedBoundary` allows, such as "venting" becoming "vent cling":
    /// the new result still opens like the committed line and repeats its last two words at about the same place.
    /// A genuinely new sentence that only shares an opening ("We should talk about…") does not repeat that ending.
    private func tailAnchoredBoundary(in words: [String]) -> Int? {
        let count = committedWords.count
        guard count >= 4, words.count >= 2 else { return nil }
        let sharedStart = zip(committedWords, words).prefix { $0 == $1 }.count
        guard sharedStart >= 2 else { return nil }
        let tail = Array(committedWords.suffix(2))
        let slack = max(2, count / 3)
        let low = max(2, count - slack), high = min(words.count, count + slack)
        guard low <= high else { return nil }
        return (low...high).filter { Array(words[($0 - 2)..<$0]) == tail }.min { abs($0 - count) < abs($1 - count) }
    }
    /// A committed line sent again with its opening changed ("Sure right now…" as "Right now…", "We would need…" as
    /// "We need…"): at least three quarters of the committed words reappear, in order, near the front of the result.
    /// Returns the position just after the last of them, where any new speech starts.
    private func reorderedBoundary(in words: [String]) -> Int? {
        let count = committedWords.count
        guard count >= 4, !words.isEmpty else { return nil }
        let width = min(words.count, count + max(3, count / 3))
        var shared = Array(repeating: Array(repeating: 0, count: width + 1), count: count + 1)
        for i in 1...count {
            for j in 1...width {
                shared[i][j] = committedWords[i - 1] == words[j - 1] ? shared[i - 1][j - 1] + 1 : max(shared[i - 1][j], shared[i][j - 1])
            }
        }
        let longest = shared[count][width]
        guard longest >= 4, Double(longest) >= 0.75 * Double(count) else { return nil }
        return (1...width).first { shared[count][$0] == longest }
    }
    public mutating func commit() -> String {
        if !pending.isEmpty { committedWords = latestWords }
        let result = [takeOrphaned() ?? "", pending].filter { !$0.isEmpty }.joined(separator: " ")
        pending = ""
        setAside = []
        return result
    }
}
