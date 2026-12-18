import Foundation

/// Never encoded or added to the meeting's searchable, exportable or remote context.
public struct PersonalReply: Sendable {
    public let text: String?
    public let saved: [PersonalAnswer]
    public let current: [MeetingNoteSource]
    public let gaps: [String]
    public let caveat: String?
    public var label: String {
        if text == nil { return "Needs confirmation" }
        if current.isEmpty, saved.contains(where: { $0.syncInfo != nil }) { return "From your sources" }
        return current.isEmpty ? "Saved answer" : "Meeting notes"
    }
}

public struct PersonalAnswerIndex {
    private struct Key {
        let normalized: String
        let canonical: String
        let topic, intent, quantities, qualifiers: Set<String>
        let setting: Set<String>?
        private static let constraints: Set<String> = [
            "before", "after", "not", "without", "default", "prod", "production", "deployed",
            "staging", "local", "live", "previous", "next", "prior", "current", "last", "now"
        ]
        // Normalize conversational phrases before tokenization. Keep these out of
        // the literal key so exact quotes still win and conflicts stay visible.
        private static let spokenForms: [(NSRegularExpression,String)] = [
            (#"\b(?:has|have|had) (?:the )?(?:authority|permission) to\b"#,"can approve"),
            (#"\b(?:gave|gives|give) (?:the )?(?:go ahead|green light) (?:on|for|to)\b"#,"approves"),
            (#"\b(?:signed|signs|sign) off (?:on|for)\b"#,"approves"),
            (#"\b(?:holds?|has|have|owns?) (?:the )?rights? (?:to|over|for)\b"#,"owns"),
            (#"\b(?:takes? care of|is responsible for|is in charge of|looks after)\b"#,"handles"),
            // Ownership of work can mean responsibility. Ownership of assets cannot.
            (#"^who owns (?=(?:the |our |this )?(?:[\p{L}-]+ ){0,2}(?:renewals?|rollout|migration|handoff|escalations?|follow up|onboarding|review|deployment|process|workstream|project|launch|incident response)\b)"#,"who handles "),
            (#"\b(off|on) line\b"#,"$1line"),
            (#"\b(?:wraps?|wrapped|wrapping) up\b"#,"close"),
            (#"\b(?:leav(?:e|ing)|left) out of\b"#,"missing from"),
            (#"\b(?:is|are|was|were) (?:permitted|allowed) to\b"#,"can"),
            (#"\b(?:takes?|took) over\b"#,"cover"),
            (#"\bkeep(?:s|ing)? track of\b"#,"track"),
            (#"\b(?:go|went|gone|goes) up\b"#,"increase"),
            (#"\b(?:go|went|gone|goes) down\b"#,"decrease"),
            (#"^what (?:pushed|drove) up\b"#,"why did increase"),
            (#"^what (?:pushed|drove) down\b"#,"why did decrease"),
            (#"\b(?:roll back|rolling back)\b"#,"rollback"),
            (#"\b(?:kick|kicks|kicked) in\b"#,"start"),
            (#"\b(?:led to|resulted in|brought about)\b"#,"caused"),
            (#"\b(?:held|holds|holding) up\b"#,"delayed"),
            (#"\b(?:left out of|excluded from)\b"#,"missed"),
            (#"\b(?:paying|pay|paid) less\b"#,"fee drop"),
            (#"\b(?:per|each|every) month\b"#,"monthly"),
            (#"\b(?:in|during) (?:the )?course of\b|\bduring\b"#,"in")
        ].map { (try! NSRegularExpression(pattern:$0.0),$0.1) }

        init(_ raw: String) {
            normalized = QuestionSpans.normalized(raw)
            var scope = Self.constraints.intersection(normalized.split(separator: " ").map(String.init))
            // "If ... happens, what happens to ..." asks about the outcome.
            if normalized.hasPrefix("if "), normalized.contains(" what happens ") { scope.insert("after") }
            // In a location question "where do the files live" is not
            // a request for a deployed configuration.
            let location = normalized.hasPrefix("where do") && normalized.hasSuffix(" live")
            if location { scope.remove("live") }
            qualifiers = scope
            // Equivalent questions must enter the same conflict check even
            // when one of the sources matches the spoken wording exactly.
            canonical = normalized
                .replacingOccurrences(of: #"^who (?:(?:has|gets) (?:the )?(?:final say|last word) (?:on|over)|signs off on) "#,
                                       with: "who approves ", options: .regularExpression)
                .replacingOccurrences(of: #"\bmax\b"#, with: "maximum", options: .regularExpression)
                .replacingOccurrences(of: #"\bmin\b"#, with: "minimum", options: .regularExpression)
            setting = Self.settingSubject(canonical)
            var text = canonical
                .replacingOccurrences(of: "sign off on", with: "approve")
                .replacingOccurrences(of: "signs off on", with: "approve")
                .replacingOccurrences(of: "green light", with: "approve")
                .replacingOccurrences(of: "roll out", with: "rollout")
                .replacingOccurrences(of: "how much time", with: "how long")
                .replacingOccurrences(of: "how many weeks", with: "how long")
            for (pattern, replacement) in Self.spokenForms {
                let range = NSRange(text.startIndex...,in:text)
                if pattern.firstMatch(in: text, range: range) != nil {
                    text = pattern.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
                }
            }
            intent = SpokenAnswers.intent(text)
            var words = Set(SpokenAnswers.words(text).map { word in
                switch word {
                case "approv", "approve", "approves", "approval", "authorization", "authorize": "approve"
                case "deployment", "deploy", "rollout": "rollout"
                case "price", "pricing", "cost", "fee": "cost"
                case "trial", "pilot": "pilot"
                default: word
                }
            }).subtracting(["duration","long","take","takes","time","typically","usually","exactly","would","please","need","needed","can","could","does","did","must","able","allowed","supposed"])
            if intent.contains("who") {
                if words.contains("rollback") { words.remove("release") }
                if words.contains("validate") { words.remove("validate"); words.insert("review") }
                if text.hasSuffix(" to") { words.remove("send") }
            }
            if intent.contains("why") { words.subtract(["cause","led"]) }
            if intent.contains("when") { words.subtract(["period","spend","expect"]) }
            if intent.contains("where") {
                words.subtract(["put","send"])
                if location { words.remove("live"); words.insert("store") }
            }
            if intent.contains("who"), words.remove("revise") != nil { words.insert("change") }
            if intent.contains("why") {
                if words.contains("timeframe"), words.remove("move") != nil { words.insert("change") }
                if words.remove("suspend") != nil { words.insert("stop") }
            }
            topic = words
            quantities = LiveAnswerIndex.numbers(text)
        }

        // A previous call may use an entirely different verb from the
        // identifier. Keep scope words (plan, module, environment, customer)
        // and use literal terms here: broad synonyms merge uploads/imports.
        private static let settingWords: Set<String> = [
            "retention","timeout","limit","size","ttl","threshold","interval","default",
            "maximum","minimum","retry","retries","attempts","delay","enabled"
        ]
        private static let grammar: Set<String> = [
            "a","an","the","our","we","you","your","for","this","that","in","of","to",
            "what","how","s","can","do","does","is","are","be","set","setting",
            "current","now","right","currently","still","long","many","much"
        ]
        private static let units: Set<String> = [
            "day","days","hour","hours","minute","minutes","second","seconds",
            "ms","milliseconds","week","weeks","month","months","year","years"
        ]
        private static let retained: Set<String> = [
            "keep","keeps","keeping","kept","retain","retains","retaining","retained","store","stores","storing","stored"
        ]
        private static let amounts: Set<String> = [
            "one","two","three","four","five","six","seven","eight","nine","ten","eleven","twelve",
            "thirteen","fourteen","fifteen","sixteen","seventeen","eighteen","nineteen","twenty",
            "thirty","forty","fifty","sixty","seventy","eighty","ninety","hundred","thousand"
        ]
        static func settingSubject(_ text: String) -> Set<String>? {
            let tokens = text.split(separator: " ").map(String.init)
            var words = Set(tokens)
            let interval = words.contains("long") || !words.isDisjoint(with: units)
            if interval && !words.isDisjoint(with: retained) {
                words.subtract(retained)
                words.insert("retention")
            }
            if (text.hasPrefix("how long until ") || text.hasPrefix("how long before ")) &&
               (text.hasSuffix(" expire") || text.hasSuffix(" expires")) {
                words.subtract(["until","before","expire","expires"])
                words.insert("retention")
            }
            if words.contains("retention") {
                words.remove("period")
                if text.contains("new retention") { words.remove("new") }
            }
            if text.contains("times out") || text.contains("time out") {
                words.subtract(["times","time","out","before","until"])
                words.insert("timeout")
            }
            if text.hasPrefix("how large can ") || text.hasPrefix("how big can ") {
                words.subtract(["large","big"])
                words.formUnion(["maximum","size"])
            }
            guard !words.isDisjoint(with: settingWords) else { return nil }
            // In “still 30 days?” 30 is the proposed value, not a name.
            if !words.isDisjoint(with: ["timeout","retention","interval","delay"]) {
                // Ignore only a proposed duration immediately before a time unit.
                // A number elsewhere can be part of a product or module name.
                if interval {
                    var kept = tokens
                    for i in tokens.indices.reversed() where units.contains(tokens[i]) {
                        var start = i
                        while start > 0, amounts.contains(tokens[start-1]) || Int(tokens[start-1]) != nil { start -= 1 }
                        kept.removeSubrange(start..<i)
                    }
                    words.subtract(Set(tokens).subtracting(kept))
                    if words.contains("still") { words.remove("have") }
                }
                words.subtract(units)
            }
            words.subtract(grammar)
            if words.remove("logs") != nil { words.insert("log") }
            return words
        }

        // A code limit names a quantity, while speech normally asks "how many
        // can ...?". Require its complete subject. Extra scope words must be
        // corroborated by the file path. Never infer use, minimum or deployment.
        func capacityScore(against key: Key, draft: PersonalAnswerDraft) -> Int? {
            guard draft.source == .github, key.topic.contains("maximum"),
                  quantities.isEmpty, key.quantities.isEmpty,
                  qualifiers.subtracting(["local"]).isEmpty,
                  !Self.unsafeCapacity.contains(where: { (" " + canonical + " ").contains(" " + $0 + " ") }),
                  canonical.range(of: #"\b(?:maximum|at most|upper bound|limit|cap|up to|largest|biggest)\b|\bhow (?:many|large|big|much)\b.*\b(?:can|could|allowed|supported|fit|accept|handle|hold)\b|\bhow many (?:seconds?|minutes?|hours?|days?)\b.*\b(?:retention|timeout|expiry|expiration)\b"#, options: .regularExpression) != nil else { return nil }
            let units = ["megabyte":"mb","gigabyte":"gb","kilobyte":"kb","byte":"bytes","mb":"mb","kb":"kb","gb":"gb","minute":"minutes","second":"seconds","hour":"hours","day":"days"]
            let sizeBound = draft.answer.range(of: #"\b(?:mb|gb|kb|bytes)\."#, options:.regularExpression) != nil
            if sizeBound && canonical.contains("how many") { return nil }
            if !sizeBound && canonical.contains("how large") && !key.topic.contains("size") { return nil }
            var terms = topic.subtracting(["maximum","number","handle","send","contain","hold","support","fit","accept","cap","limit","upper","bound","most","biggest","largest","configuration","config","code","local","allowed","add"])
            if canonical.contains("at once") { terms.remove("once") }
            for (word, unit) in units where terms.contains(word) {
                guard draft.answer.lowercased().contains(" " + unit + ".") else { return nil }
                terms.remove(word)
            }
            var subject = key.topic.subtracting(["maximum"])
            if sizeBound {
                terms.remove("size");subject.remove("size")
            }
            guard !subject.isEmpty, subject.isSubset(of:terms) else { return nil }
            let rest=terms.subtracting(subject)
            if !rest.isEmpty {
                let path = String(draft.title.prefix { $0 != "#" })
                guard rest.isSubset(of:SpokenAnswers.words(path)) else { return nil }
            }
            return 90
        }
        // A question may specify the module as well as the setting.
        // Validate the entire setting against the identifier and every
        // remaining term against the checkout path, never its revision.
        func settingScore(against key: Key, draft: PersonalAnswerDraft) -> Int? {
            guard draft.source == .github, !key.topic.contains("maximum"),
                  !key.topic.isEmpty, key.topic.isSubset(of: topic),
                  Self.isSetting(draft),
                  quantities == key.quantities, qualifiers.subtracting(["local"]) == key.qualifiers,
                  intent.isSubset(of: ["scope","duration","when","count","amount"]),
                  canonical.range(of: #"\b(?:actual|used|deployed|prod|production|live|currently|average|remaining|yesterday|instead|why|should|would|could)\b"#, options: .regularExpression) == nil else { return nil }
            let rest = topic.subtracting(key.topic).subtracting(["local","config","configur","configuration","code","set","setting"])
            if !rest.isEmpty {
                let path = String(draft.title.prefix { $0 != "#" })
                guard rest.isSubset(of: SpokenAnswers.words(path)) else { return nil }
            }
            return 88
        }

        static func isSetting(_ draft: PersonalAnswerDraft) -> Bool {
            draft.source == .github && (draft.answer.hasPrefix("The local code sets the ") ||
                                       draft.answer.hasPrefix("GitHub main sets the "))
        }

        private static let unsafeCapacity = ["min","minimum","average","typical","currently","remaining","already","actual","used","yesterday","prod","staging","production","deployed","live","default"]

        func score(against key: Key) -> Int? {
            if canonical == key.canonical { return 1000 }
            guard !topic.isEmpty, !key.topic.isEmpty, quantities == key.quantities,
                  qualifiers == key.qualifiers else { return nil }
            guard (intent.isEmpty && key.intent.isEmpty) || !intent.isDisjoint(with: key.intent) else { return nil }
            let specific: Set<String> = ["pilot", "full", "production", "test", "annual", "monthly", "internal", "external", "maximum", "minimum", "not", "before", "after"]
            let hits = topic.intersection(key.topic)
            // Matching a delivery date requires the same object, period
            // and audience qualifiers. Other kinds of dates stay distinct.
            if intent.contains("when"), hits.count >= 2,
               topic.symmetricDifference(key.topic) == ["publish"],
               (normalized.contains(" get ") || key.normalized.contains(" get ")),
               topic.intersection(specific) == key.topic.intersection(specific) { return 65 }
            // A missing timing verb is safe only when the request is about
            // an expected arrival and the full subject still matches.
            if intent.contains("when"), hits.count >= 2,
               topic.symmetricDifference(key.topic) == ["arrive"],
               (normalized + " " + key.normalized).contains("expect") { return 65 }
            guard topic.intersection(specific) == key.topic.intersection(specific),
                  hits.count >= 2 || (hits == topic && hits == key.topic && !intent.isEmpty),
                  hits.count * 4 >= topic.count * 3, hits.count * 4 >= key.topic.count * 3 else { return nil }
            return 100 * hits.count / topic.union(key.topic).count
        }
    }
    private let monitoringCode: Bool
    private var settingsBySubject = [Set<String>: [Int]]()
    private var rows: [(PersonalAnswer, Key)] = []
    private var inverted: [String: [Int]] = [:]
    private var exact: [String: [Int]] = [:]
    // Keep the reply index inside the same scoped, in-memory snapshot as
    // questions. Only finalized, complete Granola exchanges can contribute.
    private var replyTerms: [String: [Int]] = [:]
    private var explanations: [String: [Int]] = [:]

    public init(_ answers: [PersonalAnswer], monitoringCode: Bool = false) {
        self.monitoringCode = monitoringCode
        for item in answers where !item.retired && !item.draft.isOpen {
            // Manually saved Git excerpts are snapshots. They cannot stand in
            // for an unavailable setting after monitoring has been enabled.
            if monitoringCode && item.draft.source == .github && item.syncInfo == nil { continue }
            let key = Key(item.draft.question)
            exact[key.normalized, default: []].append(rows.count)
            if (item.draft.source == .granolaConnected || item.draft.source == .granola),
               !item.draft.partial, item.draft.answer.count <= 800, item.draft.question.count <= 600 {
                for term in SpokenAnswers.words(item.draft.answer) where term.count >= 3 {
                    replyTerms[term, default: []].append(rows.count)
                }
            }
            if AnswerEvidence.parts(item.draft.question) == nil {
                if let subject = key.setting,
                   Key.isSetting(item.draft) || Self.isGranola(item) {
                    settingsBySubject[subject, default: []].append(rows.count)
                }
                for term in key.topic { inverted[term, default: []].append(rows.count) }
                if SpokenAnswers.explains(item.draft.answer) {
                    for term in SpokenAnswers.causeTopic(SpokenAnswers.words(item.draft.answer)) {
                        explanations[term, default: []].append(rows.count)
                    }
                }
            }
            rows.append((item, key))
        }
    }

    public var isEmpty: Bool { rows.isEmpty }

    // A deployment question requires explicit evidence in the answer body.
    // A local constant, past reply, heading or file modification cannot prove it.
    private static let environments: Set<String> = ["prod","production","deployed","live"]
    private static let technical: Set<String> = [
        "timeout","timeouts","api","http","routes","route","endpoint","endpoints","setting","settings",
        "configured","configuration","config","environment","server","database","model","version",
        "limit","limits","size","retention","ttl","retries","threshold","interval","enabled","default",
        "running","hosted","retry","feature","flags","rollout","cluster","region"
    ]
    public static func requiresDeploymentEvidence(_ question: String) -> Bool {
        let normalized = QuestionSpans.normalized(question)
        let tokens = Set(normalized.split(separator: " ").map(String.init))
        return !environments.isDisjoint(with: tokens) &&
            (!technical.isDisjoint(with: tokens) || tokens.contains("deployed") ||
             Key.settingSubject(normalized) != nil)
    }

    public static func supportsDeployment(_ body: String) -> Bool {
        let text = QuestionSpans.normalized(body)
        guard !body.contains("?"), !environments.isDisjoint(with: text.split(separator: " ").map(String.init)) else { return false }
        return text.range(of: #"\b(?:default|local|checkout|example|staging|plan|planned|expect|expected|will|would|might|should|could|if|not|isn t|don t|doesn t|unknown|unverified|unconfirmed|uncertain|verify|check|confirm|pending|proposed|previously|used to|was|were|last (?:month|year|quarter|week))\b"#,
                          options: .regularExpression) == nil
    }

    private static let settings: Set<String> = [
        "timeout","limit","size","retention","ttl","threshold","interval","version","region","retry"
    ]
    private static func supportsSetting(_ question: String, in body: String) -> Bool {
        let requested = settings.intersection(QuestionSpans.normalized(question).split(separator: " ").map(String.init))
        return requested.isEmpty || requested.isSubset(of: QuestionSpans.normalized(body).split(separator: " ").map(String.init))
    }

    // A bare causal follow-up has no independent lookup key. Require two
    // subject terms in both the observation and the literal explanation.
    // Retain all matches so conflicting explanations still produce a hold.
    private func causes(of observation: String, prompt: String) -> [PersonalAnswer] {
        let topic = SpokenAnswers.causeTopic(SpokenAnswers.words(observation))
        var overlap: [Int:Int] = [:]
        for term in topic {
            for id in explanations[term] ?? [] { overlap[id, default: 0] += 1 }
        }
        // A paraphrased observation may use the earlier question's noun.
        // A second shared term must still occur in the actual explanation.
        let subject = SpokenAnswers.causeTopic(SpokenAnswers.words(prompt)).subtracting(topic)
        return overlap.keys.sorted().compactMap { id in
            guard overlap[id, default: 0] >= 2 ||
                    !subject.isDisjoint(with: SpokenAnswers.words(rows[id].0.draft.answer)) else { return nil }
            return rows[id].0
        }
    }

    private static func sharesPhrase(_ question:String, _ reply:String, _ anchors:Set<String>) -> Bool {
        let words = question.split(separator:" ").map(String.init)
        for (a,b) in zip(words,words.dropFirst()) {
            let phrase = a + " " + b
            // Compare stems with stems, but require the actual adjacent words
            // in the source too. This preserves plurals such as "parking permits".
            if (" " + reply + " ").contains(" " + phrase + " "),
               SpokenAnswers.words(phrase).intersection(anchors).count >= 2 { return true }
        }
        return false
    }

    /// Conversation openers like "did I understand that?" often lack the
    /// subject. Recover a quote only for a distinctive, unambiguous passage.
    /// Never promote a topical mention to a number, owner, cause or commitment.
    private func pastPassage(_ key: Key) -> [PersonalAnswer] {
        guard !replyTerms.isEmpty, key.quantities.isEmpty, key.qualifiers.isEmpty,
              !Self.requiresDeploymentEvidence(key.normalized),
              key.intent.isSubset(of:["where","how","scope"]),
              key.normalized.range(of:#"\b(?:should|promis\w*|commit\w*|agree\w*|approv\w*|must|shall|will|price|cost|how many|how much|not|never|without|deadline|limit|maximum|minimum|current|production)\b"#,options:.regularExpression) == nil else { return [] }
        let topic = key.topic.subtracting(["fit","workflow","discuss","explain","suggest","using","use","kind","different","block","dur"])
        guard topic.count >= 2 else { return [] }
        var counts = [Int:Int]()
        for term in topic {
            for i in replyTerms[term] ?? [] { counts[i,default:0] += 1 }
        }
        var found=[PersonalAnswer]()
        for (index,count) in counts where count >= 2 && count*3 >= topic.count*2 {
            let (answer, prompt) = rows[index]
            let body = answer.draft.answer
            // Keep negated terms local to the same phrase.
            let evidence = QuestionSpans.normalized(body)
                .replacingOccurrences(of: "not enabled", with: "disabled")
                .replacingOccurrences(of: "not allowed", with: "forbidden")
            let common = SpokenAnswers.words(evidence).intersection(topic)
            let combined = common.union(prompt.topic.intersection(topic))
            guard combined == topic,
                  common.contains(where: { (replyTerms[$0]?.count ?? 0) <= 4 }),
                  common.count >= 3 || !common.isDisjoint(with:prompt.topic) ||
                  Self.sharesPhrase(key.normalized, QuestionSpans.normalized(body), common),
                  !common.isSubset(of:["file","data","room","user","tool","team","company","system","type","project"]),
                  !body.contains("?"), !AnswerEvidence.unsafe(body),
                  PreparedReplies.supports(PreparedReplies.roleOrBalance(key.normalized),in:body) else { continue }
            found.append(answer)
        }
        guard let only = found.first, found.allSatisfy({$0.draft.answer == only.draft.answer}) else { return [] }
        let peers = exact[QuestionSpans.normalized(only.draft.question)] ?? []
        guard peers.allSatisfy({ rows[$0].0.draft.answer == only.draft.answer }) else { return [] }
        return found
    }

    private static func isGranola(_ item: PersonalAnswer) -> Bool {
        item.draft.source == .granolaConnected || item.draft.source == .granola
    }

    // Only scanner-backed settings in this sync may lead a comparison.
    // Never arbitrate two different code values by file date or meeting date.
    private static func syncedSetting(_ item: PersonalAnswer) -> Bool {
        let draft = item.draft
        guard draft.source == .github, item.syncInfo != nil, !draft.lines.isEmpty else { return false }
        return Key.isSetting(draft) || draft.answer.hasPrefix("GitHub main declares ") ||
            draft.answer.hasPrefix("The local code declares ")
    }

    private func hits(_ text: String) -> [PersonalAnswer] {
        let key = Key(text)
        let requirement = PreparedReplies.roleOrBalance(key.normalized)
        let period = PreparedReplies.metricPeriod(key.normalized)
        let candidates = Set((exact[key.normalized] ?? []) + key.topic.flatMap { inverted[$0] ?? [] })
        var best = 0, found = [PersonalAnswer](), code = [PersonalAnswer](), codeScore = 0
        for id in candidates.sorted() {
            let (answer, other) = rows[id]
            let match: Int?
            // A path is case sensitive. Normalizing punctuation alone
            // would equate /v1/groups and /v1-groups.
            if other.normalized.contains("endpoint"),
               let path = answer.draft.question.split(separator: " ").first(where: { $0.hasPrefix("/") }),
               !text.split(separator: " ").contains(path) { continue }
            if answer.draft.source == .github && key.canonical != other.canonical {
                if other.topic.contains("maximum") {
                    match = key.capacityScore(against: other, draft: answer.draft)
                } else {
                    match = key.settingScore(against: other, draft: answer.draft)
                        ?? (Key.isSetting(answer.draft) ? nil : key.score(against: other))
                }
            } else {
                match = key.score(against: other)
            }
            guard let score = match,
                  score == 1000 || PreparedReplies.supports(period, in: other.normalized + " " + answer.draft.answer),
                  score == 1000 || PreparedReplies.supports(requirement, in: answer.draft.answer) else { continue }
            // A shorter setting can also match through its enclosing module path.
            // Prefer the named setting. Keep ties and all same-subject values below.
            if Self.syncedSetting(answer) {
                if score > codeScore { codeScore = score; code = [answer] }
                else if score == codeScore { code.append(answer) }
            }
            if score > best { best = score; found = [answer] }
            else if score == best { found.append(answer) }
        }
        // Exact historical wording must not outscore an equivalent code
        // question. Include every setting with this subject, preserving
        // conflicting values even if one of them was an exact match.
        let peers = (key.setting.flatMap { settingsBySubject[$0] } ?? []).map { rows[$0].0 }
        if !code.isEmpty || peers.contains(where: Self.syncedSetting) {
            var seen = Set<UUID>()
            let hits = (code + peers + found).filter { seen.insert($0.id).inserted }
            return hits.filter(Self.syncedSetting) + hits.filter { !Self.syncedSetting($0) }
        }
        return found.isEmpty ? pastPassage(key) : found
    }

    /// Only a trusted, same-meeting prepared answer may displace a saved quote.
    /// An import timestamp alone says nothing about the age of the guidance.
    public func reply(_ question: String,
                      current: (String) -> (source: MeetingNoteSource, date: Date?, blocked: Bool)? = { _ in nil }) -> PersonalReply? {
        let longTurn = question.count > 600
        guard !longTurn || question.utf8.count <= 2048, !AnswerEvidence.unsafe(question) else { return nil }
        guard !rows.isEmpty || Self.requiresDeploymentEvidence(question) else { return nil }
        let cleaned: String
        var parts: [String]
        var matches: [[PersonalAnswer]]
        if longTurn && Self.requiresDeploymentEvidence(question) {
            // Check clauses against prep without doing a broad history search
            // or treating a whole conversation as deployment evidence.
            cleaned = question
            parts = AnswerEvidence.parts(question) ?? [question]
            matches = Array(repeating: [], count: parts.count)
        } else if longTurn {
            // Granola can put a long preamble and several questions in one
            // turn. Only reuse the complete exchange for a verbatim match
            // in this meeting's index. Retain peers for conflict checks.
            guard let ids = exact[QuestionSpans.normalized(question)],
                  ids.contains(where: { rows[$0].0.draft.source == .granolaConnected &&
                      rows[$0].0.draft.question == question }) else { return nil }
            cleaned = question
            parts = [question]
            matches = [ids.map { rows[$0].0 }]
        } else {
            cleaned = SpokenAnswers.repairedQuestion(question)
            parts = AnswerEvidence.parts(cleaned) ?? [cleaned]
            matches = parts.map(hits)
        }
        // A reviewed exchange can itself contain a multi-part question. Use
        // its whole reply only for that exact wording, never for one clause.
        if parts.count > 1, matches.allSatisfy(\.isEmpty), !parts.contains(where: Self.requiresDeploymentEvidence),
           let ids = exact[QuestionSpans.normalized(cleaned)] {
            parts = [cleaned]
            matches = [ids.map { rows[$0].0 }]
        }
        guard matches.contains(where: { !$0.isEmpty }) || parts.contains(where: Self.requiresDeploymentEvidence) else { return nil }
        var saved = [PersonalAnswer](), prep = [MeetingNoteSource](), lines = [String](), gaps = [String]()
        var uncertain = false, changed = false, deploymentGap = false
        var comparisons = [String]()
        var previous: String?
        for (offset, pair) in zip(parts, matches).enumerated() {
            let (part, matched) = pair
            let prior = previous
            previous = nil
            let dependent = offset > 0 && SpokenAnswers.asksPriorCause(QuestionSpans.normalized(part))
            let answers = dependent ? prior.map { causes(of:$0, prompt:parts[offset - 1]) } ?? [] : matched
            if dependent && answers.isEmpty { gaps.append(part); continue }
            for item in answers where !saved.contains(where: { $0.id == item.id }) { saved.append(item) }
            // Recheck a linked explanation against current guidance under
            // its actual question, never under an isolated "why?".
            let lookup = dependent ? answers.first?.draft.question ?? part : part
            let deployment = Self.requiresDeploymentEvidence(lookup)
            if let now = current(lookup) {
                if deployment {
                    guard let revision = now.date, revision <= Date(),
                          !answers.contains(where: { ($0.draft.date ?? .distantPast) > revision }),
                          Self.supportsDeployment(now.source.text),
                          Self.supportsSetting(lookup, in: now.source.text) else {
                        deploymentGap = true; gaps.append(part); continue
                    }
                }
                if dependent && !SpokenAnswers.explains(now.source.text) {
                    gaps.append(part); continue
                }
                let normalized = QuestionSpans.normalized(part)
                let requirement = PreparedReplies.roleOrBalance(normalized)
                if !PreparedReplies.supports(requirement, in: now.source.text) ||
                    !PreparedReplies.supports(PreparedReplies.metricPeriod(normalized), in: now.source.heading + " " + now.source.text) {
                    gaps.append(part); continue
                }
                prep.append(now.source)
                let differs = answers.filter { QuestionSpans.normalized($0.draft.answer) != QuestionSpans.normalized(now.source.text) }
                let newer = differs.allSatisfy { old in
                    // Only dated guidance can supersede historical replies.
                    // Local file timestamps never resolve conflicting facts.
                    guard old.draft.source != .github, old.draft.source != .knowledge,
                          let date = old.draft.date, let current = now.date, current <= Date() else { return false }
                    return current > date && !Calendar.current.isDate(current, inSameDayAs: date)
                }
                if answers.isEmpty && lines.contains(now.source.text) &&
                    SpokenAnswers.asksForEventTime(part) && SpokenAnswers.prerequisiteOnly(now.source.text) {
                    gaps.append(part)
                    continue
                }
                if now.blocked || !newer || AnswerEvidence.unsafe(now.source.text) {
                    uncertain = true; gaps.append(part); continue
                }
                changed = changed || !differs.isEmpty
                previous = now.source.text
                if !lines.contains(now.source.text) { lines.append(now.source.text) }
            } else if deployment {
                deploymentGap = true; gaps.append(part)
            } else if let first = answers.first {
                let code = answers.filter(Self.syncedSetting)
                let calls = answers.filter(Self.isGranola)
                if monitoringCode, code.isEmpty, !calls.isEmpty,
                   Key.settingSubject(QuestionSpans.normalized(lookup)) != nil ||
                   calls.contains(where: { Key($0.draft.question).setting != nil ||
                       $0.draft.question.contains(" endpoint ") || $0.draft.question.contains(" HTTP method ") }) {
                    comparisons.append("No verified code for this setting. Check before using the past reply.")
                    gaps.append(part)
                    continue
                }
                if let setting = code.first, !calls.isEmpty,
                   code.count + calls.count == answers.count,
                   code.allSatisfy({ $0.draft.answer == setting.draft.answer }),
                   calls.allSatisfy({ !$0.draft.partial && !$0.edited }),
                   let last = calls.max(by: { ($0.draft.date ?? .distantPast) < ($1.draft.date ?? .distantPast) }) {
                    // Keep the earlier words out of the speakable line.
                    // Don't infer deployment or compare quantities by stripping units.
                    let earlier = last.draft.answer
                    let note = earlier.count <= 180 ? "Earlier in Granola · “\(earlier)”"
                        : "Check the earlier Granola reply in Sources."
                    comparisons.append(note)
                    if !lines.contains(setting.draft.answer) { lines.append(setting.draft.answer) }
                    continue
                }
                guard answers.allSatisfy({ $0.draft.answer == first.draft.answer }) else {
                    uncertain = true; gaps.append(part); continue
                }
                previous = first.draft.answer
                if !lines.contains(first.draft.answer) { lines.append(first.draft.answer) }
            } else { gaps.append(part) }
        }
        let caveat = deploymentGap ? "Confirm the deployed setting. Local code and past replies cannot verify it."
            : uncertain ? "Check before quoting. The sources disagree or the scope is unclear."
            : changed ? "Newer guidance differs from the earlier answer. Check the sources below."
            : longTurn && !saved.isEmpty ? "Past reply to the full question. Check which parts it covers." : nil
        if let caveat { comparisons.insert(caveat, at: 0) }
        return PersonalReply(text: lines.isEmpty ? nil : lines.joined(separator: "\n"), saved: saved,
                             current: prep, gaps: gaps, caveat: comparisons.isEmpty ? nil : comparisons.joined(separator: "\n"))
    }
}
