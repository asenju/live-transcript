import Foundation

public struct LookupCandidate: Equatable, Sendable {
    public var term: String
    public var kind: LookupKind
    public var disambiguator: String?
    public init(term: String, kind: LookupKind, disambiguator: String? = nil) {
        self.term = term; self.kind = kind; self.disambiguator = disambiguator
    }
    public var key: String { LookupDetector.key(term) }
}

/// Finds what is worth looking up in finalized speech, on the Mac and without a model:
/// proper-noun runs not at sentence start, acronyms, products with version numbers, and numbers
/// (currency, percent, units, years) paired with a claim verb. Skips the meeting's attendees,
/// excluded names, common words and small talk.
public struct LookupDetector: Sendable {
    public static let defaultCuePhrases: [String] = []
    public var enabledKinds: Set<LookupKind>
    public var cuePhrases: [String]
    public private(set) var excludedTokens: Set<String>

    public init(enabledKinds: Set<LookupKind> = Set(LookupKind.allCases), cuePhrases: [String] = LookupDetector.defaultCuePhrases,
                attendeeEmails: [String] = [], excludedTerms: [String] = []) {
        self.enabledKinds = enabledKinds
        self.cuePhrases = cuePhrases.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var tokens = Self.attendeeNameTokens(attendeeEmails)
        for term in excludedTerms { tokens.formUnion(Self.words(term)) }
        excludedTokens = tokens
    }

    // MARK: Public API

    /// Comma-, semicolon- or line-separated phrases, without repeats.
    public static func parseCuePhrases(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.components(separatedBy: CharacterSet(charactersIn: ",;\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// Case-, accent- and punctuation-insensitive identity for per-meeting de-duplication.
    public static func key(_ term: String) -> String {
        words(term).joined(separator: " ")
    }

    /// First and last names from calendar email addresses, such as `sarah.chen@…` or `jsmith@…`.
    public static func attendeeNameTokens(_ emails: [String]) -> Set<String> {
        let generic: Set<String> = ["info", "team", "hello", "hi", "sales", "support", "admin", "contact", "noreply", "no",
                                    "reply", "office", "mail", "calendar", "group", "partners", "ops", "help"]
        var tokens = Set<String>()
        for email in emails {
            guard let local = email.lowercased().split(separator: "@").first else { continue }
            let base = local.split(separator: "+").first.map(String.init) ?? String(local)
            let parts = base.components(separatedBy: CharacterSet.letters.inverted).filter { $0.count >= 2 && !generic.contains($0) }
            tokens.formUnion(parts)
            if parts.count == 1, let only = parts.first, only.count >= 5 {
                tokens.insert(String(only.dropFirst())); tokens.insert(String(only.dropLast()))
            }
        }
        return tokens
    }

    public func containsCue(_ text: String) -> Bool {
        cuePhrases.contains { phrase in
            Self.cuePattern(phrase).map { text.range(of: $0, options: .regularExpression) != nil } ?? false
        }
    }

    public func removingCues(from text: String) -> String {
        cuePhrases.reduce(text) { result, phrase in
            Self.cuePattern(phrase).map { result.replacingOccurrences(of: $0, with: " ", options: .regularExpression) } ?? result
        }
    }

    /// Every candidate in `text`, in order of appearance, whatever the enabled kinds.
    public func candidates(in text: String) -> [LookupCandidate] {
        var result: [LookupCandidate] = []
        var seen = Set<String>()
        for sentence in Self.sentences(removingCues(from: text)) where !Self.isSmallTalk(sentence) {
            for var candidate in Self.sentenceCandidates(sentence) where !isExcluded(candidate) {
                if let extra = candidate.disambiguator, !excludedTokens.isDisjoint(with: Self.words(extra)) { candidate.disambiguator = nil }
                let key = candidate.key
                if !key.isEmpty && seen.insert(key).inserted { result.append(candidate) }
            }
        }
        return result
    }

    /// Candidates for automatic lookups: enabled kinds only, nothing already looked up, best first.
    /// A line with a cue phrase is an explicit request and is handled by `subject(in:)`.
    public func automaticCandidates(in text: String, alreadyLookedUp: Set<String>) -> [LookupCandidate] {
        guard !containsCue(text) else { return [] }
        return Self.prioritized(candidates(in: text).filter { enabledKinds.contains($0.kind) && !alreadyLookedUp.contains($0.key) })
    }

    // A lone capitalized word in dictated prose is often a transcription
    // artifact. Require a name cue, a distinctive spelling or meeting context
    // before spending an automatic lookup. Explicit requests stay unrestricted.
    public static func supportedName(_ candidate: LookupCandidate, in text: String, known: Set<String>) -> Bool {
        guard candidate.kind == .organization, !candidate.term.contains(" "),
              isSimpleName(candidate.term) else { return true }
        let key = candidate.key
        guard !commonWords.contains(key), !["revenue", "computers", "construct"].contains(key) else { return false }
        if known.contains(key) { return true }
        let phrase = NSRegularExpression.escapedPattern(for: candidate.term)
        return text.range(of: #"\b(?:from|at|company|called|named|partnered with|competitor|using|use)\s+"# + phrase + #"\b|\b"# + phrase + #"\s+(?:raised|announced|launched|offers|sells|reported|partners|provides)\b"#,
                          options: [.caseInsensitive, .regularExpression]) != nil
    }

    /// What "pull that up" refers to. `texts` are newest first. Uses every kind, then falls back to
    /// the most distinctive uncommon words of the newest line.
    public func subject(in texts: [String]) -> LookupCandidate? {
        for text in texts {
            if let best = Self.prioritized(candidates(in: text)).first { return best }
        }
        for text in texts {
            if let fallback = distinctive(in: removingCues(from: text)) { return fallback }
        }
        return nil
    }

    // MARK: Matching

    private func isExcluded(_ candidate: LookupCandidate) -> Bool {
        !excludedTokens.isDisjoint(with: Self.words(candidate.term))
    }

    static func words(_ text: String) -> [String] {
        text.replacingOccurrences(of: #"['’]s\b"#, with: "", options: .regularExpression)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    private static func cuePattern(_ phrase: String) -> String? {
        let parts = words(phrase)
        guard !parts.isEmpty else { return nil }
        return "(?i)(?<![\\p{L}\\p{N}])" + parts.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "[\\s,.'’-]+") + "(?![\\p{L}\\p{N}])"
    }

    private static func prioritized(_ candidates: [LookupCandidate]) -> [LookupCandidate] {
        let order: [LookupKind: Int] = [.claim: 0, .person: 1, .organization: 2, .term: 3]
        return candidates.enumerated().sorted {
            let left = order[$0.element.kind] ?? 9, right = order[$1.element.kind] ?? 9
            return left == right ? $0.offset < $1.offset : left < right
        }.map(\.element)
    }

    static func sentences(_ text: String) -> [String] {
        var result: [String] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .bySentences) { value, _, _, _ in
            if let value {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { result.append(trimmed) }
            }
        }
        if result.isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result = [text.trimmingCharacters(in: .whitespacesAndNewlines)]
        }
        return result
    }

    static func isSmallTalk(_ sentence: String) -> Bool {
        let lower = " " + sentence.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        return smallTalk.contains { lower.contains($0) }
    }

    private struct Token {
        var text: String
        /// Without a trailing possessive.
        var core: String
        var range: Range<String.Index>
        var coreRange: Range<String.Index>
        var possessive: Bool
        var lower: String { core.lowercased() }
    }

    private static let tokenExpression = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+(?:[’'\-&.][\p{L}\p{N}]+)*"#)
    private static let numberExpression = try! NSRegularExpression(pattern: [
        #"[$€£¥]\s?\d[\d,]*(?:\.\d+)?(?:\s?(?:k|m|b|bn|mm|thousand|million|billion|trillion)\b)?"#,
        #"\b\d[\d,]*(?:\.\d+)?\s?(?:%|percent\b|per cent\b)"#,
        #"\b\d[\d,]*(?:\.\d+)?\s?(?:thousand|million|billion|trillion)\b"#,
        #"\b\d[\d,]*(?:\.\d+)?\s?(?:dollars|euros|pounds|usd|eur|gbp|customers|users|employees|people|patients|labs|sites|companies|clients|members|subscribers|downloads|installs|hours|days|weeks|months|years|minutes|miles|kilometers|km|kg|tons|gb|tb|countries|stores|locations|beds|trials|studies|samples|scientists|researchers|x|times)\b"#,
        #"\b(?:19|20)\d{2}\b"#
    ].joined(separator: "|"), options: [.caseInsensitive])
    private static let claimVerbExpression = try! NSRegularExpression(pattern: #"\b(?:is|are|was|were|has|have|had|raised|raises|grew|grows|grown|increased|decreased|dropped|fell|rose|costs?|charges?|charged|makes|made|earns|earned|reached|hit|hits|sold|sells|employs|employed|valued|worth|bought|paid|pays|spent|reported|reports|saves|saved|reduced|reduces|cut|cuts|doubled|tripled|generates|generated|founded|launched|serves|served|claims|claimed|won|lost|exited|added|adds)\b"#, options: [.caseInsensitive])
    private static let personalExpression = try! NSRegularExpression(pattern: #"(?<![\p{L}])(?:i|i'm|i’m|i've|i’ve|i'd|i’d|i'll|i’ll|we|we're|we’re|we've|we’ve|our|ours|us|my|me|mine|you|you're|you’re|your|yours)(?![\p{L}])"#, options: [.caseInsensitive])
    /// Leading filler, and report phrases ("I read that", "apparently") that introduce someone else's claim,
    /// so "I read that a company raised $100 million" is checked instead of being treated as your own statement.
    private static let fillerExpression = #"^(?:(?:so|and|but|well|um|uh|like|yeah|okay|ok|actually|basically|honestly|right|you know|i mean|i think|i guess|i (?:read|heard|saw|noticed|was told)(?: that)?|apparently|reportedly|supposedly)[,\s]+)+"#

    private static func tokens(_ sentence: String) -> [Token] {
        let ns = NSRange(sentence.startIndex..., in: sentence)
        return tokenExpression.matches(in: sentence, range: ns).compactMap { match in
            guard let range = Range(match.range, in: sentence) else { return nil }
            let text = String(sentence[range])
            let possessive = text.count > 2 && (text.hasSuffix("'s") || text.hasSuffix("’s"))
            let coreRange = possessive ? range.lowerBound..<sentence.index(range.upperBound, offsetBy: -2) : range
            return Token(text: text, core: String(sentence[coreRange]), range: range, coreRange: coreRange, possessive: possessive)
        }
    }

    private static func isCapitalized(_ word: String) -> Bool {
        guard let first = word.first, first.isUppercase else { return false }
        return word.contains { $0.isLowercase }
    }
    private static func isAcronym(_ word: String) -> Bool {
        word.range(of: #"^(?:[A-Z]{2,6}s?|[A-Z]+&[A-Z]+)$"#, options: .regularExpression) != nil
    }
    private static func isCamel(_ word: String) -> Bool {
        guard let first = word.first, first.isLowercase, word.allSatisfy(\.isLetter) else { return false }
        return word.dropFirst().contains { $0.isUppercase }
    }
    private static func isSimpleName(_ word: String) -> Bool {
        word.range(of: #"^(?:Mc|Mac|O['’]|D['’])?[A-Z][a-z]{1,13}(?:-[A-Z][a-z]{1,13})?$"#, options: .regularExpression) != nil
    }
    private static func isVersion(_ word: String) -> Bool {
        guard word.range(of: #"^v?\d{1,3}(?:\.\d+){0,3}[a-z]?$"#, options: .regularExpression) != nil else { return false }
        return true
    }
    private static func isHyphenVersioned(_ word: String) -> Bool {
        guard let first = word.first, first.isUppercase else { return false }
        return word.range(of: #"^[A-Za-z]+-\d{1,3}(?:\.\d+)*[a-z]?$"#, options: .regularExpression) != nil
    }
    private static func isNameToken(_ token: Token) -> Bool {
        let word = token.core
        guard !word.isEmpty, !word.allSatisfy(\.isNumber) else { return false }
        guard isCapitalized(word) || isAcronym(word) || isCamel(word) else { return false }
        return !nameStopWords.contains(word.lowercased())
    }

    private static func adjacent(_ sentence: String, _ left: Token, _ right: Token) -> Bool {
        guard !left.possessive, left.range.upperBound <= right.range.lowerBound else { return false }
        let gap = sentence[left.range.upperBound..<right.range.lowerBound]
        return !gap.isEmpty && gap.allSatisfy { $0 == " " }
    }

    private static func sentenceCandidates(_ sentence: String) -> [LookupCandidate] {
        var found: [(position: String.Index, candidate: LookupCandidate)] = []
        if let claim = claim(in: sentence) { found.append((sentence.startIndex, claim)) }
        let tokens = tokens(sentence)
        var consumed = Array(repeating: false, count: tokens.count)

        // Products with version numbers: "GPT-5", "iOS 18", "Python 3.12".
        for index in tokens.indices where !consumed[index] {
            let token = tokens[index]
            if isHyphenVersioned(token.core), !nameStopWords.contains(token.core.split(separator: "-")[0].lowercased()) {
                consumed[index] = true
                found.append((token.range.lowerBound, LookupCandidate(term: token.core, kind: .organization)))
                continue
            }
            guard isNameToken(token), index + 1 < tokens.count, adjacent(sentence, token, tokens[index + 1]),
                  isVersion(tokens[index + 1].core), !consumed[index + 1] else { continue }
            if index + 2 < tokens.count, unitWords.contains(tokens[index + 2].lower) { continue }
            var start = index
            while start > 0, !consumed[start - 1], adjacent(sentence, tokens[start - 1], tokens[start]), isNameToken(tokens[start - 1]) { start -= 1 }
            for covered in start...(index + 1) { consumed[covered] = true }
            let term = String(sentence[tokens[start].range.lowerBound..<tokens[index + 1].coreRange.upperBound])
            found.append((tokens[start].range.lowerBound, LookupCandidate(term: term, kind: .organization)))
        }

        // Proper-noun runs, allowing "of", "and", "&" inside ("Bank of America").
        var index = 0
        var previousPersonEnd: Int?
        while index < tokens.count {
            guard !consumed[index], isNameToken(tokens[index]) else { index += 1; continue }
            var parts = [index]
            var last = index
            while last + 1 < tokens.count {
                if !consumed[last + 1], adjacent(sentence, tokens[last], tokens[last + 1]), isNameToken(tokens[last + 1]) {
                    parts.append(last + 1); last += 1; continue
                }
                if last + 2 < tokens.count, connectors.contains(tokens[last + 1].lower), !consumed[last + 2],
                   adjacent(sentence, tokens[last], tokens[last + 1]), adjacent(sentence, tokens[last + 1], tokens[last + 2]),
                   isNameToken(tokens[last + 2]) {
                    parts += [last + 1, last + 2]; last += 2; continue
                }
                break
            }
            index = last + 1
            // A capitalized ordinary word at the start of a sentence is not a name.
            if parts.first == 0, commonWords.contains(tokens[0].lower) {
                parts.removeFirst()
                while let first = parts.first, connectors.contains(tokens[first].lower) { parts.removeFirst() }
            }
            // Speech often arrives without punctuation, so "capital of France First Last" runs a country
            // into a name. A country at either end of a run of three or more words belongs to the neighbouring clause ("Air France" stays whole).
            while parts.count > 2, let first = parts.first, countryNames.contains(tokens[first].lower) {
                parts.removeFirst()
                while let next = parts.first, connectors.contains(tokens[next].lower) { parts.removeFirst() }
            }
            while parts.count > 2, let final = parts.last, countryNames.contains(tokens[final].lower) {
                parts.removeLast()
                while let previous = parts.last, connectors.contains(tokens[previous].lower) { parts.removeLast() }
            }
            guard let first = parts.first, let final = parts.last else { continue }
            if parts.count == 1 && first == 0 { continue }
            let words = parts.filter { !connectors.contains(tokens[$0].lower) }.map { tokens[$0].core }
            let lower = Set(words.map { $0.lowercased() })
            // "First Last at Example": a short name, then "from" or "at", then another
            // name is a person and their company.
            let affiliation = final + 2 < tokens.count && affiliationWords.contains(tokens[final + 1].lower)
                && isNameToken(tokens[final + 2]) && (1...3).contains(words.count) && words.allSatisfy(isSimpleName)
            let isAffiliatedCompany = previousPersonEnd.map { first == $0 + 2 && affiliationWords.contains(tokens[first - 1].lower) } ?? false
            let kind: LookupKind
            if !lower.isDisjoint(with: companyWords) || isAffiliatedCompany { kind = .organization }
            else if first > 0, honorifics.contains(tokens[first - 1].lower) { kind = .person }
            else if affiliation { kind = .person }
            else if words.count == 1, isAcronym(words[0]) { kind = .term }
            else if !lower.isDisjoint(with: placeWords) { kind = .term }
            else if (2...3).contains(words.count), words.count == parts.count, words.allSatisfy(isSimpleName) { kind = .person }
            else { kind = .organization }
            previousPersonEnd = kind == .person ? final : nil
            let term = String(sentence[tokens[first].range.lowerBound..<tokens[final].coreRange.upperBound])
            found.append((tokens[first].range.lowerBound, LookupCandidate(term: term, kind: kind)))
        }

        // A company named in the same sentence disambiguates a person or a term.
        let ordered = found.sorted { $0.position < $1.position }.map(\.candidate)
        return ordered.map { candidate in
            guard candidate.kind == .person || candidate.kind == .term,
                  let company = ordered.first(where: { $0.kind == .organization && $0.key != candidate.key }),
                  company.term.count <= 40, company.term.split(separator: " ").count <= 4 else { return candidate }
            var result = candidate
            result.disambiguator = company.term
            return result
        }
    }

    /// A number with currency, percent, a unit or a year, said with a claim verb, about a third party.
    private static func claim(in sentence: String) -> LookupCandidate? {
        let range = NSRange(sentence.startIndex..., in: sentence)
        guard numberExpression.firstMatch(in: sentence, range: range) != nil,
              claimVerbExpression.firstMatch(in: sentence, range: range) != nil else { return nil }
        let cleaned = sentence.replacingOccurrences(of: fillerExpression, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".?!,;:")))
        let cleanedRange = NSRange(cleaned.startIndex..., in: cleaned)
        guard !cleaned.isEmpty, personalExpression.firstMatch(in: cleaned, range: cleanedRange) == nil,
              let number = numberExpression.firstMatch(in: cleaned, range: cleanedRange),
              let verb = claimVerbExpression.firstMatch(in: cleaned, range: cleanedRange) else { return nil }
        let words = cleaned.split(separator: " ", omittingEmptySubsequences: true)
        guard words.count >= 3 else { return nil }
        if words.count <= 16 { return LookupCandidate(term: words.joined(separator: " "), kind: .claim) }
        func wordIndex(_ location: Int) -> Int {
            let prefix = (cleaned as NSString).substring(to: min(location, (cleaned as NSString).length))
            return prefix.split(separator: " ", omittingEmptySubsequences: true).count
        }
        let numberIndex = wordIndex(number.range.location), verbIndex = wordIndex(verb.range.location)
        let start = max(0, min(numberIndex, verbIndex) - 4)
        let end = min(words.count, max(numberIndex, verbIndex) + 4, start + 16)
        let term = words[start..<end].joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ".?!,;:"))
        return LookupCandidate(term: term, kind: .claim)
    }

    /// Fallback for an explicit request: the longest run (up to three words) of uncommon words.
    private func distinctive(in text: String) -> LookupCandidate? {
        let words = Self.tokens(text)
        var best: [Token] = []
        var current: [Token] = []
        func consider() {
            let length = current.reduce(0) { $0 + $1.core.count }
            if length >= 5, length >= best.reduce(0, { $0 + $1.core.count }) { best = current }
            current = []
        }
        for (offset, token) in words.enumerated() {
            let lower = token.lower.replacingOccurrences(of: "’", with: "'")
            let uncommon = token.core.count >= 4 && !Self.commonWords.contains(lower) && !Self.nameStopWords.contains(lower)
                && !token.core.allSatisfy(\.isNumber) && excludedTokens.isDisjoint(with: Self.words(token.core))
            if uncommon, current.isEmpty || (Self.adjacent(text, current[current.count - 1], token) && current.count < 3) {
                current.append(token)
            } else {
                consider()
                if uncommon { current = [token] }
            }
            if offset == words.count - 1 { consider() }
        }
        guard let first = best.first, let last = best.last else { return nil }
        return LookupCandidate(term: String(text[first.range.lowerBound..<last.coreRange.upperBound]), kind: .term)
    }

    // MARK: Word lists

    private static let connectors: Set<String> = ["of", "and", "&", "de", "la", "van", "von", "der", "da", "del"]
    private static let honorifics: Set<String> = ["dr", "mr", "mrs", "ms", "miss", "prof", "professor", "sir", "dame"]
    private static let unitWords: Set<String> = ["customers", "users", "employees", "people", "percent", "million", "billion",
        "thousand", "hours", "days", "weeks", "months", "years", "minutes", "dollars", "times", "patients", "labs", "sites"]
    private static let commonCompanyWords: Set<String> = ["inc", "corp", "corporation", "co", "company", "llc", "ltd", "gmbh", "plc", "ag", "sa",
        "labs", "lab", "technologies", "technology", "tech", "systems",
        "partners", "ventures", "group", "holdings", "health", "healthcare", "software",
        "analytics", "robotics", "ai", "cloud", "networks", "network", "bank", "university", "institute", "foundation", "fund",
        "studio", "studios", "media", "solutions", "services", "platform", "data", "games", "motors", "energy", "financial",
        "associates", "consulting", "diagnostics", "genomics", "sciences", "medical", "hospital", "clinic", "agency", "store",
        "app", "pay", "notebook", "office", "drive", "docs", "sheets", "maps", "search", "pro", "plus"]
    private static let companyWords = commonCompanyWords
    /// One-word English country names ("France", "Japan"), from the system's region list.
    private static let countryNames: Set<String> = {
        let english = Locale(identifier: "en_US")
        return Set(Locale.Region.isoRegions.compactMap { region -> String? in
            guard let name = english.localizedString(forRegionCode: region.identifier),
                  !name.contains(" "), name.allSatisfy(\.isLetter) else { return nil }
            return name.lowercased()
        })
    }()
    private static let affiliationWords: Set<String> = ["from", "at"]
    private static let placeWords: Set<String> = ["san", "santa", "los", "las", "new", "north", "south", "east", "west", "united",
        "bay", "valley", "city", "county", "state", "street", "avenue", "island", "islands", "lake", "mount", "river", "beach",
        "kingdom", "republic", "coast", "heights", "park"]
    private static let smallTalk = ["how are you", "how's it going", "how is it going", "how was your", "how have you been",
        "nice to meet", "good to see", "great to see", "thanks for having", "thanks for joining", "thank you for",
        "can you hear me", "you're on mute", "you are on mute", "see you", "talk soon", "have a good", "have a great",
        "happy holidays", "happy new year", "merry christmas", "good morning", "good afternoon", "good evening",
        " the weather", "weekend", "vacation", "holiday"]
    /// Capitalized words that are not names: openers, days, months, roles, everyday abbreviations.
    private static let nameStopWords: Set<String> = [
        "i", "i'm", "i’m", "i'll", "i’ll", "i've", "i’ve", "i'd", "i’d", "ok", "okay", "yeah", "yes", "no", "nope", "hi", "hey",
        "hello", "thanks", "thank", "sorry", "sure", "right", "well", "so", "and", "but", "or", "the", "a", "an", "this", "that",
        "these", "those", "it", "it's", "it’s", "we", "we're", "we’re", "you", "your", "they", "he", "she", "his", "her", "my",
        "our", "what", "when", "where", "why", "how", "who", "which", "if", "then", "also", "just", "maybe", "actually",
        "basically", "great", "cool", "awesome", "perfect", "good", "nice", "oh", "um", "uh", "like", "today", "tomorrow",
        "yesterday", "morning", "afternoon", "evening", "tonight", "monday", "tuesday", "wednesday", "thursday", "friday",
        "saturday", "sunday", "january", "february", "march", "april", "may", "june", "july", "august", "september",
        "october", "november", "december", "mr", "mrs", "ms", "dr", "prof", "professor", "sir", "god", "english", "american",
        "zoom", "teams", "slack", "gmail", "ceo", "cto", "cfo", "coo", "cmo", "cro", "vp", "svp", "evp", "hr", "pr", "ai", "ml",
        "am", "pm", "us", "uk", "eu", "usa", "faq", "fyi", "asap", "eta", "tbd", "etc", "q", "chapter", "section", "article",
        "room", "page", "version", "step", "phase", "option", "slide", "table", "figure", "line", "item", "number", "level",
        "tier", "round", "series", "week", "day", "year", "month", "quarter", "part", "stage", "please", "let", "let's",
        "let’s", "there", "here", "now", "all", "any", "some", "one", "two", "three", "first", "second", "next", "last",
        "is", "are", "was", "were", "do", "does", "did", "can", "could", "would", "should", "will", "not", "don't", "don’t",
        "absolutely", "exactly", "totally", "definitely", "anyway", "alright", "wow", "hmm", "mm", "ah", "huh", "mister"]
    /// Ordinary words, for trimming sentence openers and for the explicit-request fallback.
    private static let commonWords: Set<String> = Set(("""
        a about above actually after again against all almost also always am an and another any anyone anything are around as ask asked
        at away back bad basically be because been before being believe best better between big bit both but by call called came can
        cannot case certain change check clear come comes coming company could couple customer customers data day days decide
        definitely did different do does doing done down during each early easy else end enough even ever every everyone everything
        exactly example fact feel few find fine first for found from front full get gets getting give given go goes going gone good
        got great group guess had half happen happy hard has have having he hear heard help her here high him his hold hope how idea
        if important in interest interested interesting into is issue it its itself just keep kind know known last later least less
        let life like likely little long look looking lot lots made make makes making many market maybe me mean meet meeting mention
        mentioned might mind more most move much must my myself need needs never new next nice no not nothing now number of off often
        oh okay on once one only open or other others our out over own part people perfect person pick place plan point possible
        pretty probably problem process product products project pull put question quick quickly quite rather real really reason
        right run said same saw say saying says second see seem seems sense set she should show side since small so some someone
        something sometimes soon sort sound sounds speak start started still stuff such suppose sure take taking talk talked talking
        team tell than thank thanks that the their them then there these they thing things think thinking this those though thought
        through time times to today together told too took top totally toward tried true try trying turn two under understand until
        up us use used using very want wanted wants was way ways we week well went were what whatever when where whether which while
        who whole why will wish with within without wonder work working works would yeah year years yes yet you your yourself
        able across ago ahead already although amazing anyway anyone appreciate area basically become begin behind below beyond
        bring brought build building business buy came care cause certainly chance close coming company completely consider
        continue cost costs couple course current currently decision details different direction discuss discussed doing during
        either especially everybody everywhere expect experience explain fair far fast feedback figure final finally focus follow
        following forward free friend fun further future general generally getting goal goals hand happened having head heard
        hello help helpful hey honestly hour hours however huge imagine include including information instead issue issues
        itself job keep later learn leave less level likely line list listen live longer love lower main mainly means meeting
        meetings mentioned middle minute minutes moment money month months morning move moving name nearly necessarily needed
        nobody normal note notes obviously offer office okay order organization outside overall page particular particularly
        past pay perhaps phone picture piece plan plans play please plus position power present price pricing probably program
        progress pull quality question questions quickly ready reach read realize recently remember report request rest result
        results return review role room round save saying school second seeing send sent series service services share short
        shot similar simple simply single sit situation slightly somebody somewhere speaking specific spend spent step steps
        stop story strong structure stuff support supposed system systems taken talks task terms test thanks third thoughts
        three timeline today topic total tough track train type typically update updates usually value various version view
        wait walk watch week weeks welcome whatever wide wonderful word words world worth write wrong yesterday
        what's that's it's there's here's let's don't doesn't didn't can't won't isn't aren't wasn't i'm you're we're
        they're i've we've you've i'll we'll you'll i'd we'd you'd he's she's their they them
        """).split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))
}
