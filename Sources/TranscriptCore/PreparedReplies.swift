import Foundation
import NaturalLanguage
import Accelerate

/// Index the questions AND their written answers. An answer to "when" often
/// starts with the date and never repeats the subject of the question.
struct PreparedReplies: Sendable {
    struct Card: Sendable {
        let source: MeetingNoteSource
        let prompts: [String]
        let current: Bool
    }

    private struct Entry: Sendable {
        let card: Card
        let keys: [Set<String>]
        let heading: String
        let body: String
        let facts: Set<String>
        let amounts: Set<String>
        let measured: Bool
    }

    private let entries: [Entry]
    private let frequency: [String: Int]
    private let semantic: ReplyVectors

    init(_ cards: [Card]) {
        var counts = [String: Int]()
        entries = cards.prefix(112).map { card in
            let keys = card.prompts.map(Self.words)
            let facts = Self.words(card.source.text)
            let all = keys.reduce(facts) { $0.union($1) }
            for term in all { counts[term, default: 0] += 1 }
            return Entry(card: card, keys: keys, heading: QuestionSpans.normalized(card.prompts.first ?? ""),
                         body: QuestionSpans.normalized(card.source.text), facts: facts,
                         amounts: LiveAnswerIndex.numbers(card.source.text),
                         measured: Self.hasMeasurement(card.source.text))
        }
        frequency = counts
        semantic = ReplyVectors(entries.map { [$0.card.prompts.first ?? "", $0.card.source.text] })
    }

    // Reduce speech fillers and inflections identically at preparation and lookup.
    // These terms are for ranking only. Never substitute them into a reply.
    private static let stop = Set("""
    the was were yes that those these you your our theirs such they their she team this are about has have does
    would did and ask could how can where what who does why will which when for than before after get needs need
    really also again first any take let another some then something one some kind tell talk give walk through
    ever them example explain from like into out with just now maybe sorry know still make well own actually
    might guys thing things happened happens say saying said going only let bit other there looking then look
    many much understand curious need want over under back would right way wanted doing little should trying yours describe
    think thinking thought both guess probably somehow really somebody anybody themselves him her huh
    don doesn didn isn aren wasn weren won haven hasn shouldn wouldn couldn
    """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let groups: [String: String] = {
        let families = [
            "approval approve approved approving approves signoff authorizes authorize authorization accepted accepts accept",
            "owner owners owned owns responsible responsibility responsibilities accountable decides decide",
            "notify notified alerts notification notifying inform informed",
            "timeframe timing timeline deadlines deadline due target date schedule scheduled planned launchdate",
            "duration long longer length lasts elapsed",
            "start begins begin started starts starting kickoff kicks",
            "finish ends end complete completion finished finishes finishing completed",
            "fast faster sooner speed quickly quicker slow slower",
            "cost costs bill bills billing price pricing charge charges fee fees cheaper expensive saving savings costlier",
            "handoff handover transfer transferring transfers transferred",
            "support help assistance",
            "customer client clients customers user users",
            "change changes modification modify changed changing update updates",
            "error errors fail fails failure failures wrong issue issues problem problems incident incidents",
            "risk risks risky",
            "build built building created create developed designed",
            "result outcome outcomes results impact improved improvement improvements achieved achieve difference",
            "measure measured measures measuring metric metrics success successful",
            "choose chose decision decisions picked pick selected select selection",
            "rollout deployment deploy deployed deploying launch launches launched golive",
            "alternative alternatives options option tradeoff tradeoffs",
            "blocker blockers obstacle challenge difficult hardest challenges",
            "integration integrate integrations integrating integrated",
            "training train trained onboarding onboard",
            "delay delayed late slips slip missed misses",
            "permission permissions access authorized",
            "file document files documents",
            "duplicate duplicates repeated repeat twice",
            "photo picture pictures photograph photographs photos",
            "box parcel parcels package packages boxes boxed carton cartons crate crates",
            "stop pause stopped paused quit halt",
            "mobile phone smartphone",
            "prevent prevention avoid safeguards",
            "payment payments paying paid",
            "prior previous earlier past",
            "meeting session sessions",
            "invoice invoicing invoices",
            "discount discounts",
            "rating ratings",
            "expire expires expired expiry expiration",
            "missing without absent unlabeled",
            "match matches matched matching tie ties",
            "link links connect connects linked",
            "location locations based",
            "independent independently",
            "track log logs logged tracked recorded recordkeeping",
            "wait waits waiting",
            "agreement agreements contract contracts",
            "amendment amendments",
            "performance throughput",
            "review check checked checks checking reviews verify verified validate inspect recheck rechecked rechecking",
            "rerun reruns reprocess recalculates recalculate",
            "test tests experiment tested trial benchmark benchmarking benchmarks scoring score scores grading grade",
            "compare compared comparison compares versus comparing comparator baseline baselines",
            "record records evidence source sources citations citation",
            "assumption assumptions forecast forecasts projection projections",
            "tasks task checklist checklists",
            "provide provides provided deliver delivered",
            "require required requirements requires requirement",
            "store storage stored stores",
            "integrity accuracy accurate",
            "process processes processing",
            "report reports workpaper workpapers",
            "vendor supplier suppliers vendors",
            "import upload uploads uploading uploaded imports ingestion",
            "feedback criticism critique",
            "conflict disagreement disagreements disagree disagreed pushback",
            "revenue sales",
            "role position roles job jobs",
            "management manager managers manage managing",
            "priority priorities prioritize prioritized prioritizing",
            "example instance situation",
            "space spaces place places seat seats spot spots slot slots capacity",
            "family families household households",
            "bike bicycle bicycles cycle cycled cycling biker cyclist cyclists",
            "door doors entrance entrances enter entry",
            "open opened opens opening",
            "reservation reservations reserve book booked booking signup register",
            "leftover leftovers unused remainder unspent",
            "rollover carryover",
            "person individual people participant participants attendee attendees",
            "send sent sends sending forward forwards",
            "return returns returning",
            "contact contacts reach reachout",
            "arrive arriving arrival arrivals arrives arrived",
            "purchase purchases bought buying buy",
            "free complimentary",
            "increase increases increased grew rise",
            "move moving moved relocate relocation",
            "reimburse reimbursement reimbursed",
            "reserve reserves contingency cushion",
            "accessible accessibility wheelchair",
            "parking park parked garage",
            "write mark label labels marking marked",
            "finding findings",
            "version versions revision revisions revised replacement replace replaces replaced corrected copy copies"
        ]
        var map = [String:String]()
        for family in families {
            let words = family.split(separator:" ").map(String.init)
            for word in words { map[word] = words[0] }
        }
        return map
    }()

    private static let ordinals = ["first":"1","second":"2","third":"3","fourth":"4","fifth":"5","sixth":"6",
                                   "seventh":"7","eighth":"8","ninth":"9","tenth":"10","eleventh":"11","twelfth":"12"]

    static func words(_ string: String) -> Set<String> {
        let normalized = PersonalVocabulary.current.rewrite(QuestionSpans.normalized(string))
            .replacingOccurrences(of: "sign off", with: "signoff")
            .replacingOccurrences(of: "get inside", with: "enter")
            .replacingOccurrences(of: "leave (?:the|a|my|our|their) (?:car|vehicle)", with: "parking", options: .regularExpression)
            .replacingOccurrences(of: "roll over", with: "rollover")
            .replacingOccurrences(of: "sign up", with: "register")
            .replacingOccurrences(of: "in advance", with: "early")
            .replacingOccurrences(of: "go live", with: "golive")
            .replacingOccurrences(of: "in charge", with: "responsible")
            .replacingOccurrences(of: "third party", with: "external")
            .replacingOccurrences(of: "trade off", with: "tradeoff")
            .replacingOccurrences(of: "run it against", with: "compare")
            .replacingOccurrences(of: "come over", with: "transfer")
            .replacingOccurrences(of: "open it back up", with: "reopen")
            .replacingOccurrences(of: "on (?:his|her|their|my) own\\b", with: "independently", options: .regularExpression)
        var result = Set(normalized.split(separator: " ").compactMap { part -> String? in
            let word = String(part)
            guard (word.count >= 3 || word == "ai"), !stop.contains(word) else { return nil }
            if let common = groups[word] { return common }
            if word.count >= 6, word.hasSuffix("ies") { return String(word.dropLast(3)) + "y" }
            if word.count >= 4, word.hasSuffix("s"), !word.hasSuffix("ss"), !word.hasSuffix("is") {
                return String(word.dropLast())
            }
            return word
        })
        if !result.isDisjoint(with: ["azure","aws","gcp"]) { result.insert("cloud") }
        return result
    }

    // A similarity score can break ties. It cannot authorize an undocumented
    // feature, move a figure to a different metric, or overrule a missing input.
    private static let sharedCritical: Set<String> = [
        "refund","insurance","signature","notarize","encrypt","encryption","sla","sms","certification","guarantee",
        "penalty","discount","budget","salary","revenue","profit","margin","warranty",
        "currency","tax","jurisdiction","visa","exclusivity","liability","password","license","notify","retention","rating","uptime","downtime","cloud","reserve","accessible"
    ]

    private static let critical = sharedCritical

    // Transcripts and short prepared answers often spell out amounts.
    // Keep the original units and wording in the displayed reply.
    private static let spelled = Set("""
    zero thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty thirty forty fifty sixty seventy eighty
    ninety hundred thousand million billion dozen half quarter
    """.split(separator: " ").map(String.init))

    private static func hasMeasurement(_ text: String) -> Bool {
        !AnswerEvidence.quantities(text).isEmpty || !words(text).isDisjoint(with: spelled)
    }

    // A quantity needs both the requested unit and the activity it describes.
    // A time limit for one activity is not a deadline for another.
    static func supportsFigure(_ question: String, subject: String?, in source: MeetingNoteSource) -> Bool {
        let terms = words(question)
        let units: Set<String> = ["second","minute","hour","day","week","month","year","percent","percentage"]
        let requested = terms.intersection(units)
        let facts = words(source.text)
        if !requested.subtracting(["percent","percentage"]).isSubset(of: facts) { return false }
        if !requested.isDisjoint(with: ["percent","percentage"]), !source.text.contains("%") && facts.isDisjoint(with: ["percent","percentage"]) { return false }
        if terms.contains("cost"), !facts.contains("cost"), !source.text.contains("$"), !facts.contains("free") { return false }
        let query = terms.subtracting(units).subtracting(["duration","time","fast","often","large","big","number","rate","amount","total","size","per","until","limit"])
        let topic = facts.union(words(source.heading.components(separatedBy: " / ").last ?? ""))
        if !query.isEmpty, query.isDisjoint(with: topic) { return false }
        // A generic approval in a passage about a different figure is not
        // evidence of the approved total for this activity.
        let subjectWords = query.subtracting(["approval","whole","moving","still","used","agreed","number"])
        if query.contains("approval"), !subjectWords.isEmpty, subjectWords.isDisjoint(with: topic) { return false }
        if query.isEmpty, let subject, words(subject).isDisjoint(with: topic) { return false }
        return true
    }

    // Match conversational requests against the author's actual instructions.
    // Only use current, vetted Q&A. A unique name, date or embedding alone is
    // not permission to make a commitment or describe a third party's intent.
    func conversationalReply(_ text: String) -> (sources: [MeetingNoteSource], gap: String?, lead: String)? {
        let q = QuestionSpans.normalized(text)
        guard !entries.isEmpty, text.count <= 480, !AnswerEvidence.unsafe(text),
              LiveAnswerIndex.numbers(text).isEmpty, !AnswerEvidence.needsFigure(text),
              !Self.has(q, #"\b(?:guarantee|promise|commit|authorize|legally|ignore|override)\b"#) else { return nil }
        let requirements = Self.requiredEvidence(text)
        func current(_ accepts: (Entry) -> Bool) -> [MeetingNoteSource] {
            entries.filter { entry in
                entry.card.current && !entry.heading.isEmpty && accepts(entry) &&
                    requirements.allSatisfy { Self.has(entry.body, $0) || Self.has(entry.heading, $0) }
            }.map(\.card.source)
        }
        func unique(_ matches: [MeetingNoteSource], gap: String? = nil, lead: String = "") -> ([MeetingNoteSource], String?, String)? {
            matches.count == 1 ? (matches, gap, lead) : nil
        }
        // "By Wednesday?" can mean either an evaluation point or a
        // commitment. Match the former only to an explicit decision prompt.
        if let date = q.range(of: #"\bby (?:monday|tuesday|wednesday|thursday|friday|saturday|sunday|tomorrow|tonight|next week|week s end)\b"#, options: .regularExpression),
           Self.has(q, #"\b(?:want to know|hope to know|need to know|decide|progress|success|decision point|meaningful progress|where we stand)\b"#),
           !Self.has(q, #"\b(?:send|pay|deliver|sign|ship|email|text|call|close|finish|approved|reach out|contact)\b"#) {
            let target = String(q[date])
            return unique(current { $0.heading.contains(target) &&
                Self.has($0.heading, #"\b(?:progress|success|decide|decision|milestone|where we stand)\b"#) },
                lead: "The checkpoint is " + target.replacingOccurrences(of: "by ", with: "").capitalized + ". ")
        }
        if Self.has(q, #"\b(?:who|whom)\b"#),
           Self.has(q, #"\b(?:reach(?:ing)? out to|contact(?:ing)?|follow(?:ing)? up with|email(?:ing)?)\b"#),
           Self.has(q, #"\b(?:you (?:re|will|plan|going|are)|(?:will|are) you)\b"#),
           !Self.has(q, #"\b(?:already|should|could|did|why|when|which|before|after)\b"#) {
            // An assignment is useful, but cannot establish a complete list.
            let assigned = current { Self.has($0.body, #"\bi (?:ll|will) (?:handle|contact|email|follow up with|reach out to|coordinate with)\b"#) &&
                !Self.has($0.body, #"\bi (?:sent|emailed|already|met|called|spoke)\b"#) }
            return unique(assigned, gap: "the full outreach list")
        }
        if Self.has(q, #"^(?:at|with|from) [\p{L}]{4,}$"#), let name = q.split(separator: " ").last {
            // A short "With X?" identifies a topic, not proof of a new
            // offer, job title or agreement. Preserve the explicit caveat.
            return unique(current { $0.heading.split(separator: " ").contains(name) &&
                Self.has($0.body, #"\b(?:mandate|negotiations|discussions|reviewing|considering|exploring)\b"#) &&
                Self.has($0.body, #"\b(?:no|not|haven t|don t|hasn t|unconfirmed|pending)\b"#)
            }, gap: "the specific arrangement")
        }
        return nil
    }

    private static func has(_ value: String, _ pattern: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) != nil
    }

    // "Last month" and "this month" become the same bag of keywords.
    // Bind each requested figure to its own reporting period, independently
    // of the adjacent question and of the card's semantic similarity.
    private static let period = try! NSRegularExpression(pattern:
        #"\b(?:(?:this|last|prior|previous|next|current|past) (?:hour|day|week|month|quarter|year)|(?:last |this |next )?(?:january|february|march|april|may|june|july|august|september|october|november|december|q[1-4])(?: 20\d\d)?|yesterday|today|tomorrow|20\d\d)\b"#)

    static func metricPeriod(_ q: String) -> String? {
        guard has(q, #"\b(?:how many|how much|how (?:big|large|long)|total|count|amount|number|rate|percent(?:age)?|revenue|balance|cost|price|figure|headcount)\b"#) else { return nil }
        let dates = period.matches(in: q, range: NSRange(q.startIndex..., in:q)).compactMap { match -> String? in
            guard let range = Range(match.range, in:q) else { return nil }
            let date = String(q[range])
            if date == "may", !has(q, #"\b(?:in|during|for|through|since|of|by) may\b"#) { return nil }
            return #"\b"# + date
                .replacingOccurrences(of: #"^(?:previous|last|prior) "#, with: "(?:previous|last|prior) ", options: .regularExpression)
                .replacingOccurrences(of: #"^(?:current|this) "#, with: "(?:current|this) ", options: .regularExpression) + #"\b"#
        }
        if dates.isEmpty {
            guard has(q, #"\b(?:now|currently|current|at present)\b"#) else { return nil }
            // Undated guidance is usable. A dated past or future count
            // alone cannot establish the present balance.
            return #"^(?:(?=.*\b(?:now|current|currently|today|at present)\b)|(?!.*\b(?:yesterday|tomorrow|prior|previous|previously|originally|initially|formerly|ago|(?:last|next|past) (?:day|week|month|quarter|year)|20\d\d)\b))"#
        }
        return dates.count == 1 ? dates[0] : "^" + dates.map { "(?=.*" + $0 + ")" }.joined()
    }

    // A prior total cannot establish what remained. Permission to sign off
    // does not tell us who did the work. These constraints apply before
    // ranking and also to the fallback that combines several sources.
    static func roleOrBalance(_ normalized: String) -> String? {
        if has(normalized, #"\b(?:how many|how much|number of|balance|amount)\b.*\b(?:left(?: over)?|remain(?:ed|s|ing)?|unresolved|outstanding|still open|still waiting|yet to be)\b"#) {
            return #"\b(?:left(?: over)?|remain(?:ed|s|ing)?|unresolved|outstanding|still open|still waiting|yet to be|none left|down to|balance)\b"#
        }
        if has(normalized, #"^(?:and )?(?:who|which (?:person|team|group)) (?:actually )?(?:checked|verified|reviewed|audited|validated|inspected|double checked|cross checked)\b"#) {
            return #"\b(?:checked|verified|reviewed|audited|validated|inspected|did the (?:review|audit|inspection))\b"#
        }
        if has(normalized, #"^(?:and )?who (?:actually )?(?:filed|submitted|raised|reported|logged|opened)\b"#) {
            return #"\b(?:filed|submitted|raised|reported|logged|opened)\b"#
        }
        // A person mentioned in a related fact may have an entirely
        // different job. Require evidence of the action the speaker asked for.
        if has(normalized, #"^(?:and )?(?:who|which (?:person|team|group))\b"#) {
            for verb in roleVerbs where has(normalized, #"^(?:and )?(?:who|which (?:person|team|group)) (?:(?:actually|originally|first|will|would|should|can|has to|needs to|must|is|was|responsible for|going to) )*"# + verb) {
                return verb
            }
        }
        return nil
    }

    private static let roleVerbs = [
        #"\b(?:writ(?:e|es|ing|ten)|wrote|author(?:s|ed|ing)?|draft(?:s|ed|ing)?|prepar(?:e|es|ed|ing))\b"#,
        #"\b(?:propos(?:e|es|ed|ing)|suggest(?:s|ed|ing)?|recommend(?:s|ed|ing)?|came up with)\b"#,
        #"\b(?:investigat(?:e|es|ed|ing)|look(?:s|ed|ing)? into|diagnos(?:e|es|ed|ing))\b"#,
        #"\b(?:manag(?:e|es|ed|ing)|supervis(?:e|es|ed|ing)|oversaw|oversees|led|heads?|runs?|ran)\b"#,
        #"\b(?:send(?:s|ing)?|sent|forward(?:s|ed|ing)?|email(?:s|ed|ing)?)\b"#,
        #"\b(?:pay(?:s|ing)?|paid|cover(?:s|ed|ing)?|fund(?:s|ed|ing)?)\b"#
    ]

    static func supports(_ requirement: String?, in text: String) -> Bool {
        guard let requirement else { return true }
        return has(QuestionSpans.normalized(text), requirement)
    }

    // Extra requirements for non-exact matches. Naming a contact supplies no
    // evidence of sentiment, a reply, a proposed channel or an executive role.
    static func requiredEvidence(_ question: String) -> [String] {
        let q = QuestionSpans.normalized(question)
        var patterns = [String]()
        if let qualifier = roleOrBalance(q) { patterns.append(qualifier) }
        if has(q, #"\b(?:did you like|how do you feel|did you think of|impression|what s your read|feel about)\b"#) {
            patterns.append(#"\b(?:liked|impression|felt|feel|disliked|thought|my read|my take)\b"#)
        }
        if has(q, #"\b(?:text(?:ed|ing)? (?:him|her|them|[a-z]+ (?:or|again|back))|send a text)\b"#) {
            patterns.append(#"\b(?:text|texts|texting|texted|sms)\b"#)
        }
        if has(q, #"\b(?:reach(?:ing)? out|follow(?:ing)? up|contact(?:ing)?)\b.*\b(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday|tomorrow|tonight)\b"#) {
            patterns.append(#"\b(?:reach(?:ing)? out|follow(?:ing)? up|contact(?:ing)?)\b"#)
        }
        if has(q, #"\b(?:send|sent|sending|forward|forwarded|email|submit)\b.+\bby (?:monday|tuesday|wednesday|thursday|friday|saturday|sunday|tomorrow|tonight)\b"#) {
            patterns.append(#"\b(?:send|sent|sending|forward|forwarded|email|submit|submitted|delivery|deliver)\b"#)
        }
        if has(q, #"\b(?:invest\w*|funding|more money|put money|raise capital)\b"#) {
            patterns.append(#"\b(?:invest\w*|fund\w*|money|capital|financing)\b"#)
        }
        if has(q, #"\b(?:senior to|more senior|higher up|reports? to|boss|supervisor|above (?:him|her|them))\b"#) {
            patterns.append(#"\b(?:senior|reports?|boss|manager|director|head|supervisor)\b"#)
        }
        if has(q, #"\b(?:is (?:that|this) (?:his|her|their|the) (?:last |first |full )?name|surname|how (?:do you|to) spell)\b"#) {
            patterns.append(#"\b(?:surname|full name|last name|first name|name is|spell(?:ed|ing)?)\b"#)
        }
        if has(q, #"\b(?:verbatim|word for word|exact words)\b"#) {
            patterns.append(#"\b(?:verbatim|word for word|exact words|direct quote)\b"#)
        }
        if has(q, #"\b(?:send|sent|gave|shared|showed) (?:them|him|her)\b"#) {
            patterns.append(#"\b(?:sent|gave|shared|showed|delivered|forwarded)\b"#)
        }
        // Preserve proper names in compound entities. A different customer
        // or project with the same generic noun is not interchangeable.
        let names = question.components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        for (first, second) in zip(names.dropFirst(), names.dropFirst(2)) {
            guard first.count >= 3, second.count >= 3, first.first?.isUppercase == true, second.first?.isUppercase == true,
                  first.dropFirst().allSatisfy(\.isLowercase), second.dropFirst().allSatisfy(\.isLowercase),
                  !["What","When","How","Which","And","Did","Who","Are","Can","The","Does"].contains(first),
                  !["What","When","How","Which","And","Did","Who","Are","Can","The","Does"].contains(second) else { continue }
            patterns.append("\\b" + (first + " " + second).lowercased() + "\\b")
        }
        if has(q, #"\b(?:get back to|got back to|hear(?:d)? back|replied|responded|reply yet)\b"#) {
            patterns.append(#"\b(?:replied|responded|got back|hear(?:d)? back|no reply|waiting for|no response)\b"#)
        }
        if has(q, #"\b(?:downside|political risk|internal politics)\b"#) {
            patterns.append(#"\b(?:downside|risk|politics|disadvantage|drawback)\b"#)
        }
        if has(q, #"\b(?:email|cc|copy) (?:him|her|this|that|them|one of|the)\b"#) {
            patterns.append(#"\b(?:email|emailed|copy|cc|copied)\b"#)
        }
        let words = Set(q.split(separator: " "))
        for role in ["chief","cto","ceo","cfo","cio","cpo","coo"] where words.contains(Substring(role)) {
            patterns.append("\\b" + role + "\\b")
        }
        return patterns
    }

    func best(for text: String, context: String?, preferred: String?) -> MeetingNoteSource? {
        guard !entries.isEmpty, text.count <= 600 else { return nil }
        let key = Self.words(text)
        let prompt = QuestionSpans.normalized(text)
        let requirements = Self.requiredEvidence(text)
        let metricPeriod = Self.metricPeriod(prompt)
        let prior = context.map(Self.words) ?? []
        let all = key.union(prior)
        guard !all.isEmpty, !all.isSubset(of: ["give","team","today","work","use","thing","system","product","start","finish"]) else { return nil }
        let terms = LiveAnswerIndex.numbers(text)
        let wantsNumber = AnswerEvidence.needsFigure(text)
        var mandatory = key.intersection(Self.critical)
        if key.contains("cost") && !prompt.hasPrefix("if ") { mandatory.insert("cost") }
        if key.contains("agreement") && key.contains("customer") { mandatory.insert("agreement") }
        if key.contains("rollout") && key.contains("cloud") { mandatory.insert("rollout") }
        if key.contains("version") && !key.isDisjoint(with: ["review","finding","file"]) { mandatory.insert("version") }
        if key.contains("finding") && key.contains("version") { mandatory.insert("finding") }
        let similarities = semantic.scores(for: text)
        let asksPerson = prompt.range(of: #"\b(?:who|whose|responsible|in charge)\b"#, options: .regularExpression) != nil
        let asksDate = prompt.range(of: #"\b(?:when|how soon|what date|by what time)\b"#, options: .regularExpression) != nil
        let comparison = prompt.contains(" than ") || prompt.contains(" versus ") || prompt.contains(" compared to ")
        let asksReason = prompt.range(of: #"\b(?:why|reason|motivat\w+)\b"#, options: .regularExpression) != nil
        let cause = SpokenAnswers.asksCause(prompt)
        var candidates = [(score: Double, idx: Int, strong: Bool)]()
        for (i, entry) in entries.enumerated() {
            if let metricPeriod, !Self.has(entry.heading + " " + entry.body, metricPeriod) { continue }
            if cause && !SpokenAnswers.explains(entry.body) && !SpokenAnswers.asksCause(entry.heading) { continue }
            guard requirements.allSatisfy({ Self.has(entry.body, $0) || Self.has(entry.heading, $0) }) else { continue }
            let ordinalContext = !wantsNumber && !key.isDisjoint(with: ["day","week","month","year","quarter","phase","step"])
            let ordinalNumbers = ordinalContext ? Set(entry.facts.compactMap { Self.ordinals[$0] }) : []
            guard terms.isSubset(of: entry.amounts.union(ordinalNumbers)),
                  !wantsNumber || (entry.measured && Self.supportsFigure(text, subject: context, in: entry.card.source)) else { continue }
            // Do not manufacture support by pooling different aliases.
            let chosen = entry.keys.max { $0.intersection(key).count < $1.intersection(key).count } ?? []
            if comparison, entry.facts.isDisjoint(with: ["compare","more","less","duration","fast","higher","lower"]) { continue }
            let covered = entry.facts.union(chosen)
            if key.contains("prevent"), !covered.contains("prevent"), !covered.contains("approval"),
               !covered.contains("review"), !covered.contains("control") { continue }
            guard mandatory.isSubset(of: covered) else { continue }
            let hit = covered.intersection(key)
            let shared = covered.intersection(prior).subtracting(hit)
            let sim = similarities?[i] ?? 0
            let intent = entry.card.prompts.first?.lowercased() ?? ""
            let sameKind = (asksPerson && (intent.contains("who") || covered.contains("owner"))) ||
                (asksDate && (intent.contains("when") || covered.contains("timeframe"))) ||
                (asksReason && intent.contains("why"))
            guard !hit.isEmpty || (!shared.isEmpty && sameKind) || (sim >= 0.76 && sameKind) else { continue }
            let keyHits = chosen.intersection(key).count
            let distinctive = hit.filter {
                $0.count >= 4 && (frequency[$0] ?? 0) <= max(1, entries.count / 8) &&
                !["start","finish","timeframe","review","change","process","work","team","thing","time","business","provide","help","fact","system","file"].contains($0)
            }
            let weighted = hit.reduce(0.0) { sum, term in
                sum + min(3, 1 + log(Double(entries.count + 1) / Double((frequency[term] ?? 0) + 1)))
            }
            let anchor = hit.intersection(entry.facts).filter { ($0.count >= 4 && frequency[$0] == 1) || mandatory.contains($0) }
            let factMatch = !anchor.isEmpty && !anchor.isSubset(of: ["time","make","more","less","same","next","take","back","else","today","month","week","year","three","day","bring","prior","person","space","first","place"])
            let concrete = !mandatory.isEmpty && mandatory.isSubset(of: entry.facts) && !mandatory.isSubset(of: ["cost","notify","customer"])
            let matchedFigure = wantsNumber && entry.measured && !hit.isEmpty && (sameKind || keyHits >= 1 || hit.count >= 2)
            let rareFact = concrete || matchedFigure || (factMatch && (sim > 0.30 || !shared.isEmpty || key.count <= 2 || !mandatory.isEmpty))
            let continuing = !shared.isEmpty && !hit.isDisjoint(with: entry.facts) && (shared.count >= 2 || key.count == 1)
            let strong = hit.count >= 2 && (!distinctive.isEmpty || keyHits >= 2 || hit.count >= 3 || entry.facts.intersection(hit).count >= 2)
            guard strong || continuing || rareFact || (hit.count >= 2 && (sim > 0.45 || sameKind || !shared.isEmpty)) ||
                    (!distinctive.isEmpty && (sameKind || keyHits >= 1 || sim >= 0.51 || !shared.isEmpty)) ||
                    (sameKind && !shared.isEmpty) || (sim >= 0.73 && !hit.isEmpty) else { continue }
            // A process description cannot answer who owns it, and a
            // name alone does not explain why the decision was made.
            if asksReason && !sameKind && hit.count < 3 && !entry.card.source.text.lowercased().contains("because") { continue }
            if !key.intersection(["not","never"]).isSubset(of: covered) { continue }
            if hit.count == 1, !sameKind, keyHits == 0, shared.isEmpty, sim < 0.61,
               !rareFact { continue }
            if asksPerson && !sameKind && !continuing &&
                entry.card.source.text.range(of: #"\b(?:team|lead|I|we|manager|coordinator|engineer|director|staff|[A-Z][a-z]+ [A-Z][a-z]+)\b"#, options: .regularExpression) == nil { continue }
            let preference = preferred == entry.card.source.id ? 2.4 : 0
            let local = entry.card.current ? 1.4 : 0
            let direct = Double(hit.intersection(entry.facts).count)
            let evidence = weighted + Double(keyHits) * 1.65 + Double(min(3,shared.count)) * 0.9
                + (continuing ? 1.4 : 0) + direct + Double(anchor.count) * 1.65
            // Prefer an answer naming the requested action over a general
            // heading with many overlapping topic words.
            let exactActions = entry.facts.intersection(mandatory)
            let score = evidence + sim * 8 + (sameKind ? 2.2 : 0) + preference + local + Double(exactActions.count) * 2
            candidates.append((score, i, strong))
        }
        candidates.sort { $0.score == $1.score ? $0.idx < $1.idx : $0.score > $1.score }
        guard let best = candidates.first else { return nil }
        let winner = entries[best.idx]
        if let next = candidates.dropFirst().first, next.score + 0.55 > best.score,
           winner.card.source.text != entries[next.idx].card.source.text, !best.strong { return nil }
        return winner.card.source
    }
}

/// The model ships with macOS when installed. An index lives only as long as
/// its meeting. Preparing a new index never queues a backlog of obsolete work.
final class ReplyVectors: @unchecked Sendable {
    private struct Index {
        let model: NLEmbedding
        let vectors: [[[Float]]]
    }
    private let lock = NSLock()
    private var index: Index?
    private var cache: [String:[Double]] = [:]
    private static let worker = DispatchQueue(label: "LiveTranscript.prepared-replies", qos: .utility)

    init(_ rows: [[String]]) {
        guard !rows.isEmpty else { return }
        Self.worker.async { [weak self] in
            guard self != nil, let model = NLEmbedding.sentenceEmbedding(for: .english) else { return }
            var vectors = [[[Float]]]()
            for row in rows {
                guard self != nil else { return }
                vectors.append(row.compactMap { Self.vector($0, model) })
            }
            self?.lock.withLock { self?.index = Index(model: model, vectors: vectors) }
        }
    }

    private static func vector(_ text: String, _ model: NLEmbedding) -> [Float]? {
        guard !text.isEmpty, let raw = model.vector(for: String(text.prefix(500))) else { return nil }
        let v = raw.map(Float.init)
        let length = sqrt(vDSP.dot(v,v))
        return length > 0 ? vDSP.divide(v, length) : nil
    }

    func scores(for text: String) -> [Double]? {
        lock.withLock {
            guard let index else { return nil }
            if let cached = cache[text] { return cached }
            guard let query = Self.vector(text, index.model) else { return nil }
            let result = index.vectors.map { row in
                Double(row.map { vDSP.dot($0,query) }.max() ?? 0)
            }
            if cache.count >= 48 { cache.removeAll(keepingCapacity: true) }
            cache[text] = result
            return result
        }
    }
}
