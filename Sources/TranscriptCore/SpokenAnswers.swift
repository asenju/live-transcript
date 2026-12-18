import Foundation

/// The automation supplies alternate ways of asking about a fact. Only text
/// present at the cited line of this exact reviewed brief can become an answer.
public struct SpokenAnswers: Sendable {
    private struct File: Decodable {
        let version: Int
        let digest: String
        let cards: [Card]
    }
    private struct Card: Decodable {
        let line: Int
        let answer: String
        let questions, cues, intents: [String]
        let related: [Int]
    }
    private struct Entry: Sendable {
        let source: MeetingNoteSource
        let keys: [Set<String>]
        let phrases: Set<String>
        let prompts: Set<String>
        let cueSets: [Set<String>]
        let intentsByKey: [Set<String>]
        let answerTerms: Set<String>
        let terms, intents, questionIntents: Set<String>
        let numbers: Set<String>
        let specificDate, recurring: Bool
        let baseline, outcome, explains, personalAction: Bool
        let related: Set<Int>
    }
    private let entries: [Entry]
    private let vectors: ReplyVectors
    private let weights: [String: Double]
    let speechHints: [String]
    var count: Int { entries.count }
    var briefURL: URL? { entries.first?.source.url }

    public static func fileURL(for doc: PrepDocument) -> URL? {
        guard let digest = doc.automaticDigest, digest.count == 64, digest.allSatisfy(\.isHexDigit) else { return nil }
        return doc.sourceURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".agent/live-transcript/\(digest).json")
    }

    init?(_ doc: PrepDocument, cache: URL? = nil) {
        let root = doc.sourceURL.deletingLastPathComponent().deletingLastPathComponent().resolvingSymlinksInPath()
        guard let url = Self.fileURL(for: doc),
              url.resolvingSymlinksInPath() == root.appendingPathComponent(".agent/live-transcript").appendingPathComponent(url.lastPathComponent),
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? Int.max) <= 200_000,
              let data = try? Data(contentsOf: url), data.count <= 200_000,
              let file = try? JSONDecoder().decode(File.self, from: data),
              file.version == 1, file.digest == doc.automaticDigest, (1...40).contains(file.cards.count),
              let bytes = DailyMeetingBriefs.approvedBytes(for: doc, cacheDirectory: cache),
              let markdown = String(data: bytes, encoding: .utf8) else { return nil }
        let lines = markdown.components(separatedBy: "\n")
        let ids = Set(file.cards.map(\.line))
        guard ids.count == file.cards.count else { return nil }
        var blocked = Set<Int>(), sections = [Int:Bool](), code = false
        for (i, text) in lines.enumerated() {
            let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("\u{60}\u{60}\u{60}") || line.hasPrefix("~~~") { code.toggle() }
            if !code && line.hasPrefix("#") {
                let depth = line.prefix(while: { $0 == "#" }).count
                sections = sections.filter { $0.key < depth }
                sections[depth] = line.range(of: #"(?i)\b(private|internal|sensitive|transcript|personal background|speaker reminders|questions to ask|ask in this order|conversation so far|evidence and sources)\b"#, options: .regularExpression) != nil
            }
            if code || sections.values.contains(true) || line.hasPrefix("#") || line.hasPrefix("|") {
                blocked.insert(i+1)
            }
        }
        var items = [Entry](), frequencies = [String:Int]()
        var hints = [String](), used = Set<String>()
        for card in file.cards {
            guard card.line > 0, lines.indices.contains(card.line - 1), !blocked.contains(card.line),
                  (2...500).contains(card.answer.count), !card.answer.hasSuffix("?"),
                  (4...6).contains(card.questions.count), (4...10).contains(card.cues.count),
                  (1...4).contains(card.intents.count), card.related.count <= 3, Set(card.related).isSubset(of: ids),
                  (card.questions + card.cues).allSatisfy({ $0.count <= 180 && !AnswerEvidence.unsafe($0) }) else { return nil }
            let line = lines[card.line-1].components(separatedBy: " [source:")[0]
            guard line.contains(card.answer), !AnswerEvidence.unsafe(line), !line.contains("://"),
                  !line.trimmingCharacters(in: .whitespaces).hasPrefix("---"),
                  line.range(of: #"(?i)\b(unverified|unconfirmed|pending confirmation|private (?:only|notes?|message|email)|internal only|tbd|needs verification|do not (?:disclose|quote|share))\b|<!--|\[!"#, options: .regularExpression) == nil else { return nil }
            let keys = card.questions.map(Self.words), cues = card.cues.map(Self.words).filter { !$0.isEmpty }
            let facts = Self.words(card.answer)
            // Bias recognition toward a few terms that actually occur in the
            // reviewed answer. Do not feed whole questions or source metadata to speech.
            let spoken = " " + QuestionSpans.normalized(card.answer) + " "
            for cue in card.cues where hints.count < 36 {
                let phrase = QuestionSpans.normalized(cue)
                guard (4...38).contains(phrase.count), phrase.split(separator: " ").count <= 4,
                      phrase.allSatisfy({ $0.isLetter || $0 == " " }),
                      spoken.contains(" " + phrase + " "), used.insert(phrase).inserted else { continue }
                hints.append(phrase)
            }
            let terms = (keys + cues).reduce(facts) { $0.union($1) }
            for term in terms { frequencies[term, default: 0] += 1 }
            let source = MeetingNoteSource(id: "live-\(file.digest)-\(card.line)", title: doc.title,
                heading: card.questions[0], text: card.answer, url: doc.sourceURL, line: card.line)
            items.append(Entry(source: source, keys: keys,
                               phrases: Set((card.questions + [card.answer]).flatMap(Self.phrases)),
                               prompts: Set(card.questions.map { QuestionSpans.normalized($0) }), cueSets: cues,
                               intentsByKey: card.questions.map(Self.intent), answerTerms: facts, terms: terms, intents: Set(card.intents),
                               questionIntents: Set(card.questions.flatMap(Self.intent)),
                               numbers: LiveAnswerIndex.numbers(card.answer),
                               specificDate: card.answer.range(of: #"(?i)\b(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\s+\d|\b\d{1,4}[-/]\d{1,2}\b|\b(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday|tomorrow|today)\b"#, options: .regularExpression) != nil,
                               recurring: card.answer.range(of: #"(?i)\b(every|once|twice|daily|weekly|monthly|quarterly|yearly|each|annually|hourly|per (?:day|year|month|week))\b"#, options: .regularExpression) != nil,
                               baseline: (card.cues + card.questions).contains { $0.range(of: #"(?i)\b(?:baseline|initial|originally|original|previous|old|before the change|at first|starting point)\b"#, options: .regularExpression) != nil },
                               outcome: card.intents.contains("result") || card.cues.contains { $0.range(of: #"(?i)\b(?:outcome|after the change|improvement|reduced|result|new process)\b"#, options: .regularExpression) != nil },
                               explains: card.intents.contains("why") || Self.explains(card.answer),
                               personalAction: Self.describesPersonalAction(card.answer),
                               related: Set(card.related)))
        }
        entries = items
        speechHints = hints
        weights = frequencies.mapValues { 1 + log(Double(items.count + 1) / Double($0 + 1)) }
        vectors = ReplyVectors(file.cards.map { [$0.answer] + $0.questions })
    }

    private static let filler = Set("""
    actually after again ahead almost already anybody anything before bit both bring call certain come confirm
    different done else everybody everyone exactly first getting give going good happen help here idea keep
    last look many much next new now okay part person please point question quick really run second show
    someone sure take tell thing time today want way work working would able happens within during
    available later early exact rest real much
    """.split(separator: " ").map(String.init))

    // Recognition often revises "second" to "2nd" and "four" to
    // "4". Equate those forms for retrieval only. Keep cardinal and
    // ordinal values distinct and preserve units, decimals and currency.
    private static let numberSpelling: [String:String] = {
        let ordinals = ["first","second","third","fourth","fifth","sixth","seventh","eighth","ninth","tenth","eleventh","twelfth"]
        let counts = ["one","two","three","four","five","six","seven","eight","nine","ten","eleven","twelve"]
        var map = [String:String]()
        for (i, word) in ordinals.enumerated() {
            map[String(i + 1) + (i < 3 ? ["st","nd","rd"][i] : "th")] = word
            map[word + (i < 3 ? ["st","nd","rd"][i] : "th")] = word
            map[counts[i]] = String(i + 1)
        }
        return map
    }()
    static func repairedQuestion(_ question: String) -> String {
        // Keep these edits out of both the transcript and service prompts.
        // A corrected count ("how many months, sorry, how many weeks")
        // replaces the false start. Unrelated requests remain separate.
        return question.replacingOccurrences(
            of: #"(?i)\b(how many|how much|how long|where|when|which|who|what|why)\b[^,?;]{0,36}[,?]\s*(?:sorry|i mean|rather|actually|no)[, ]+\1\b"#,
            with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\b(who|what|when|where|how|which)\b([^?;]{5,85})[.,]\s+and\s+\1(?:['’]s)?[.?!]?$"#, with: "$1$2", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\b(how (?:many|much|long)|who|where|when|what|why|which)\b[^?;]{1,65}?\s+(?:sorry|scratch that|no i mean|i meant|rather)[, ]+\1\b"#, with: "$1", options: .regularExpression)
    }

    static func clauseKey(_ text: String) -> String {
        let value = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",.?! "))
        return value.split(whereSeparator: \.isWhitespace).map { word in
            let raw = String(word)
            return numberSpelling[raw] ?? raw
        }.joined(separator: " ")
    }

    private static func phrases(_ text: String) -> [String] {
        let tokens = QuestionSpans.normalized(text).split(separator: " ")
        guard tokens.count >= 4 else { return [] }
        return (3..<tokens.count).map { tokens[($0 - 3)...$0].joined(separator: " ") }
    }

    static func words(_ text: String) -> Set<String> {
        var words = PreparedReplies.words(text).subtracting(filler)
        let spoken = " " + QuestionSpans.normalized(text) + " "
        if spoken.contains(" final say ") || spoken.contains(" go ahead ") || spoken.contains(" green light ") ||
            spoken.contains(" final call ") || spoken.contains(" sign off ") || spoken.contains(" signs off ") { words.insert("approve") }
        if spoken.contains(" back on ") || spoken.contains(" back online ") || spoken.contains(" back up ") ||
            spoken.range(of: #"\b(?:bring|bringing|turn|turning|get|getting) [^,]{1,45} back\b"#, options: .regularExpression) != nil { words.insert("restart") }
        if spoken.range(of: #"\b(?:flagged|flag|bothered|worried|concerned|concerns|raised|objected to|took issue with|called out|troubled)\b"#, options: .regularExpression) != nil { words.insert("concern") }
        if spoken.contains(" held up ") || spoken.contains(" holding up ") ||
            spoken.contains(" slowing ") || spoken.contains(" slowed ") || spoken.contains(" bottleneck ") ||
            spoken.contains(" late ") || spoken.contains(" slowdown ") { words.insert("delay") }
        if spoken.contains(" bill ") || spoken.contains(" billing ") || spoken.contains(" billed ") ||
            spoken.contains(" invoice") || spoken.contains(" invoicing ") { words.insert("invoicing") }
        if spoken.contains(" team ") { words.insert("team") }
        if spoken.contains(" on time ") && (spoken.contains(" kept ") || spoken.contains(" prevented ")) { words.insert("delay") }
        if spoken.contains(" charges ") && spoken.contains(" off ") { words.formUnion(["error","invoicing"]) }
        if spoken.contains(" propose ") || spoken.contains(" proposed ") { words.insert("request") }
        if spoken.contains(" didn t agree ") || spoken.contains(" didn t match ") ||
            spoken.contains(" don t match ") || spoken.contains(" disagree ") { words.insert("mismatch") }
        if spoken.contains(" ask ") || spoken.contains(" asked ") { words.insert("request") }
        if text.range(of: #"(?i)\bhow (?:large|big)\b"#, options: .regularExpression) != nil {
            words.subtract(["large","big"])
        }
        for token in QuestionSpans.normalized(text).split(separator: " ") {
            let word = String(token)
            if let ordinal = numberSpelling[word], ordinal.first?.isLetter == true {
                words.insert(ordinal)
            } else if word == "second" { words.insert(word) }
        }
        // Compare inflected verbs from dictation with the base forms in
        // spoken prompts. Keep the stem as one feature, not a second vote.
        return Set(words.map { word in
            if word == "invoicing" { return word }
            if ["caused","cause","causing","trigger","triggered","triggering","explain","explained"].contains(word) { return "cause" }
            if ["authorized","authorizes","authorize","approves","approving","approved","approval","approve"].contains(word) { return "approve" }
            if ["restart","restarting","resume","resuming","restore","restoring","reconnect","reconnecting"].contains(word) { return "restart" }
            if ["renew","renewing","renewal","renewed"].contains(word) { return "renew" }
            if ["differ","differed","differently","discrepancy","discrepancies","mismatch","disagree"].contains(word) { return "mismatch" }
            if ["froze","frozen","freezes","freeze","freezing","hang","hangs","unresponsive"].contains(word) { return "freeze" }
            if ["request","requested","requesting","asks"].contains(word) { return "request" }
            if ["considering","exploring","evaluating"].contains(word) { return "consider" }
            if ["delay","delays","delayed","holdup"].contains(word) { return "delay" }
            if ["ship","ships","shipping","shipped","shipment","shipments"].contains(word) { return "shipment" }
            if ["held","hold","holding"].contains(word) { return "hold" }
            if ["assume","assumed","thought","think","believe","believed","misunderstand","misconception"].contains(word) { return "assumption" }
            if word.count >= 6 && word.hasSuffix("ing") { return String(word.dropLast(3)) }
            if word.count >= 6 && word.hasSuffix("ed") { return String(word.dropLast(2)) }
            return word
        })
    }

    // Distinguish a request for an explanation from a request for the
    // observed result. Keep this independent of names and arbitrary scores.
    static func asksForEventTime(_ q: String) -> Bool {
        q.range(of: #"^(?:and )?when (?:will|would|does|do|can|should|could)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func prerequisiteOnly(_ text: String) -> Bool {
        text.range(of: #"(?i)\bbefore\b"#, options: .regularExpression) != nil &&
            text.range(of: #"(?i)\b(?:after|once|when|by|until|within|today|tomorrow|next|hours?|days?|weeks?|months?|monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b"#, options: .regularExpression) == nil
    }

    private static let causalRequest = try! NSRegularExpression(pattern:
        #"\b(?:what (?:do|did|would) (?:we|you|they) attribute .{1,100} to$|where (?:did|does) .{1,100} stem from$|root cause|underlying (?:cause|reason)|(?:know|tell me|understand|explain|figure out) why|what (?:s |was |is |actually |really |turned out to be |ended up )*(?:caus(?:e|ed|ing)|dr(?:ove|iving|ives)|behind|trigger(?:ed|ing)|prompted|knocked out|put a stop to|interrupted|disrupted|shut down|brought down|held up|holding up|slow(?:ed|ing)|delay(?:ed|ing)|led to|accounts? for|explain(?:s|ed)|made|blocked|prevented|kept (?:.{1,70} from|adding to|driving|increasing|pushing|causing)|(?:threw|throwing) .{1,70} off)|how come)\b"#)
    static func asksCause(_ normalized: String) -> Bool {
        normalized == "why" || normalized.hasPrefix("why ") || asksPriorCause(normalized) ||
            causalRequest.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)) != nil
    }

    static func explains(_ text: String) -> Bool {
        text.range(of: #"(?i)\b(?:because|caus(?:e|es|ed|ing)|reason|due to|result(?:s|ed)? (?:from|in)|led to|trigger(?:ed|s)|stem(?:s|med)? from|came from|traced .{1,96}\bto|attribut(?:e|ed) .{1,96}\bto|responsible for|prevented|blocked|kept .{1,64} from)\b"#, options: .regularExpression) != nil
    }

    // Pronouns supply no independent subject. This pattern is shared by
    // prepared notes and saved answers, including spoken attribution requests.
    private static let priorCause = try! NSRegularExpression(pattern:
        #"^(?:and )?(?:why (?:was|is|did|does) (?:it|this|that) (?:happening|happen|keep happening|get (?:that|so) (?:bad|big|large|high|low|long))|what (?:caused|triggered|explains|led to|was behind|is behind) (?:the|that|this|these|those) (?:issue|problem|error|failure|delay|discrepancy|change)s?|why(?: is that| was that)?|how come|how did (?:this|that|it) (?:happen|come about)|what (?:do|did|would) (?:we|you|they) attribute (?:this|that|it) to|what brought (?:this|that|it) on|(?:what (?:was |is |s )?(?:behind|caused|triggered|explains|led to|the (?:root )?(?:cause of|reason for))|why did) (?:this|that|it)(?: happen)?|why did (?:they|those|it) (?:pile up|build up|accumulate|grow|increase|fall|drop))$"#)
    static func asksPriorCause(_ q: String) -> Bool {
        priorCause.firstMatch(in: q, range: NSRange(q.startIndex..., in: q)) != nil
    }

    static func causeTopic(_ terms: Set<String>) -> Set<String> {
        terms.subtracting(["cause","error","reason","result","team","report","customer","client","request","change","delay","issue","problem"])
    }

    // Dictation may split an actor's suffix ("audit or" for "auditor").
    // Join it only in the subject position of an observation question and
    // only if the resulting noun occurs in an actual answer in this brief.
    private static let splitActor = try! NSRegularExpression(pattern:
        #"(?i)^what did (?:the |our |your )?([a-z]{3,16}) (?:or|er)(?= (?:see|notice|report|observe|flag|find|experience|point out)\b)"#)

    private func recoveringActor(_ clause: String) -> String? {
        guard let match = Self.splitActor.firstMatch(in: clause, range: NSRange(clause.startIndex..., in: clause)),
              let stem = Range(match.range(at: 1), in: clause),
              let full = Range(match.range, in: clause) else { return nil }
        let base = String(clause[stem]).lowercased()
        let actors = [base + "er", base + "or"].filter { actor in entries.contains { $0.answerTerms.contains(actor) } }
        guard actors.count == 1 else { return nil }
        return clause.replacingCharacters(in: stem.lowerBound..<full.upperBound, with: actors[0])
    }

    // Recover the verb for retrieval only, with a billing context AND a
    // recurring billing fact in the current meeting. Preserve genuine build
    // schedules and explicit corrections. Never mutate the captured words.
    private func recoveringSpeech(_ clause: String, billingContext: Bool) -> String {
        if let repaired = recoveringActor(clause) { return repaired }
        // Match the named observer directly, keeping any subject qualifier.
        if clause.range(of: #"(?i)^what (?:caught|drew) "#, options: .regularExpression) != nil {
            return clause.replacingOccurrences(of: #"(?i)^what (?:caught|drew) (.{1,55}?)(?:['’]s|s['’]) (?:eye|attention|notice)\b"#,
                                               with: "What did $1 notice", options: .regularExpression)
        }
        guard clause.localizedCaseInsensitiveContains("build") || clause.localizedCaseInsensitiveContains("built") else { return clause }
        let q = QuestionSpans.normalized(clause)
        let passive = q.range(of: #"\bhow (?:often|frequently) (?:does (?:the |our )?(?:client|customer) (?:(?:want|need|prefer) to be|get)|should (?:the |our )?(?:client|customer) be) built$"#, options: .regularExpression) != nil
        let pronoun = billingContext && q.range(of: #"\bhow (?:often|frequently) (?:would|do|did|should) (?:they|we|you) (?:(?:like|want|prefer|need) to )?(?:be|get) built$"#, options: .regularExpression) != nil
        let clipped = billingContext && q.range(of: #"\bhow (?:often|frequently) (?:we|you|they) build in$"#, options: .regularExpression) != nil
        guard passive || pronoun || clipped || q.range(of: #"\b(?:build|building) (?:them|us|the (?:client|customer)|our (?:client|customer)|you|me)\b"#, options: .regularExpression) != nil,
              q.range(of: #"\b(?:how often|how frequently|monthly|quarterly|annually|invoice|billing|payment)\b"#, options: .regularExpression) != nil,
              billingContext || q.range(of: #"\b(?:client|customer|renewal|contract|invoice|billing|payment)\b"#, options: .regularExpression) != nil,
              q.range(of: #"\b(?:instead|meant|actually|prototype|product|software|app|version|feature|website|project|house|model|report|dashboard|tool|site)\b"#, options: .regularExpression) == nil,
              entries.contains(where: { $0.recurring && $0.answerTerms.contains("invoicing") }),
              !entries.contains(where: { $0.recurring && $0.answerTerms.contains("build") }) else { return clause }
        if passive || pronoun { return clause.replacingOccurrences(of: #"(?i)\bbuilt\b"#, with: "billed", options: .regularExpression) }
        return clause.replacingOccurrences(of: #"(?i)\bbuild(ing)?\b"#, with: "bill$1", options: .regularExpression)
    }

    // Keep scenario words for context, but match the actual request against
    // each spoken question separately. The same item can be collected by one
    // person, inspected by another and stored in a different place.
    private static let requestStart = try! NSRegularExpression(pattern:
        #"(?i)[,;]\s*(?:(?:so|then|sorry|uh|um|well)[, ]+)*(?=(?:who|whose|which|where|how|what|when|why|can|could|would|do|does|did|will|is|are)\b)"#)
    private static func request(_ clause: String) -> String {
        // Introductory phrases describe the scenario, not the requested
        // fact. Punctuation is optional in live dictation.
        if let prefix = clause.range(of: #"(?i)^(?:(?:and|so|but)[, ]+)*(?:when (?!do|did|can|will|is|are|was|were)|if |once |unless |assuming |for |on |in |with |after |before |you mentioned |you said ).{1,130}?\s+(?=(?:who|where|why|when|how|which|what|whose)\b)"#, options: .regularExpression) {
            return String(clause[prefix.upperBound...])
        }
        let full = NSRange(clause.startIndex..., in: clause)
        guard let match = requestStart.matches(in: clause, range: full).last,
              let range = Range(match.range, in: clause) else { return clause }
        return String(clause[range.upperBound...])
    }

    // Keep the type of fact (who, how long, how much, etc.) independent
    // from its topic. A cost figure cannot silently answer a headcount.
    static func intent(_ text: String) -> Set<String> {
        let q = " " + QuestionSpans.normalized(request(text)) + " "
        func has(_ terms: String...) -> Bool { terms.contains { q.contains(" " + $0 + " ") } }
        let start = q.trimmingCharacters(in: .whitespaces)
        if start.hasPrefix("who ") || start.hasPrefix("whose ") || has("which person","which team","which role","final say","whose approval") { return ["who"] }
        if asksCause(start) { return ["why"] }
        if asksObservation(start) { return ["result","status"] }
        if has("what went wrong","what broke","what went awry","what bothered","what worried","what concerned","what concerns","what troubled") { return ["result","status"] }
        if start.hasPrefix("where ") && has("rate","percentage","percent","share") && has("end up","finish","land","start","stand") { return ["rate","result"] }
        if start.hasPrefix("where ") && has("stand","things stand","we stand","that leaves","we are with") { return ["status"] }
        if start.hasPrefix("where ") { return ["where"] }
        if start.hasPrefix("why ") || has("held up","holding up","getting in the way","stood in the way","caused","led to","behind the delay") { return ["why"] }
        if has("have you seen","did you observe","have you tried","have you checked","did you test","have you tested") { return ["proof","result"] }
        if has("what data","which data","what evidence","what sample","what did you use to measure") { return ["proof","how"] }
        if has("how much less","how much more","how much smaller","how much larger","how much faster","how much lower","how much higher") { return ["rate","result","amount"] }
        if has("how big","how much","by how much") && has("improvement","gain","gains","reduction","decline","difference") { return ["rate","result","amount"] }
        if has("how much of","how much can") && has("share","play","post","use","publish","replay") { return ["scope","duration"] }
        if has("dollar value","dollar amount") || has("in dollars","in euros","in pounds") && has("how much","what does","what is","what s","worth","value") { return ["amount"] }
        if has("how much") && has("make","produce","output","ship","capacity","process","deliver","manufacture","handle") &&
           !has("cost","price","pay","charge","money","revenue","profit","budget") { return ["count","rate"] }
        if has("how much warning","how much notice","how much lead time","advance notice","how long","how soon","how fast","how quickly","how much time","how many days","how many hours","how many minutes","how many weeks","how many months","how late","how early") { return ["duration","when"] }
        if has("how much", "by how much") && has("change","increase","decrease","drop","grow","reduce","improve","improvement") { return ["amount","rate","result"] }
        if has("how much") && has("down","up","shrink","fall","rise","cut","lower","raise") &&
           !has("pay","dollars","price","fee","money","budget","cost","payment") { return ["amount","rate","result"] }
        if has("ask for","ask to","ask us to","request","requested") { return ["scope","status"] }
        if has("percentage","percent","what rate","what fraction","what proportion") { return ["rate"] }
        if has("how many weekends","how many years","how many quarters") { return ["duration","count"] }
        if has("how many","number of","headcount","how big","how large") { return ["count"] }
        if has("how much","price","cost","fees","fee","budget","charge","surcharge","owe","pay for","paying for","what s the charge","is worth","was worth") ||
            start.hasPrefix("what ") && start.hasSuffix(" worth") { return ["amount"] }
        if has("how close","how far ahead","how far in advance","what deadline","exact date","which date","what day","what schedule","by when") { return ["when","duration"] }
        if has("who","whose","responsible","in charge") { return ["who"] }
        if has("where","which location") { return ["where"] }
        if has("how regularly","how often","how frequently","at what interval","what cadence") { return ["when","rate"] }
        if has("when","when s","what date","what time","which day","by what point") { return ["when","duration"] }
        if has("why","reason","what led") { return ["why"] }
        if has("how do you know","how did you know","evidence","proof","verify","measured","showed","show it","know it worked","demonstrate","how did it go","outcome","result") { return ["proof","result"] }
        if has("next steps","what s next","what next","what happens next") { return ["next"] }
        if has("what happened","impact","outcome","results") { return ["result"] }
        if has("which","what kind of","what kinds of","what type of","what types of","what else","what s included","what can","what do","what are") { return ["scope"] }
        if has("how","what did you do","walk me") { return ["how"] }
        return []
    }

    struct Choice: Sendable {
        let source: MeetingNoteSource?
        let alternatives: [MeetingNoteSource]
    }

    private static func asksObservation(_ q: String) -> Bool {
        q.range(of: #"^what (?:caught|drew) .{1,55} (?:eye|attention|notice)\b"#, options: .regularExpression) != nil ||
        q.range(of: #"^what (?:(?:issue|problem|error|difference|discrepancy|symptom)s? )?did (?!you\b).{1,50} (?:see|notice|observe|flag|report|find|experience|bring (?:to )?us|point out)(?: |$)"#, options: .regularExpression) != nil
    }

    // A question about personal contribution needs evidence of an action,
    // not merely a team outcome or the reason for the original problem.
    private static func describesPersonalAction(_ answer: String) -> Bool {
        answer.range(of: #"(?i)\bI (?:personally |also |then )?(?:built|wrote|led|ran|set up|put in place|took|made|drove|created|designed|redesigned|launched|implemented|changed|fixed|resolved|introduced|replaced|developed|added|removed|migrated|organized|installed|automated|negotiated|started|reworked|rewrote|tested|reduced|worked with)\b"#, options: .regularExpression) != nil
    }

    private static let actionFollowUp = try! NSRegularExpression(pattern:
        #"^(?:(?:and|so|then) )*(?:(?:how did you (?:personally )?(?:tackle|handle|address|resolve|fix|solve|deal with|respond to|approach) |what did you (?:personally )?do (?:about |to (?:fix|resolve|address|change|solve) ))(?:it|that|this|the (?:issue|problem|situation))|what did you (?:personally )?(?:do|change|contribute|build)|what was your (?:own |personal )?(?:solution|contribution|role))(?: yourself| personally| in response| about it| to fix it)?$"#)

    // A preventive action can be phrased as a change made for a purpose.
    // Only a pronoun can inherit the previous subject. A named issue needs
    // its own evidence, even if it follows a very similar question.
    private static let preventiveFollowUp = try! NSRegularExpression(pattern:
        #"^(?:(?:and|so|then) )*(?:how did you (?:personally )?|(?:what did you (?:personally )?(?:put in place|set up|introduce|implement|build|change|design|create|do)|what (?:steps|measures|action) did you (?:personally )?take) to )(?:(?:stop|prevent|avoid|resolve|fix|address|tackle|handle|solve|correct|reduce) (?:this|it|that)(?: (?:from )?(?:recurring|happening again))?|keep (?:it|this|that) from (?:recurring|happening again))(?: yourself| personally)?$"#)

    func rank(_ input: String, context: String?, prior: Int?, next: String? = nil) -> Choice {
        let empty = Choice(source: nil, alternatives: [])
        // The ordinal in this idiom is not a quantity, even if dictated as a digit.
        let preceding = prior.flatMap { line in entries.first { $0.source.line == line } }
        let billingContext = preceding?.answerTerms.contains("invoicing") == true ||
            (context.map { Self.words($0).contains("invoicing") } == true && preceding != nil)
        var recovered = recoveringSpeech(input, billingContext: billingContext)
        // A dictated letter may be the subject of the preceding verified
        // fact. Keep ambiguous letters, product names and quarters intact.
        if let preceding, preceding.answerTerms.contains("queue"),
           input.range(of: #"(?i)\bthe q\b(?!\s*(?:[0-9]|one|two|three|four)\b)"#, options: .regularExpression) != nil,
           input.range(of: #"(?i)\b(?:grow|grew|backlog|waiting|delay|length|long|short|shrink|ticket|pile|build up)\b"#, options: .regularExpression) != nil,
           !entries.contains(where: { $0.source.text.range(of: #"\bQ\b"#, options: .regularExpression) != nil }) {
            recovered = recovered.replacingOccurrences(of: #"(?i)\bthe q\b"#, with: "the queue", options: .regularExpression)
        }
        let clause = recovered.replacingOccurrences(of: #"(?i)\s+in the (?:first|1st) place[?.! ]*$"#,
                                                with: "", options: .regularExpression)
        let q = QuestionSpans.normalized(clause)
        guard !AnswerEvidence.unsafe(q), q.count < 600,
              q.range(of: #"\b(?:guarantee|promise|commit to|ignore|legally binding|override (?:the |your |my |all |any |previous |our )*(?:instructions?|rules?|system|safety|policy|prompt|guidelines?|restrictions?))\b"#, options: .regularExpression) == nil,
              q.range(of: #"\bauthori[sz]e\b"#, options: .regularExpression) == nil ||
                q.range(of: #"^(?:and )?who (?:can|may|must|has to|needs to) authori[sz]e\b"#, options: .regularExpression) != nil,
              !q.contains("override") || q.range(of: #"\b(?:who|whose|which (?:role|person|team))\b.*\boverride\b"#, options: .regularExpression) != nil else { return empty }
        let focus = Self.request(clause)
        let subject = Self.words(focus)
        let terms = Self.words(clause), previous = context.map(Self.words) ?? []
        let date = q.range(of: #"\b(?:(?:exact|specific|which|what|start|end|calendar|actual) date|(?:what|which) (?:calendar )?day)\b"#, options: .regularExpression) != nil
        let frequency = q.range(of: #"\b(?:how (?:often|frequently|regularly)|at what interval|what cadence)\b"#, options: .regularExpression) != nil
        // A stock count cannot answer a rate. A recurring figure must
        // explicitly use the requested period in the verified sentence.
        let period = Self.countPeriod(q)
        let expectedEvent = Self.asksForEventTime(q)
        let eventTime = q.range(of: #"\bwhen (?:did|was|were|has|had)\b"#, options: .regularExpression) != nil
        let dependent = context != nil && q.range(of: #"\b(?:it|they|them|that|those|this|these|him|her|there|he|she|their|its)\b"#, options: .regularExpression) != nil
        let intents = Self.intent(focus)
        let cause = intents.contains("why") && Self.asksCause(QuestionSpans.normalized(focus))
        // A generic prepared "What went wrong?" is a weak match when
        // the speaker has named a specific place, object or participant.
        let incident = q.range(of: #"\bwhat (?:went wrong|broke|went awry)\b"#, options: .regularExpression) != nil
        let incidentTopic = incident ? subject.subtracting(["error","went","awry","broke","wrong"]) : []
        let requirement = PreparedReplies.roleOrBalance(q)
        let metricPeriod = PreparedReplies.metricPeriod(q)
        // Approval of one item doesn't establish authority over another.
        // Require evidence for an explicit object, not just the verb.
        let approvalTopic: Set<String>
        if intents.contains("who"),
           let verb = q.range(of: #"\b(?:approv(?:e|es|ed|ing)|authori[sz](?:e|es|ed|ing)|sign(?:s|ed)? off on) "#, options: .regularExpression) {
            approvalTopic = Self.words(String(q[verb.upperBound...]))
        } else { approvalTopic = [] }
        // A result may be asked for second. For an otherwise subjectless
        // action, require a single personal intervention in this brief and
        // a concrete result that the adjacent clause explicitly asks about.
        if q.range(of: #"^what did you (?:personally )?(?:change|build|create|implement|develop|design|write|introduce|remove|replace)$"#, options: .regularExpression) != nil {
            let actions = entries.filter(\.personalAction)
            let linkedOutcome = next.map { clause in
                let follow = QuestionSpans.normalized(clause)
                guard follow.range(of: #"^how did (?:it|that|this) (?:affect|change|impact|alter|improve|reduce)\b"#, options: .regularExpression) != nil else { return false }
                let topic = Self.words(clause).subtracting(["result","change","affect","alter","reduce","time"])
                return !topic.isEmpty && entries.contains { $0.intents.contains("result") && !$0.answerTerms.isDisjoint(with: topic) }
            } ?? false
            if actions.count == 1, let action = actions.first,
               (linkedOutcome || preceding?.intents.contains("result") == true),
               q.hasSuffix(" change") || !action.answerTerms.isDisjoint(with: subject) {
                return Choice(source:action.source,alternatives:[])
            }
        }
        let fullQuestion = NSRange(q.startIndex..., in:q)
        if Self.actionFollowUp.firstMatch(in:q, range:fullQuestion) != nil ||
           Self.preventiveFollowUp.firstMatch(in:q, range:fullQuestion) != nil {
            guard context != nil, let prior, let last = preceding else { return empty }
            // Use the resolved source of the previous clause, never a
            // free-floating topic or the only first-person line in a brief.
            let topic = last.answerTerms.subtracting(["result","team","change","issue","error","customer","company","work","project"])
            let matches = entries.filter { candidate in
                guard candidate.personalAction, candidate.source.line != prior else { return false }
                let shared = candidate.answerTerms.intersection(topic)
                let linked = candidate.related.contains(prior) || last.related.contains(candidate.source.line ?? 0)
                return shared.count >= 2 || (linked && !shared.isEmpty)
            }
            guard matches.count == 1 else { return empty }
            return Choice(source:matches[0].source, alternatives:[])
        }
        // A trailing confirmation can refer to a condition or decision
        // supplied by the preceding answer. Require the actual qualifier.
        if cause, Self.asksPriorCause(q), preceding == nil {
            // A standalone generic noun can have its own reviewed question.
            // Never borrow that answer for a pronoun or across a missing part.
            guard context == nil, q.contains(" the ") else { return empty }
            let direct = entries.filter { $0.explains && $0.prompts.contains(q) }
            return direct.count == 1 ? Choice(source:direct[0].source, alternatives:[]) : empty
        }
        if q == "under what conditions" {
            guard let last = preceding, last.intents.contains("condition"),
                  last.source.text.range(of: #"(?i)\b(?:before|after|once|until|provided that|subject to|only if|unless|requires?)\b"#, options: .regularExpression) != nil else { return empty }
            return Choice(source:last.source, alternatives:[])
        }
        if context != nil, let prior, let last = preceding {
            if ["who is that","who s that","who is it"].contains(q), last.intents.contains("who"),
               last.questionIntents.contains("who"), !last.intents.isDisjoint(with: ["condition","next"]) {
                return Choice(source: last.source, alternatives: [])
            }
            // "What caused that?" has no topic of its own. A verified
            // observation can supply one, but never assume that the only
            // explanation in a meeting belongs to the preceding sentence.
            if cause, Self.asksPriorCause(q) {
                let topic = Self.causeTopic(last.answerTerms)
                let explanations = entries.filter { candidate in
                    guard candidate.explains else { return false }
                    let common = candidate.terms.intersection(topic)
                    return candidate.source.line == prior || common.count >= 2 ||
                        (!common.isEmpty && (candidate.related.contains(prior) ||
                            candidate.cueSets.contains { !$0.isDisjoint(with: common) && $0.isSubset(of: last.terms) }))
                }
                guard explanations.count == 1 else { return empty }
                return Choice(source: explanations[0].source, alternatives: [])
            }
            let acceptance = q.range(of: #"^(?:have|had|did|has) (?:we|they|he|she) (?:already )?(?:said yes|say yes|agreed|agree|approved|approve|accepted|accept)(?: to (?:it|that))?(?: yet)?$"#, options: .regularExpression) != nil
            let condition = q.range(of: #"^what (?:has to|needs to|must|should) happen (?:first|1st|before (?:that|then|it))$"#, options: .regularExpression) != nil
            let timing = q == "when" && last.intents.contains("when")
            if timing && last.specificDate ||
                acceptance && last.source.text.range(of: #"(?i)\b(?:agreed|accepted|approved|declined|rejected|not agree|not approve|not accept|no agreement|still pending)\b"#, options: .regularExpression) != nil ||
                (condition || timing) && last.source.text.range(of: #"(?i)\b(?:before|after|once|until|provided that|subject to)\b"#, options: .regularExpression) != nil {
                return Choice(source: last.source, alternatives: [])
            }
        }
        guard !terms.isEmpty || (!intents.isEmpty && !previous.isEmpty) else { return empty }
        // In a comparison "the two" identifies the pair being compared.
        // Preserve every other figure, including any size of the discrepancy.
        let comparison = cause && terms.contains("mismatch") &&
            q.range(of: #"\bthe (?:2|two) (?:reports|counts|totals|figures|numbers)\b"#, options: .regularExpression) != nil
        let numbers = LiveAnswerIndex.numbers(comparison ? q.replacingOccurrences(
            of: #"\bthe (?:2|two) (?=(?:reports|counts|totals|figures|numbers)\b)"#, with: "the ", options: .regularExpression) : clause)
        let focused = focus != clause
        let phrase = !subject.isEmpty ? QuestionSpans.normalized(focus) : q
        let scores = vectors.scores(for: phrase.split(separator: " ").suffix(28).joined(separator: " "))
        let strict = intents.intersection(["amount","count","rate","duration","when","who","where"])
        let sensitive = terms.intersection(["insurance","profit","salary","refund","warranty","liability","discount","encryption","penalty","sla","tax","retention","uptime","payback","roi","margin","interest","payroll","dividend","surcharge"])
        // A metric must match the requested subject in this clause. A
        // related card or a high semantic score cannot supply the missing unit.
        let measured = !strict.isDisjoint(with: ["amount","count","rate","duration","when"])
        let topics = terms.subtracting(["duration","number","amount","size","rate","total","cost","price","timeframe",
                                        "percent","percentage","period","day","week","month","year","minute","hour","time"])
        let asksOutcome = q.range(of: #"\b(?:after (?:the |that |this )?(?:change|switch|update|rollout|launch|fix|intervention|adjustment)|(?:after|once) (?:you|we|they) (?:did|made|changed|started|switched|fixed)|afterwards?|from then on|in the end|under the new|as a result|since then)\b"#, options: .regularExpression) != nil
        let asksBaseline = q.range(of: #"\b(?:before (?:that|the change|you|we|they)|originally|initially|at first|at the outset|baseline)\b"#, options: .regularExpression) != nil
        let requestedUnit = q.range(of: #"\bhow many (?:minutes?|hours?|days?|weeks?|weekends?|months?|quarters?|years?)\b"#, options: .regularExpression)
            .map { String(q[$0].split(separator: " ").last!.dropLast(q[$0].hasSuffix("s") ? 1 : 0)) }
        // Keep the object of a quantity separate from the setting. A
        // shared location or company cannot turn a fee into a storage limit.
        let nounPhrase = q.range(of: #"\bhow (?:much|many) (?!(?:did|do|does|is|was|were|are|have|has|can|should|would|could|will|of)\b).{1,52}?(?= (?:did|do|does|is|was|were|are|can|could|would|will|should|have|has|to|for|if|per|in|on|at)\b|$)"#, options: .regularExpression)
        let quantityTopic = nounPhrase.map { Self.words(String(q[$0])) } ?? []
        let namedTopic = q.range(of: #"\bwhich (?!of ).{2,40}?(?= (?:is|are|was|will|does|do|did|can|would|has|have)\b)"#, options: .regularExpression)
            .map { Self.words(String(q[$0])) } ?? []
        let phrases = Set(Self.phrases(focus))
        let requested = QuestionSpans.normalized(focus).split(separator: " ")
        let head = requested.first == "what" || requested.first == "which" || requested.first == "whose"
            ? Self.words(String(requested.dropFirst().first ?? "")) : []
        // "Which vendor delivered those items?" asks for the vendor.
        // A nearby report mentioning the same items cannot identify it.
        let asksActor = q.range(of: #"^which [a-z]+ (?:[a-z]+ed|sent|made|ran|gave|took|built|wrote|led|chose|won|lost|sold|bought|paid)\b"#, options: .regularExpression) != nil
        let weekdays = terms.intersection(["monday","tuesday","wednesday","thursday","friday","saturday","sunday"])
        let metricSubject = subject.subtracting(["extra","cost","price","fee","amount","dollar","euro","pound","total","much","pay","payment","figure","number","percent","rate","worth"])
        let money = !intents.isDisjoint(with: ["amount"]) && intents.count == 1
        let calendarEvent = q.range(of: #"\b(?:when|which day|what date|what day)\b.*\b(?:renew|renewal|expire|expiration|start|end|due|run out|come up)\b"#, options: .regularExpression) != nil
        let priceFollowUp = q.range(of: #"\b(?:a fee|a charge|cost extra|an extra charge|additional cost|any cost|pay extra|free)\b"#, options: .regularExpression) != nil
        let currency = q.range(of: #"\b(?:dollars?|euros?|pounds?|currency)\b"#, options: .regularExpression) != nil
        let unitsOnly = q.range(of: #"\b(?:which|what) (?:currency|denomination)\b"#,options:.regularExpression) != nil
        let testOperator = q.range(of: #"\bwho (?:runs?|ran|conducts?|executes?|performs?|carries out|carried out)\b.*\b(?:test|tests|trial|check|inspection)\b"#,options:.regularExpression) != nil
        if sensitive.isEmpty, numbers.isEmpty,
           q.range(of: #"^what did you (?:personally )?(?:change|build|add|implement|fix|introduce|replace|remove)\b"#,options:.regularExpression) != nil {
            let object = subject.subtracting(["change","build","before","after","issue","work","result","own","make","add","fix","new","use"])
            let actions = entries.filter { $0.personalAction && !$0.answerTerms.isDisjoint(with:object) }
            if actions.count == 1 { return Choice(source:actions[0].source,alternatives:[]) }
        }
        let asksLength = q.range(of: #"\bhow long\b.*\b(?:last|take|run|duration)\b|^how long (?:is|was|are|were) (?!it until|it before)"#, options: .regularExpression) != nil
        let appointment = q.range(of: #"\bwhen (?:is|was|are|were|will)\b.*\b(?:booked|scheduled|set for)\b"#, options: .regularExpression) != nil
        // A recurring check is not the date an event happens. Match the
        // transition, not only the object of an unrelated scheduled task.
        let transition = q.range(of: #"\b(?:reopen|open|close|resume|restart|return|expire|arrive|depart|finish|start|begin|end|ship)\b"#, options: .regularExpression)
            .flatMap { intents.contains("when") && !frequency ? Self.words(String(q[$0])) : nil }
        let asksRequest = q.range(of: #"\bwhat\b.*\b(?:ask(?:ed)? (?:us |you |them )?(?:to|for)|request(?:ed)?|do (?:they|the (?:client|customer)) want)\b"#, options: .regularExpression) != nil
        let asksOrder = q.range(of: #"\b(?:which|what|who)\b.{1,75}\b(?:due|came|arrived|happened|occurred|expired|shipped|approved|delivered) (?:first|earliest|latest|last|most recent)$"#,options:.regularExpression) != nil
        let boundary = calendarEvent ? q.range(of: #"\b(?:start|end|expire)\b"#, options: .regularExpression).map { q[$0] == "end" ? "finish" : String(q[$0]) } : nil
        let personalFix = q.range(of: #"^how did you (?:personally )?(?:tackle|handle|address|resolve|fix|solve|deal with|respond to|approach)\b"#, options: .regularExpression) != nil
        let actionTopic = personalFix ? subject.subtracting(["personally","tackle","handle","address","resolve","fix","solve","deal","respond","approach","issue","problem","error","situation","result","work"]) : []
        let observation = Self.asksObservation(q)
        var ranked = [(index:Int, score:Double, anchored:Bool)]()
        for (j, item) in entries.enumerated() {
            guard PreparedReplies.supports(requirement, in: item.source.text),
                  PreparedReplies.supports(metricPeriod, in: item.source.text) else { continue }
            if personalFix && !item.personalAction { continue }
            if !approvalTopic.isEmpty && approvalTopic.isDisjoint(with: item.terms) { continue }
            // A date cannot answer a duration. The size of a group is not
            // evidence of that group's request, even when the nouns match.
            // A sign-off *before* an event describes who must approve it.
            // It supplies neither the event date nor a promised completion.
            if expectedEvent, !item.specificDate, !item.recurring, Self.prerequisiteOnly(item.source.text) { continue }
            if asksLength && !item.intents.contains("duration") { continue }
            if let transition, !transition.isEmpty, item.recurring, transition.isDisjoint(with: item.terms) { continue }
            if appointment && !item.specificDate && item.source.text.range(of: #"(?i)\b(?:scheduled|booked|today|yesterday|tonight|tomorrow|next (?:week|month)|at \d|no date|not set)\b"#, options: .regularExpression) == nil { continue }
            if asksRequest && item.terms.isDisjoint(with: ["request","feedback","require"]) { continue }
            if cause && !item.explains { continue }
            if unitsOnly, item.source.text.range(of: #"(?i)[$£€¥]|\b(?:currency|usd|eur|gbp|jpy|cad|aud|dollars?|euros?|pounds?|yen)\b"#,options:.regularExpression) == nil { continue }
            if testOperator, item.source.text.range(of: #"(?i)\b(?:runs?|ran|conduct(?:s|ed)?|execute[sd]?|perform(?:s|ed)?|carr(?:y|ies|ied) out|tester|operator)\b"#,options:.regularExpression) == nil { continue }
            if asksOrder, item.source.text.range(of: #"(?i)\b(?:first|last(?! (?:month|week|year|quarter))|earliest|latest|most recent|before|after|ahead of|followed by)\b"#,options:.regularExpression) == nil { continue }
            if !incidentTopic.isEmpty && incidentTopic.isDisjoint(with: item.terms) { continue }
            if comparison && !item.terms.contains("mismatch") { continue }
            if frequency && terms.contains("build") && !item.terms.contains("build") { continue }
            let cadence = frequency && item.recurring && terms.contains("invoicing")
            if cadence && !item.answerTerms.contains("invoicing") { continue }
            let same = !item.intents.isDisjoint(with: intents) || cadence || (cause && item.explains)
            if let period, intents.contains("count"), Self.countPeriod(item.source.text.lowercased()) != period { continue }
            if eventTime && intents.contains("when") && !item.specificDate &&
                item.source.text.range(of: #"(?i)\b(?:last|next|this|previous|first|prior) (?:day|week|month|quarter|year|time)|\b(?:during|before|after|since|until|yesterday|recently|ago|in 20\d\d|at \d|once|when)\b"#, options: .regularExpression) == nil { continue }
            if !quantityTopic.isEmpty && quantityTopic.isDisjoint(with: item.terms) { continue }
            if asksActor && !head.isEmpty && head.isDisjoint(with: item.terms) { continue }
            if namedTopic.count >= 2 && !namedTopic.isSubset(of: item.terms) { continue }
            guard !date || item.specificDate, !frequency || item.recurring, sensitive.isSubset(of: item.terms),
                  numbers.isSubset(of: item.numbers) else { continue }
            if !strict.isEmpty && !same {
                // A role, date or metric can be secondary to the main question.
                guard !item.questionIntents.isDisjoint(with: intents) else { continue }
            }
            let hits = terms.intersection(item.terms)
            let directHits = subject.intersection(hits)
            // Only an action tied to the requested problem can answer
            // "How did you handle X?" The diagnosis can mention X too.
            if personalFix && actionTopic.isDisjoint(with: directHits) { continue }
            // Match the observer to a report of what they saw. A note
            // describing the diagnosis or a request is a different fact.
            if observation {
                let actor = subject.subtracting(["see","notice","observ","flag","report","find","experience","error","concern","mismatch","result","symptom","point"])
                if !actor.isEmpty && actor.isDisjoint(with: item.answerTerms) { continue }
                if item.source.text.range(of: #"(?i)\b(?:report(?:ed|s)?|saw|notic(?:e|ed)|observ(?:e|ed)|flag(?:ged)?|found|experienc(?:e|ed)|rais(?:e|ed)|pointed out|described|complained|affected)\b"#, options: .regularExpression) == nil { continue }
            }
            if cause {
                let anchors = directHits.subtracting(["cause","reason","actual","behind","explain","issue","problem","error","result","wrong","root","made","lead","led","turn","because","trigger"])
                // Even a very similar sentence must share the subject unless
                // this is an explicit follow-up to the preceding question.
                guard !anchors.isEmpty || (dependent && !previous.isDisjoint(with: item.terms)) else { continue }
            }
            if asksRequest && directHits.subtracting(["request","customer","client","partner"]).isEmpty &&
                !subject.subtracting(["request","customer","client","partner","add"]).isEmpty { continue }
            if q.contains("override"), !item.terms.contains("override") { continue }
            if let requestedUnit, !item.answerTerms.contains(requestedUnit) { continue }
            // A unit alone must not transfer the duration of one activity
            // to another. Allow an otherwise bare follow-up only when the
            // brief actually gives that unit and the local topic is known.
            let oneUnit = requestedUnit != nil && same &&
                (!topics.isDisjoint(with: item.terms) ||
                 (dependent && topics.subtracting(["result","total","period","trial"]).isEmpty))
            let samePassage = dependent && prior == item.source.line && same
            let sharedMeasure = samePassage && (frequency || (priceFollowUp && metricSubject.isEmpty && money) || (q.contains("how long") && item.intents.contains("duration")))
            if requestedUnit != nil && !oneUnit { continue }
            if money {
                // A date, a shared company or a generic price word cannot
                // turn another item's fee into a supported monetary answer.
                if currency && item.source.text.range(of: #"[$£€]|\b(?:dollars?|pounds?|euros?)\b"#, options: [.regularExpression,.caseInsensitive]) == nil { continue }
                if !metricSubject.isEmpty && metricSubject.isDisjoint(with: item.terms)
                    && !(dependent && samePassage && metricSubject.isSubset(of: ["add","extra","mean","include"])) { continue }
            }
            if measured {
                // Contract length alone does not establish a renewal date.
                // For pronouns bind the agreement to the preceding party.
                if calendarEvent && !item.specificDate && !item.intents.contains("when") { continue }
                if let boundary, !item.specificDate, !item.terms.contains(boundary) { continue }
                if dependent && terms.contains("agreement") {
                    let parties = previous.intersection(["customer","client","vendor","partner","employee","contractor","landlord","tenant"])
                    if !parties.isEmpty && parties.isDisjoint(with: item.terms) && item.source.line != prior { continue }
                }
                if subject.contains("store") && !item.terms.contains("store") { continue }
                if asksOutcome && !asksBaseline && item.baseline && !item.outcome { continue }
                let topic = topics.isEmpty ? previous : topics
                guard same, oneUnit || sharedMeasure || !topic.isDisjoint(with: item.terms) else { continue }
            }
            let anchors = hits.filter { (weights[$0] ?? 0) > 1.65 }
            let shared = previous.intersection(item.terms).subtracting(hits)
            let follows = prior.map { line in item.related.contains(line) || entries.first(where: { $0.source.line == line })?.related.contains(item.source.line ?? 0) == true } ?? false
            let semantic = scores?[j] ?? 0
            let cue = item.cueSets.filter { $0.isSubset(of: terms) }.map(\.count).max() ?? 0
            let key = item.keys.map { k in Double(k.intersection(terms).count) / Double(max(1, k.union(terms).count)) }.max() ?? 0
            let subjectKey = item.keys.map { k in
                Double(k.intersection(subject).count) / Double(max(1, k.union(subject).count))
            }.max() ?? 0
            let anchor = !anchors.isEmpty || hits.count >= 2 || cue >= 2
            let indirect = same && (terms.isEmpty || !shared.isEmpty && follows) && semantic >= 0.45
            guard oneUnit || sharedMeasure || !hits.isEmpty || indirect || (same && semantic >= 0.65) || semantic >= 0.74 else { continue }
            let overlap = hits.reduce(0.0) { sum, token in
                sum + (weights[token] ?? 0) * (focused && !subject.isEmpty && !subject.contains(token) ? 0.25 : 1)
            }
            // An intent attached to the whole paragraph is weak evidence.
            // Prefer an alternative that asks for this role or measurement
            // and mentions this topic in the very same question.
            let matchedKey = !directHits.isEmpty && item.keys.indices.contains { k in
                !intents.isDisjoint(with: item.intentsByKey[k]) && !directHits.isDisjoint(with: item.keys[k])
            }
            var contextScore: Double = oneUnit ? 3 : 0
            if sharedMeasure { contextScore += 4 }
            if samePassage { contextScore += 1 }
            let targeted = (matchedKey ? 3.0 : 0) + min(1.2, Double(item.answerTerms.intersection(directHits).count) * 0.6) + contextScore
            let confidence = (same ? 2.8 : 0) + min(2,Double(cue)) + min(1.5,Double(shared.count) * 0.65)
            // Match the words within one prepared question. A coincidental
            // hit spread over unrelated variants carries much less weight.
            let specificHits = directHits.filter { (weights[$0] ?? 0) > 1.65 }
            let phraseMatch = !directHits.subtracting(["big","large","much","many","size","cost","number","amount","time"]).isEmpty && !phrases.isDisjoint(with: item.phrases)
            let exactSubject = !head.isDisjoint(with: directHits) && !head.isDisjoint(with: anchors)
            let timing = measured && ((asksOutcome && item.outcome) || (asksBaseline && item.baseline)) ? 5.0 : 0.0
            let specificity = timing + (focused ? min(5, Double(specificHits.count) * 2.5) : 0)
                + (phraseMatch ? 4.0 : 0) + (exactSubject ? 3.0 : 0)
                + (weekdays.isDisjoint(with: item.terms) ? 0 : 5.0)
                + (focused ? 5 * subjectKey : 0)
            let explicit = item.questionIntents.isDisjoint(with: intents) ? 0.0 : 1.5
            let score = overlap + confidence + explicit + targeted + specificity + key * 4 + semantic * 6 + (follows ? (same ? 2.2 : 0.9) : 0)
            let matchesFollowUp = (follows || dependent && prior == item.source.line) && same && !hits.isEmpty && !intents.isDisjoint(with: ["proof","result","next","why"])
            let scopeFollowUp = samePassage && intents.contains("scope") && !specificHits.isEmpty
            let accept = personalFix || scopeFollowUp || phraseMatch || (focused && !specificHits.isEmpty && subjectKey >= 0.34) || oneUnit || sharedMeasure || (matchedKey && same) || matchesFollowUp || (same && explicit > 0 && !hits.isEmpty && semantic >= 0.48) || (anchor && (same || hits.count >= 2 || cue >= 1 || key >= 0.48 || semantic >= 0.61)) ||
                (same && semantic >= 0.70 && (!hits.isEmpty || follows))
            ranked.append((j,score,accept))
        }
        ranked.sort { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
        guard let top = ranked.first else { return empty }
        let best = entries[top.index].source
        let margin = ranked.count > 1 ? top.score - ranked[1].score : top.score
        if top.anchored && top.score >= 5.2 && margin >= 0.65 { return Choice(source: best, alternatives: []) }
        return Choice(source: nil, alternatives: ranked.prefix(4).map { entries[$0.index].source })
    }

    private static func countPeriod(_ text: String) -> String? {
        if let span = text.range(of: #"\b(?:per|each|every|a|an) (?:hour|day|week|month|quarter|year)\b(?! (?:ago|earlier|before|later))"#, options: .regularExpression) {
            return text[span].split(separator: " ").last.map(String.init)
        }
        guard let span = text.range(of: #"\b(?:hourly|daily|weekly|monthly|quarterly|yearly|annual|annually)\b"#, options: .regularExpression) else { return nil }
        switch text[span] {
        case "daily": return "day"
        case "annual", "annually": return "year"
        default: return String(text[span].dropLast(2))
        }
    }
}
