import Foundation

/// Names and terms from this meeting's notes, prep and calendar entry, given to Apple Speech as
/// recognition hints (`contextualStrings`) for uncommon names.
public enum SpeechVocabulary {
    /// Apple suggests keeping contextual strings to about a hundred phrases.
    public static let limit = 100

    public static func phrases(texts: [String], attendeeEmails: [String] = [], reviewedTerms: [String] = []) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        func add(_ phrase: String) {
            let trimmed = phrase.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            guard result.count < limit, (3...40).contains(trimmed.count),
                  seen.insert(trimmed.lowercased()).inserted else { return }
            result.append(trimmed)
        }
        if let custom = UserDefaults.standard.string(forKey: PreferenceKey.speechTerms) {
            for term in custom.prefix(1500).split(separator: ",").prefix(25) { add(String(term)) }
        }
        for term in PersonalVocabulary.current.groups.joined().prefix(40) { add(term) }
        for email in attendeeEmails {
            guard let local = email.split(separator: "@").first else { continue }
            let parts = local.split(whereSeparator: { ".-_+".contains($0) }).map(String.init)
                .filter { $0.count >= 2 && $0.allSatisfy(\.isLetter) }
            guard parts.count >= 2 else { continue }
            add(parts.prefix(2).map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined(separator: " "))
        }
        for term in reviewedTerms.prefix(36) { add(term) }
        let detector = LookupDetector(excludedTerms: [])
        var budget = 20_000
        for text in texts where budget > 0 {
            let slice = String(text.prefix(budget))
            budget -= slice.count
            for line in slice.components(separatedBy: .newlines) where !line.isEmpty {
                for candidate in detector.candidates(in: line) where candidate.kind != .claim { add(candidate.term) }
            }
        }
        return result
    }
}
