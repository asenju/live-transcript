import Foundation

/// Short, verbatim spans only. The full analysis still handles implicit and multipart questions.
public enum LiveQuestions {
    private static let opening = try! NSRegularExpression(pattern:
        #"^(?:(?:so|and|but|sorry|wait|actually|okay|ok|yeah|well|then|also|right|um|uh|like|please|first|second|finally|quick question|one more thing|one last thing|one more question|one last question|last question|another question|two questions|real quick)\s+)*(?:(?:what|why|when|where|which|who|whose|how)\b|(?:do|does|did)\s+\p{L}+\b|(?:can|could|would|will|should|are|is|was|were|have|has)\s+(?:you|we|they|i|he|she|someone|somebody|anyone|anybody|everyone|everybody|these|those|the|your|a|an|there|it|that|this|any|our)\b|(?:tell|show|walk|talk|give)\s+(?:us|me)\b|(?:you\s+)?explain\b)"#)
    // Bare noun subjects ("Can visitors…", "Is document matching…")
    // are common. A list of pronouns and articles misses them.
    private static let nounQuestion = try! NSRegularExpression(pattern:
        #"^(?:(?:and|so|but|okay|uh|um) )*(?:can|could|would|will|should|is|are|was|were|have|has) (?!to |also |just |really |actually |not |like |about |going |doing |based |called |used )\p{L}{3,} "#)
    // Recognizers frequently omit punctuation between a false start and the actual request.
    private static let restart = try! NSRegularExpression(pattern:
        #"(?:[,;:]\s*|\b(?:sorry|wait|actually|anyway|okay)\s+)(?=(?:what|why|when|where|which|who|how|can|could|would|is|are|do|does|will|tell|show|walk|explain)\b)"#, options: .caseInsensitive)
    private static let condition = try! NSRegularExpression(pattern:
        #"^(?:(?:and|so|wait|sorry|okay|well|actually|but|um|uh)\s+)*(?:if|once|unless|assuming)\b"#)
    private static let chatter = ["can you hear", "you hear me", "you see my screen", "can you see my screen", "can you see the screen",
                                  "does that make sense", "any questions"]
    // The automatic classifier can also nominate spans that never passed latest().
    // Keep this filter separate from manual selection and transcript storage.
    private static let noise = try! NSRegularExpression(pattern:
        #"^(?:(?:yes|yeah|so|and|hi|hey|well|like|uh|um|okay|right|ok) )*(?:give (?:me|us) (?:a |one |1 |a quick )?(?:sec|moment|second|2nd|minute)(?: please)?$|how (?:are you(?: today| doing(?: today)?)?|s it going|do you do)$|why are you so (?:nice|kind|sweet)$|is we (?:also |just )?(?:run|use|do|have)\b|what (?:we|i) (?:do|did) (?:here )?is\b)"#)
    // An auxiliary inside an explanation ("when we …, we …") or a
    // relative clause ("which is …") is not a request to the listener.
    private static let narration = try! NSRegularExpression(pattern:
        #"^(?:(?:and|so|but|then|well|okay|right|um|uh) )*(?:which is (?:a |an |then |actually |very |really |quite |important |common |good |great |the reason )|when (?:we|i|you|they|that|(?:[a-z]+ ){1,3}(?:uses|does|runs)) .+ (?:we|i|you|they) (?:get|use|run|end|usually|often|oftentimes|convert|want|find|need) |what (?:we|i) (?:used|arrived|found|learned|did|decided) |what (?:the .+? does|s .+? to us) is |how (?:this|it) will .+ is |where (?:you|we|they) are$|have a (?:good|great|nice|wonderful) |how (?:long|much) you (?:ve|have) (?:well|um|uh|i) )"#)
    private static let scenarioStatement = try! NSRegularExpression(pattern:
        #"^(?:(?:and|so|but|then|well|okay|um|uh) )*if .+ (?:we|i|you|they) (?:would |usually |could |might |should |will |can |m (?:sure|pretty sure) )"#)
    private static let smallTalk = try! NSRegularExpression(pattern:
        #"^(?:(?:hey|hi|so|and|yeah|okay|um|uh|well|like) )*(?:(?:\p{L}+ )?how (?:you doing|was your (?:day|weekend|trip)|s your day going)|(?:do )?you know (?:what i mean|what it is)|you (?:know|see)|what was i saying|(?:who|what) (?:was|am) i thinking of|i was thinking of (?:who|what)|it s hard to know right)$"#)
    private static let reportedQuestion = try! NSRegularExpression(pattern:
        #"\b(?:(?:he|she|they|(?:both )?these guys|this guy|i) (?:just |might |would |could )*(?:be like|was like|said|asked|told me)|you say well) (?:well |like |hey )*(?:what|how|who|where|why|do you|can you|are you)\b"#)

    // Only suppress a complete social or call-setup turn. Business requests
    // mentioning a trip, a route, a call or the weather still need answers.
    private static let pleasantry = try! NSRegularExpression(pattern:
        #"^(?:(?:hey|hi|so|and|sorry|yeah|oh|well|okay|um|uh|by the way|before we start) )*(?:did you (?:bike|cycle|drive|walk|run|ride|commute|fly) (?:in|here|to work|to the office)|did you (?:take|catch) (?:the |a )?(?:train|bus|subway|ferry|tram|metro) (?:in|here|to work)|how (?:was|s|is) (?:your |the )?(?:trip|flight|ride|drive|weekend|morning|afternoon|evening|week|vacation|holiday|lunch|commute|traffic|weather)(?: in| going| so far| over there| there| back| home| getting here)?|what s the weather like(?: there| over there)?|is it (?:sunny|raining|snowing|cold|warm|hot|nice|windy|cloudy) (?:out|there|outside|over there)|(?:did you|have you) (?:had|have|get|grab|eat|eaten|finish|grabbed) (?:a |your |any |some )?(?:coffee|tea|lunch|breakfast|dinner|a bite)(?: yet)?|do you (?:enjoy|like|play) (?:hiking|golf|tennis|soccer|baseball|basketball|skiing|cycling|coffee|tea)|(?:can|could|may) i ask (?:one |a |another )?(?:more |quick |last |other )?question|(?:can|could) (?:we|you) (?:slow down|speak up|repeat that)(?: a (?:little )?bit)?(?: there)?|how do i pronounce your name|(?:am i|are you|is my (?:audio|video|microphone|mic|camera)) (?:muted|on mute|coming through|breaking up|frozen|working|on)|can (?:everyone|everybody|you all) (?:hear me|see (?:my|the) screen))(?: today| this morning| this afternoon| yesterday| last night| too| as well| okay| ok| now| please)?$"#)

    // These are whole turns. A screen check or a question about someone's
    // surroundings must not absorb a request made in the same sentence.
    private static let casualQuestion = try! NSRegularExpression(pattern:
        #"^(?:(?:hi|hey|oh|ah|okay|and|so|wow|wait|sorry) )*(?:(?:did you (?:change|get new)|are you wearing new) (?:your )?(?:glasses|headphones|earbuds|shirt)|(?:can|do|did|could) you (?:hear|see|follow|hear that|see that|see it|see this|see me|see us|see my screen|hear us|hear me)|(?:did|do|have) you (?:ski|skied|run|swim|hike|surf|play golf|play tennis|play guitar|sleep well|sleep okay|get some sleep|bake (?:these|those|that)|make (?:these|those)|(?:see|watch|seen|watched|catch) (?:the|that|this) (?:game|film|movie|show|match))|(?:is|was) (?:this|that) (?:your |a |an |the )?(?:guitar|piano|bike|dog|cat|puppy|kitten|pet|coffee|tea|water|lunch|breakfast|dinner|office|home|new haircut|new background|real background|virtual background)|(?:are|were) you (?:at home|working from home|in the office|still there|back|on vacation)|(?:did|have) you (?:get|catch) (?:any|some) (?:sun|sunshine|sleep|rest))(?: today| now| okay| over there| out there| last night| this morning| over the weekend| behind you| in the background| too| yet)?$"#)

    // An agreement tag inside a continuing explanation is not a request.
    // A standalone confirmation or a real follow-up still goes through detection.
    private static func endsWithTag(_ clause: String) -> Bool {
        clause.range(of: #",\s*(?:right|you know|okay|ok)\s*\??$"#,
                     options: [.caseInsensitive, .regularExpression]) != nil
    }

    static func incidentalTag(_ text: String) -> Bool {
        guard text.contains("?"), !text.hasSuffix("?"),
              let lastMark = text.lastIndex(of: "?") else { return false }
        let follow = QuestionSpans.normalized(String(text[text.index(after: lastMark)...]))
        guard !follow.isEmpty else { return false }
        let range = NSRange(follow.startIndex..., in: follow)
        if opening.firstMatch(in: follow, range: range) != nil ||
            indirect.firstMatch(in: follow, range: range) != nil { return false }
        let clauses = text[...lastMark].split(separator: "?")
        return !clauses.isEmpty && clauses.allSatisfy { endsWithTag(String($0)) }
    }

    public static func isChatter(_ text: String) -> Bool {
        if incidentalTag(text) { return true }
        let value = QuestionSpans.normalized(text)
        let range = NSRange(value.startIndex..., in: value)
        if value.count <= 95, casualQuestion.firstMatch(in:value,range:range) != nil { return true }
        if value.count <= 120, pleasantry.firstMatch(in:value,range:range) != nil { return true }
        if smallTalk.firstMatch(in: value, range: range) != nil { return true }
        if value.range(of: #"^(?:did you (?:catch|watch|see) (?:the game|the match)(?: yesterday| last night| over the weekend)?|how was (?:the drive in|your commute)(?: today)?)$"#, options: .regularExpression) != nil { return true }
        if narration.firstMatch(in: value, range: range) != nil,
           !text.hasSuffix("?") || value.hasSuffix(" right") { return true }
        if !text.hasSuffix("?"), scenarioStatement.firstMatch(in: value, range: range) != nil,
           value.range(of: #"\b(?:what|why|when|how|who|which (?!is$)|where|assume|(?:can|could|is|would|will|do|does|should) (?:it|that|this|you|we|the))\b"#, options: .regularExpression) == nil { return true }
        return noise.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil ||
            chatter.contains { value == $0 || value.hasPrefix($0 + " ") }
    }

    // Indirect requests are common in conversation. Require a subject or
    // an embedded question so an acknowledgment alone never triggers a lookup.
    private static let indirect = try! NSRegularExpression(pattern:
        #"^(?:(?:so|and|but|yeah|well|okay|ok|actually|also|then|um|uh|just) )*(?:(?:i m|i am|we re|we are|i was|we were) (?:just |really |kind of )?(?:curious|wondering)(?= (?:about|as to|if|whether|how|why|what|when|where|who|which|can|could|do|does|is|are|would|will)\b)|i wonder|(?:i|we)(?: d| would| want to) (?:like to |love to )?(?:understand|know|hear)|(?:help|let) (?:me|us) understand|(?:my|the|another|one|a|our) (?:next |other |last |first |second |quick )?question (?:is|was|would be)|(?:any|your) thoughts on|(?:can|could|would) (?:somebody|someone|you) (?:just )?(?:clarify|elaborate)) (?:about |on |as to )?(?!that$|this$|it$).{4,}$"#)
    private static let confirmation = try! NSRegularExpression(pattern:
        #"^(?:(?:so|and|but|well|now|okay|then|or|just|maybe|also|that) )*(?:(?:i|we) (?:can |would )?(?:assume|take it|understand) (?:that )?you\b|i m not sure (?:if|whether) .*\b(?:you|we)\b|(?:we|you) (?:need|have) to (?:get|sign|go through|have) (?:a |an |the )?(?:agreement|permission|approval)\b|(?:can |could |would )?you (?:send|share|forward) (?:us |me )?(?:what|the|your|a|an|that|those)\b|we (?:can |could |should |would like to )(?:certainly |also |maybe )?(?:discuss|cover|go over|talk about) (?:the|your|what|where|how)\b|(?:no|without any) (?:remaining |further )?(?:obligations|restrictions) (?:to|on|for)\b|you (?:have|use|use a|build|store|keep|support)\b.+ (?:right|correct|is that right)$)"#)
    private static let followUp = try! NSRegularExpression(pattern:
        #"^(?:(?:so|and|then|but|well|okay|uh|um) )*(?:what (?:do|would|should|can) (?:we|you|they) do(?: now| next| then| about (?:it|that))?|how (?:does (?:that|it|this) work|(?:do|would|could|can) (?:you|we) (?:handle|check|do|implement|solve|support|build|manage|address) (?:it|that|this)|would (?:it|that|this) work)|what happens (?:then|next)|what (?:is|was) (?:that|this) (?:for|based on)|(?:can|could|would|do) you (?:support|handle|do|explain|show) (?:it|that|this)(?: as well| too)?)$"#)
    private static func isFollowUp(_ question: String) -> Bool {
        let value = QuestionSpans.normalized(question)
        return followUp.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }

    // A short backchannel can land between two chunks of the caller's
    // question. Allow phonetic spellings from dictation, never an answer,
    // number, or a new question from the microphone.
    // Dictation sometimes punctuates the first syllable of "mm-hmm"
    // as initials. Normalization turns those periods into spaces.
    private static let acknowledgment = try! NSRegularExpression(pattern:
        #"^(?:(?:yeah|right|yep|okay|ok|sure|uh ?huh|[mu]?[mh](?: ?[mn])? ?h(?:m+|u[mnh]|an)|mhm|got it|i see|go (?:on|ahead)|keep going|sorry go (?:on|ahead))(?: |$)){1,2}$"#)
    // A backchannel signals that the listener is following the speaker.
    // Require the entire mic utterance to be non-substantive. In particular
    // "I follow" is safe here, "I follow a different schedule" is not.
    private static let backchannel = try! NSRegularExpression(pattern:
        #"^(?:(?:oh|ah|uh|yes|yeah|right|ok|okay|sure) ){0,2}(?:gotcha|got you|i (?:get|hear|follow|see|understand) (?:you|that|it)|i (?:follow|understand)|i (?:see|understand|know|get) what you mean|i (?:m|am) (?:with you|listening|following(?: along)?|still here)|(?:that |it )?makes sense|(?:please )?(?:go on|go ahead|continue|carry on)|(?:one|a) moment(?: please)?|sure|right|okay|yes|of course|all right)(?: (?:thanks|right|go on|go ahead))?$"#)
    // A pause request or yielding the floor is not an answer. Anchor the
    // whole utterance, including dictated ordinals, so durations, objections,
    // instructions and "let me check" commitments still end the turn.
    private static let yielding = try! NSRegularExpression(pattern:
        #"^(?:(?:hey|oh|um|uh|yeah|right|sorry|okay|ok|wait|please|just) ){0,3}(?:(?:hold on|hang on|wait|give me|give us)(?: (?:for )?(?:a |one |1 )?(?:sec|second|2nd|moment|minute))?|(?:a |one |1 )(?:sec|second|2nd|moment)|(?:please )?(?:go on|go ahead|carry on|keep going|continue|finish your thought|finish|you first|after you|keep talking|let me think)|sorry (?:to interrupt|for interrupting))(?: please| sorry)?$"#)
    public static func isBriefAcknowledgment(_ text: String) -> Bool {
        guard text.count <= 40, !text.contains("?") else { return false }
        let value = QuestionSpans.normalized(text)
        if yielding.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil { return true }
        // Single vocal acknowledgments can arrive as one word or two.
        if value.range(of: #"^(?:oh|ah|uh|okay|right|yeah|yes)(?: (?:okay|yeah))? (?:got it|i see|i got it|understood|gotcha)$"#,options:.regularExpression) != nil { return true }
        // Never strip extra words, numbers or a substantive reply.
        if value.range(of: #"^(?:ah* ?ha+|uh+ ?hu+h?|m{2,}|h+m{2,}|mm ?h+m+)$"#, options: .regularExpression) != nil { return true }
        if ["sorry","hold on","hang on","good question","good point","fair point","makes sense","one sec","one second","just a moment","understood"].contains(value) { return true }
        let range = NSRange(value.startIndex..., in: value)
        return acknowledgment.firstMatch(in: value, range: range) != nil ||
            backchannel.firstMatch(in: value, range: range) != nil
    }

    /// A speaker reading a message aloud may pause between the attribution
    /// and the quoted request. Do not extend the quote across a speaker change.
    public static func readingMessage(_ text: String, before: ArraySlice<Segment>, at time: Date) -> Bool {
        guard text.contains("?"), text.range(of: #"(?i)\b(?:mind |could you |would you |can you |do you want to )"#,
                                            options: .regularExpression) != nil else { return false }
        for item in before.suffix(2).reversed() {
            guard SpeakerSide.from(source: item.source) == .other, !item.text.contains("?"),
                  (0...12).contains(time.timeIntervalSince(item.timestamp)) else { break }
            if item.text.range(of: #"(?i)\b(?:my|our|their|his|her|the) (?:last |original )?(?:message|note|email|text)\b.{0,65}\b(?:reads?|said|says|was like|went like|as follows)[,.: ]*$"#, options: .regularExpression) != nil { return true }
        }
        return false
    }

    /// Short yes/no turns often describe the call itself. Only suppress a
    /// no-result notice, never a supported answer, caution or explicit lookup.
    public static func quietWithoutEvidence(_ text: String) -> Bool {
        guard text.count < 95 else { return false }
        let q = QuestionSpans.normalized(text)
        let words = q.split(separator: " ")
        // A restart can duplicate the opening words of a short aside.
        // Only relax the length limit. Keep the content and numeric guards.
        let repeated = (8...11).contains(words.count) && (2...min(4, words.count - 2)).contains {
            words.dropFirst($0).starts(with: words.prefix(2)) && words.count - $0 <= 7
        }
        return (words.count <= 7 || repeated)
            && q.range(of: #"^(?:(?:well|so|oh|hey|and|sorry|okay) )*(?:can|could|did|do|does|is|are|was|were|have|has|would|will)\b"#,options:.regularExpression) != nil
            && q.range(of: #"\b(?:why|how|where|which|who|what|when|price|cost|deadline|amount|approval|contract|privacy|security|agreed|approved|revenue|funding)\b"#,options:.regularExpression) == nil
            && LiveAnswerIndex.numbers(text).isEmpty
    }

    /// Some forced finals end in an ellipsis and omit a complete second
    /// question that was already visible. This only affects local lookup.
    /// Never replace an actual correction, a number or a changed condition.
    public static func preservesMoreOfQuestion(_ preview: String, than final: String) -> Bool {
        guard preview.count <= 600, final.count <= 600, !preview.contains("..."),
              !AnswerEvidence.unsafe(preview), !AnswerEvidence.unsafe(final),
              LiveAnswerIndex.numbers(preview) == LiveAnswerIndex.numbers(final) else { return false }
        let old = QuestionSpans.normalized(preview).split(separator: " ")
        let new = QuestionSpans.normalized(final).split(separator: " ")
        let changes: Set<Substring> = ["no","not","never","without","instead","except","unless","actually","rather","sorry","mean","cannot","don","isn","didn","if","only","t","one","two","before","after","different"]
        guard old.filter(changes.contains) == new.filter(changes.contains) else { return false }
        if !LiveAnswerIndex.numbers(preview).isEmpty,
           old.filter({ $0 == "over" || $0 == "under" }) != new.filter({ $0 == "over" || $0 == "under" }) { return false }
        let overlap = Set(old.filter { $0.count >= 4 }).intersection(new)
        guard old.count >= 7, overlap.count >= 2, !new.isEmpty else { return false }
        // An incomplete final syllable can replace the last word. Match
        // every earlier word and require a clipped, non-question ending.
        if preview.hasSuffix("?"), final.hasSuffix("."), old.count == new.count,
           old.dropLast().elementsEqual(new.dropLast()), let fragment = new.last,
           fragment.count == 2, old.last!.count >= 5, old.last!.hasPrefix(fragment),
           !["no","to","in","if","or","is","on","we","he","it","at","be","do","by"].contains(fragment),
           AnswerEvidence.parts(preview) != nil { return true }
        // Dictation sometimes emits an isolated pronoun and a sentence
        // boundary in place of a question opener. Only recover a complete
        // preview when the remaining words align at the end of this
        // segment. A longer replacement for one clipped syllable is OK.
        if preview.hasSuffix("?"), final.hasSuffix("?"), old.count > new.count,
           final.range(of: #"(?i)^(?:you|i|we|it)\.\s+"#, options: .regularExpression) != nil,
           new.count >= 5, LiveQuestions.latest(in: preview) != nil {
            let suffix = new.dropFirst()
            let prefix = old.dropLast(suffix.count)
            let mismatches = zip(old.suffix(suffix.count),suffix).filter { $0 != $1 }
            if prefix.contains(where: { ["how","what","who","when","where","why","which"].contains($0) }),
               mismatches.isEmpty || (mismatches.count == 1 && mismatches[0].0.count == 2 &&
                    mismatches[0].1.hasPrefix(mismatches[0].0) && mismatches[0].1.count >= 4) {
                return true
            }
        }
        // The final can lose the verb immediately after a contracted
        // negative. Only restore one word from an otherwise identical question.
        if preview.hasSuffix("?"), final.hasSuffix("."), new.count + 1 == old.count,
           old.starts(with: new), new.last == "t", ["didn","doesn","don","wasn","weren","isn","aren"].contains(new.dropLast().last ?? ""),
           old.last!.count > 2, AnswerEvidence.parts(preview) != nil { return true }
        // Forced finalization can turn "what did the inspector find?"
        // into "what did the inspector,". Require a complete question in
        // the interim and an exact prefix ending at the subject of a
        // second clause. Never restore a trailing date or other qualifier.
        if final.hasSuffix(","), preview.hasSuffix("?"), new.count + 1 == old.count,
           old.starts(with: new), let tail = AnswerEvidence.parts(preview)?.last,
           QuestionSpans.normalized(tail).range(
               of: #"^(?:what|when|where|why|how|who) (?:do|did|does|can|could|will|would|should) (?:they|you|he|she|it|we|(?:the|our|your|their|a|an) \p{L}+) \p{L}{2,}$"#,
               options: .regularExpression) != nil { return true }
        if final.contains("...") || final.contains("…") {
            // Sometimes the end of an otherwise aligned multipart question
            // becomes a single initial after a false start. Require alignment
            // on both sides of the interruption before keeping the full tail.
            if let last = new.last, last.count == 1, new.count > 9,
               new.prefix(5).elementsEqual(old.prefix(5)),
               let tail = AnswerEvidence.parts(preview)?.last {
                let tokens = QuestionSpans.normalized(tail).split(separator: " ")
                let lead = new.dropLast().suffix(4)
                if tokens.count > 4, tokens.prefix(4).elementsEqual(lead),
                   tokens[4].hasPrefix(last), tokens[4].count > 1 { return true }
            }
            return AnswerEvidence.parts(preview) != nil && new.count < old.count + 3 &&
                (new.count + 3 < old.count || new.suffix(3).contains("you"))
        }
        // A recognizer can replace a complete last clause with a broken
        // fragment ("to to.", "and who's.", a clipped word followed by
        // "you?"). Do not override fluent revisions or a new subject.
        let suffix = new.suffix(3)
        // A finalizer may restart on a question word and cut off the object
        // after the second verb. Require a long, identical prefix and no
        // changed quantity, condition or negation before using the preview.
        if final.hasSuffix(","), new.count >= 10, old.count >= new.count + 1,
           ["what","how","who","where","which","when","why"].contains(new.last!),
           old.starts(with:new.dropLast()), AnswerEvidence.parts(preview) != nil,
           canFinishAfterPause(preview) { return true }
        let repeated = new.count >= 2 && new.last == new.dropLast().last
        let clipped = final.range(of: #"(?i)(?:\b(?:and|but) (?:who|what|where|when|how)(?:['’]s)?|,\s*you|\b(?:do|did|does|will|can|would|should|could|have|has|are|is|was|were) (?:we|i|you|they|it|that|this)|\b(?:the|to|of|in|for|and|a|an))\s*[.?!]*$"#, options: .regularExpression) != nil
        let fragment = new.last!.count >= 3 && old.contains { $0.count > new.last!.count && $0.hasPrefix(new.last!) }
        guard repeated || clipped || fragment, preview.hasSuffix("?") || canFinishAfterPause(preview) else { return false }
        // Ignore a conversational preface only before an exact run of
        // four opening words. Validate corrections and quantities on the
        // entire utterance above, including the discarded preface.
        var aligned = new[...]
        if new.count >= 4, let offset = (0...(new.count - 4)).first(where: {
            new[$0...].prefix(4).elementsEqual(old.prefix(4))
        }) { aligned = new[offset...] }
        // The final may end on a determiner, one noun short of an
        // otherwise identical completed question. Require exact alignment
        // and never fill a new or corrected subject from the previous turn.
        if preview.hasSuffix("?"), !final.hasSuffix("?"), old.count == aligned.count + 1,
           ["the","our","their","your"].contains(aligned.last ?? ""),
           old.starts(with: aligned), old.last!.count >= 3,
           AnswerEvidence.parts(preview) != nil { return true }
        let significant = aligned.dropLast(fragment ? 1 : 0).filter { $0.count >= 4 && !old.contains($0) && $0 != "know" }
        guard significant.allSatisfy({ word in old.contains { $0.hasPrefix(word) || word.hasPrefix($0) && $0.count >= 4 } }) else { return false }
        if repeated, aligned.count < old.count, old.starts(with: aligned.dropLast()) { return true }
        return aligned.count + 2 <= old.count || (fragment && preview.hasSuffix("?") && overlap.count >= 3)
            || (suffix.contains("and") && clipped && AnswerEvidence.parts(preview) != nil)
    }

    // In "what did they ask for", the object is already at the front.
    // Let the preview use the final word without waiting for punctuation.
    public static func hasCompleteEnding(_ question: String) -> Bool {
        let q = question.lowercased()
        if q.hasSuffix(" by when") || q.hasSuffix(" by whom") { return true }
        guard q.hasSuffix(" for") else { return false }
        return q.range(of: #"\b(?:what|which|who|whom)\b[^?;]{1,130}\b(?:ask(?:ed|ing)?(?: (?:us|you|them|me))?|look(?:ing|ed)?|wait(?:ing|ed)?|pay(?:ing)?|paid|responsible|accountable|eligible|sign(?:ed)? up) for$"#, options: .regularExpression) != nil
    }

    /// Publish what is supported immediately. Wait for a question boundary
    /// before reporting missing evidence for the still-changing last clause.
    public static func visibleGaps(_ gaps: [String], prompt: String, interim: Bool) -> [String] {
        !interim || prompt.hasSuffix("?") ? gaps : []
    }

    /// Request the recognizer's own final result, never synthesize a final
    /// from the preview. Its last word can still be buffered after silence.
    public static func shouldRequestFinal(_ text: String, silentFor pause: TimeInterval) -> Bool {
        guard (0.26...1.4).contains(pause) else { return false }
        let tail = text.count <= 600 ? AnswerEvidence.parts(text)?.last : nil
        if canFinishAfterPause(tail ?? text) { return true }
        guard pause >= 0.38, let tail else { return false }
        if canFinishAfterPause(text) { return true }
        // A determiner on a substantial follow-up can precede the final
        // buffered noun. Do not force a split at a bare "and how ...".
        guard tail.split(separator: " ").count >= 4, latest(in: text) != nil else { return false }
        return tail.range(of: #"(?i)\b(?:the|an?|their|our|your)$"#, options: .regularExpression) != nil
    }

    public static func canFinishAfterPause(_ text: String) -> Bool {
        guard let question = latest(in: text), question.split(separator: " ").count >= 5 else { return false }
        let normalized = QuestionSpans.normalized(question)
        if hasCompleteEnding(normalized) { return true }
        return normalized.range(of: #"\b(?:and|but|or|if|unless|also|then|because|sorry|uh|um|like|the|a|an|our|your|their|for|of|whether|how|what|where|when|why|which|who|is|are|did|do|does|could|would|will|should|can)(?: you| we| they)?$"#, options: .regularExpression) == nil
    }

    public static func latest(in text: String) -> String? {
        let bounded = String(text.suffix(1200))
        if incidentalTag(bounded) { return nil }
        var spans = QuestionSpans.candidates(in: bounded)
        // The remote classifier caps its candidate list. Local detection still
        // needs the real last sentence in a long recognition result.
        if spans.count == 8, let tail = spans.popLast() {
            tail.enumerateSubstrings(in: tail.startIndex..., options: .bySentences) { sentence, _, _, _ in
                if let sentence { spans.append(sentence.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
        }
        guard var last = spans.last else { return nil }
        // A request for the exact wording can trail a restarted question.
        if bounded.range(of: #"(?i)^(?:so |and )?(?:did|does|was|is)\b.{1,160}\b(?:said|say|quote|wrote)\b.{0,140}\b(?:verbatim|word for word|exact words)[.?! ]*$"#, options: .regularExpression) != nil {
            return bounded
        }
        // An inverted "to whom?" followed by a recap is one request.
        if let prior = spans.dropLast().last, prior.range(of: #"(?i)\b(?:to|with|contact|email|call) wh(?:o|om)\?$"#, options: .regularExpression) != nil,
           last.range(of: #"(?i)^(?:who\W+)?(?:where (?:do|did) we (?:leave|land)|what did we decide|what s the plan)\b"#, options: .regularExpression) != nil {
            return prior
        }
        // Keep the question when dictation appends a spelling, a pause, or a
        // generic confirmation. Never replace the recorded words with a guess.
        if let earlier = spans.dropLast().last, earlier.hasSuffix("?"),
           last.range(of: #"^(?:(?:is|was) that (?:right|correct|what you(?:['’]re| were) (?:thinking|saying))|(?:it['’]s )?(?:\p{L}-){2,}\p{L}|or|that['’]s not a priority)[.?! ]*$"#,
                      options: [.regularExpression,.caseInsensitive]) != nil {
            spans.removeLast()
            last = earlier
        }
        let uncut = QuestionSpans.normalized(last)
        if uncut.count <= 95, casualQuestion.firstMatch(in:uncut,range:NSRange(uncut.startIndex...,in:uncut)) != nil { return nil }
        if uncut.count <= 95, uncut.range(of: #"^(?:(?:so|okay|well|and) )*(?:(?:is|are) there )?(?:any|any other|any more|any further) questions(?: from (?:the group|anyone|anybody|the team)| guys| for me| before we (?:go|wrap up))?$"#,options:.regularExpression) != nil { return nil }
        if (uncut.count <= 120 && pleasantry.firstMatch(in:uncut,range:NSRange(uncut.startIndex...,in:uncut)) != nil) ||
            reportedQuestion.firstMatch(in: uncut, range: NSRange(uncut.startIndex..., in: uncut)) != nil ||
            smallTalk.firstMatch(in: uncut, range: NSRange(uncut.startIndex..., in: uncut)) != nil { return nil }
        // Keep topical lead-ins. Stripping a product or subject before
        // "what database?" can turn a screening question into a storage answer.
        if uncut.count < 500, last.hasSuffix("?"),
           uncut.range(of: #"\b(?:ingest(?:ed|ing)?|process(?:ed|ing)?|extract(?:ed|ing)?|upload(?:ed|ing)?) .+ how (?:are you doing|do you do|does) (?:that|this|it)(?: work)?$"#, options:.regularExpression) != nil {
            return last
        }
        if last.hasSuffix("?"), uncut.count < 550,
           uncut.range(of: #"^(?:(?:like|so|and|yeah|uh|okay|you know) )*(?:is my |are my |you re able to |(?:holds?|stores?|supports?) (?:and |the |your )|(?:in terms of|regarding|as for|when it comes to) .{3,180} (?:who|where|how|what|which|why|do|does|is|are|can) |(?:your|the) .{3,80} (?:what is it|what s that|how does it work)$)"#, options:.regularExpression) != nil {
            return last
        }
        if last.hasSuffix("?"), uncut.range(of: #"\b(?:is it|is this|do you|does it|are you) (?:all |entirely )?.{3,100} (?:or is|or do|or are|or does) "#, options:.regularExpression) != nil { return last }
        if last.hasSuffix("?"), uncut.range(of: #"^(?:in what (?:way|sense)|(?:so |and )+you (?:send|sent|gave|showed|shared|have|already) .+)$"#, options: .regularExpression) != nil { return last }
        if spans.count > 1, last.hasSuffix("?"), uncut.range(of: #"^(?:do|did|will|can|have|are) (?:they|we|you)$"#, options: .regularExpression) != nil {
            return spans.suffix(2).joined(separator: " ")
        }
        if uncut.range(of: #"\b(?:is that what|is what) (?:he|she|they|you) (?:s |re |are |is )?(?:saying|suggesting|implying|asking|said|meant)$"#, options: .regularExpression) != nil,
           uncut.split(separator: " ").count >= 8 { return last }
        if uncut.range(of: #"\bif (?:that s|it s|that is|it is) (?:ok|okay|fine|all right) with you\b.+\bi (?:would|will|ll|can|plan|just)\b"#, options: .regularExpression) != nil { return last }
        if last.range(of: #"^(?:[Aa]t|[Ww]ith|[Ff]rom|[Ff]or) \p{Lu}[\p{L}\d-]{2,}(?: \p{Lu}[\p{L}\d-]+)?\?$"#,
                      options: .regularExpression) != nil { return last }
        // Spoken proposals about what to tell someone need the same disclosure
        // checks as "What can we say?". Don't treat the proposal as evidence.
        if uncut.range(of: #"\byou (?:just |should |could |need to |have to )*(?:make it sound like|tell (?:them|him|her|everyone) that)\b"#, options: .regularExpression) != nil {
            return last
        }
        // ASR often places a question mark before the second part of a
        // comparison. Keep both halves as one verbatim span for retrieval.
        if spans.count >= 2, spans[spans.count - 2].hasSuffix("?"), !isChatter(spans[spans.count - 2]),
           !endsWithTag(spans[spans.count - 2]),
           last.range(of: #"^(?:and|or|also|then|secondly|second|plus)\b[, ]+(?:(?:then|also|um|uh|well|sorry|roughly|approximately|exactly)[, ]+)*(?:(?:while|after|before|during|in|on|for|if|unless|assuming|given|once) [^,?]{1,85},\s+)?(?:what|how|which|why|where|when|can|could|does|do|would|who|whether|is|are|will)\b"#,
                      options: [.regularExpression, .caseInsensitive]) != nil,
           let start = bounded.range(of: spans[spans.count - 2], options: .backwards)?.lowerBound {
            last = String(bounded[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // A speaker may add a clarification after the question, or
        // finish with a short check. Do not resurface a self-answered question.
        if let earlier = spans.dropLast().last,
           last.range(of: #"^(?:right|okay|ok|yes|yeah|exactly|thanks|thank you|correct)[.?! ]*$"#, options: [.regularExpression,.caseInsensitive]) != nil {
            last = earlier
        } else if spans.count > 1,
           last.range(of: #"^(?:for (?:example|instance)|specifically|in other words|to clarify|i mean|i['’]m thinking|just (?:wondering|curious)|if that makes sense|does that make sense|right\b|okay\b|yeah\b)"#, options: [.regularExpression,.caseInsensitive]) != nil,
           let earlier = spans.dropLast().last, earlier.hasSuffix("?"), !isChatter(earlier) {
            last = earlier
        }
        // Some long results end in a recap or a polite closing after
        // the request. Only look back inside this utterance, never past a reply.
        if spans.count >= 3, last == spans.last,
           last.range(of: #"^(?:so |and )?(?:that would be|i think that would|a little (?:bit|more)|that['’]s (?:all|what)|that is (?:all|what)|if you (?:could|would))\b"#,
                      options: [.regularExpression,.caseInsensitive]) != nil {
            for previous in spans.dropLast().suffix(4).reversed() {
                let normal = QuestionSpans.normalized(previous)
                if previous.hasSuffix("?") || confirmation.firstMatch(in: normal, range: NSRange(normal.startIndex..., in: normal)) != nil ||
                    (normal.hasPrefix("do you ") || normal.hasPrefix("can you ") || normal.hasPrefix("could you ")) {
                    last = previous
                    break
                }
                if normal.range(of: #"^(?:yes|no|we do|we don|the answer)\b"#, options: .regularExpression) != nil { break }
            }
        }
        // Adjacent standalone questions in a single turn often share the
        // same subject. Avoid folding a permission check into a later question.
        if spans.count >= 2, last == spans.last, last.hasSuffix("?"),
           let first = spans.dropLast().last, first.hasSuffix("?"), !isChatter(first), !endsWithTag(first),
           first.split(separator: " ").count >= 4, !AnswerEvidenceIndex.focus(first).isEmpty,
           first.range(of: #"^(?:can|could|should) we (?:start|continue|proceed|move on|go ahead)"#, options: [.regularExpression, .caseInsensitive]) == nil,
           let start = bounded.range(of: first, options: .backwards)?.lowerBound,
           bounded[start...].count <= 580 {
            last = String(bounded[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let beginning = QuestionSpans.normalized(last)
        // A confirmation can put the subject first and an auxiliary at the
        // very end. Splitting on the last comma would drop the subject.
        if last.hasSuffix("?"), !isChatter(last), beginning.split(separator: " ").count >= 5,
           beginning.range(of: #"\b(?:right|huh|correct|don t you think|isn t it|is that fair|is that correct)$|\b(?:you (?:think|want|need)|your (?:target|goal|timeline|plan))\b.+\b(?:by|before|after|until|on) \w+$"#, options: .regularExpression) != nil,
           !beginning.hasSuffix("you know what i mean"), !last.hasPrefix("“"), !last.hasPrefix("\"") {
            return last
        }
        let hasCondition = condition.firstMatch(in: beginning, range: NSRange(beginning.startIndex..., in: beginning)) != nil
        let hasTopic = last.range(of: #"^(?:(?:so|and|okay|well|um|uh|sorry|right)[, ]+)*(?:when (?:you|we) (?:say|said|mention)|(?:in|on|for|regarding|about|given|with|while|after|before|once|those|these|i[’\x27]m curious about|suppose|imagine|say|assuming|let[’\x27]s say|sticking with|going back to) ).{1,135}?,\s*(?:what|which|how|who|where|why|did|do|does|would|will|can|could|was|were|are|is|has|have)\b"#, options: [.caseInsensitive, .regularExpression]) != nil
        // In volatile recognition the comma can arrive several updates
        // after the time period or introductory phrase.
        let framedRequest = beginning.range(of: #"^(?:(?:last|this|next|previous) (?:week|month|quarter|year|season)|(?:for|on|regarding|about|during) .{3,100}?) (?:how|what|who|where|when|which|why|(?:can|do|did|will|is|was|are|were|could|would) (?:i|they|we|you|it|that|the|those|this|our|your))\b"#, options: .regularExpression) != nil && (last.hasSuffix("?") || AnswerEvidence.parts(last) != nil)
        let nounStart = nounQuestion.firstMatch(in: beginning, range: NSRange(beginning.startIndex..., in: beginning)) != nil
        let multipart = (nounStart || opening.firstMatch(in: beginning, range: NSRange(beginning.startIndex..., in: beginning)) != nil) &&
            AnswerEvidence.parts(last) != nil
        if !hasTopic, !framedRequest, !hasCondition, !multipart, !last.contains("? "),
           last.range(of: #"^(?:and|or|but|also|then)[, ]+(?:(?:um|uh|then|also)[, ]+)*(?:who|what|where|why|when|how|which)\b"#, options: [.regularExpression, .caseInsensitive]) == nil, !last.hasPrefix("“"), !last.hasPrefix("\""),
           let boundary = restart.matches(in: last, range: NSRange(last.startIndex..., in: last)).last,
           let range = Range(boundary.range, in: last) {
            last = String(last[range.upperBound...])
        }
        let normalized = QuestionSpans.normalized(last)
        if !last.hasSuffix("?"), normalized.range(of: #"(?: (?:about|regarding|because|really|just)$|^which (?:doesn t|isn t|wasn t) necessarily |^is the (?:honest )?truth\b|^why (?:they|he|she) can t )"#, options: .regularExpression) != nil { return nil }
        let implicit = confirmation.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)) != nil
        let embedded = indirect.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)) != nil
        let conditional = hasCondition && normalized.range(
            of: #"\b(?:what|who|which|where|how|when|can|could|would|will|should|do|does|is|are|has|have)\b"#,
            options: .regularExpression) != nil
        // A turn boundary can land after the auxiliary ("do" / "you offer …?").
        // Require the recognizer's question mark before accepting that fragment.
        let clipped = normalized.hasPrefix("you ") && last.hasSuffix("?")
        let conversational = last.hasSuffix("?") && normalized.range(
            of: #"\b(?:who|where|what|when|why|how|whom)$|^(?:[a-z]+ ){0,2}(?:do i|do we|would you|should i|should we)\b"#,
            options: .regularExpression) != nil
        guard !isChatter(last),
              normalized.split(separator: " ").count >= 3,
              !last.hasPrefix("“"), !last.hasPrefix("\""),
              conversational || implicit || embedded || clipped || conditional || hasTopic || framedRequest || (nounStart && (multipart || last.hasSuffix("?"))) || opening.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)) != nil
        else { return nil }
        return last
    }

    /// Recover a question split across two adjacent recognizer results. Only for
    /// local retrieval. Leave both verbatim transcript segments intact.
    public static func localQuery(_ question: String, line: Segment, previous: Segment?) -> String {
        guard SpeakerSide.from(source: line.source) == .other else { return question }
        // Look back within this recognition result before considering an
        // older one. latest() intentionally bounds the quote shown in the UI.
        if let start = line.text.range(of: question, options: .backwards)?.lowerBound, start != line.text.startIndex {
            let lead = String(line.text[..<start]).trimmingCharacters(in: .whitespacesAndNewlines)
            if lead.hasSuffix("?"), let first = latest(in: lead), !isChatter(first),
               first.split(separator: " ").count >= 4, first.count + question.count < 595,
               !AnswerEvidenceIndex.focus(first).isEmpty {
                return first + " " + question
            }
        }
        // Apple may finalize between two parts even without an audible
        // break. Keep the antecedent of a short dependent question. A
        // self-correction replaces only the interrupted clause.
        if let previous, SpeakerSide.from(source: previous.source) == .other,
           (0...7).contains(line.timestamp.timeIntervalSince(previous.timestamp)),
           question.count + previous.text.count < 560,
           let previousQuestion = latest(in: previous.text), !isChatter(previousQuestion) {
            let lead = line.text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            let restarts = lead.range(of: #"^(?:sorry|i mean|rather|no[,]? i meant|actually)[, ]+"#, options: .regularExpression) != nil
            let tail = previousQuestion.trimmingCharacters(in: CharacterSet(charactersIn: ".?! "))
            if restarts, let cut = tail.range(of: #"(?:[,?] +| +(?:and|but|also) +)(?:how|what|which|when|where|who)\b[^,?]{0,48}$"#,
                                               options: [.regularExpression,.caseInsensitive]),
               let first = latest(in: String(tail[..<cut.lowerBound]) + "?") {
                return first + " " + question
            }
            if !restarts, tail.range(of: #"(?i)\b(?:and|but|also|then) (?:if|once|when|unless|assuming) [^?]+$"#, options: .regularExpression) != nil,
               question.range(of: #"(?i)^(?:who|what|when|why|where|how|which|can|will|do|does)\b"#, options: .regularExpression) != nil {
                return tail + ", " + question
            }
            if !restarts, question.range(of: #"^(?:how (?:long|much|often|many|soon)|who|where|when|what|which|why)\b.{0,46}\b(?:it|that|they|them|this|those|he|she|there|these|its|their|his|her)\b"#, options: [.regularExpression,.caseInsensitive]) != nil,
               previousQuestion.hasSuffix("?") || previousQuestion.hasSuffix(".") {
                return tail + "? " + question
            }
        }
        if question.range(of: #"^(?:you )?(?:send|share|forward) (?:me |us )?(?:that|it|what you have)\b"#, options: [.regularExpression,.caseInsensitive]) != nil {
            let context = line.text.range(of: question, options: .backwards).map { String(line.text[..<$0.lowerBound]) } ?? ""
            let setup = !context.isEmpty ? QuestionSpans.candidates(in: context).last : previous.flatMap {
                SpeakerSide.from(source: $0.source) == .other && (0...8).contains(line.timestamp.timeIntervalSince($0.timestamp)) ? $0.text : nil
            }
            if let setup, setup.count <= 300 {
                return setup + " " + question
            }
        }
        // A setup can carry the only identifying noun. Carry it into
        // the local query, without altering a quote or a cloud request.
        let nearby: String? = {
            if let start = line.text.range(of: question, options: .backwards)?.lowerBound {
                let context = String(line.text[..<start]).trimmingCharacters(in: .whitespacesAndNewlines)
                if let last = QuestionSpans.candidates(in: context).last { return last }
            }
            guard let previous, SpeakerSide.from(source: previous.source) == .other,
                  (0...8).contains(line.timestamp.timeIntervalSince(previous.timestamp)) else { return nil }
            return previous.text
        }()
        if let setup = nearby, (10...270).contains(setup.count), !setup.hasSuffix("?"),
           !isChatter(setup), question.count + setup.count < 595,
           setup.range(of: #"^(?:(?:so|okay|right|well|and)[, ]+)*(?:say|suppose|imagine|assume|assuming|take|if|given|after|before|once|when we|when you|on the|about the|regarding|for the|let[’']s|going back to|as for|think about|we[’']re looking|i[’']m curious about|sticking with|you mentioned|you said|i[’']m trying|you were talking)\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return setup.trimmingCharacters(in: CharacterSet(charactersIn: "., ")) + ", " + question
        }
        // False starts can end in a question mark when the recognizer
        // commits. Retain the topic for retrieval without changing the quote.
        if let setup = nearby, setup.count < 160, setup.count + question.count < 590,
           setup.range(of: #"(?:,\s*|\s+)(?:do|can|could|will|would|should|did|are) (?:we|you|they|i)\?$"#, options: [.regularExpression,.caseInsensitive]) != nil,
           question.range(of: #"^(?:sorry|actually|wait|what|how|when|where|which|who)\b"#, options: [.regularExpression,.caseInsensitive]) != nil {
            return String(setup.dropLast()) + ", " + question
        }
        if let setup = nearby, !setup.hasSuffix("?"), (10...180).contains(setup.count),
           setup.range(of: #"\b(?:skip|move on|leave out|never mind|forget|change the subject)\b"#, options: [.regularExpression,.caseInsensitive]) == nil,
           !isChatter(setup), setup.count + question.count < 590,
           question.range(of: #"^(?:which|how|what|where|when|can|could|would|are|does|do)\b.{0,70}\b(?:she|he|they|them|her|his)\b"#, options: [.regularExpression,.caseInsensitive]) != nil {
            return setup + " " + question
        }
        if isFollowUp(question) {
            // A short "what would you do?" often follows the scenario in the
            // same recognition result. Never use it as a generic FAQ key.
            if let start = line.text.range(of: question, options: .backwards)?.lowerBound,
               let setup = QuestionSpans.candidates(in: String(line.text[..<start])).last,
               !setup.hasSuffix("?"), (12...300).contains(setup.count) {
                return setup + " " + question
            }
            if let previous, SpeakerSide.from(source: previous.source) == .other,
               (0...6).contains(line.timestamp.timeIntervalSince(previous.timestamp)),
               (12...300).contains(previous.text.count), !previous.text.hasSuffix("?") {
                return previous.text + " " + question
            }
        }
        guard let previous, SpeakerSide.from(source: previous.source) == .other,
              (0...6).contains(line.timestamp.timeIntervalSince(previous.timestamp)),
              question.range(of: #"^(?:and|or|but|also|then|secondly|second|plus)\b[, ]+(?:(?:then|also|um|uh|well|sorry|roughly|approximately|exactly)[, ]+)*(?:(?:while|after|before|during|in|on|for|if|unless|assuming|given|once) [^,?]{1,85},\s+)?(?:what|how|which|why|where|when|can|could|does|do|would|who|whether|is|are|will)\b"#,
                             options: [.regularExpression, .caseInsensitive]) != nil,
              let first = latest(in: previous.text), (first.hasSuffix("?") || first.split(separator: " ").count >= 5),
              first.count + question.count < 440 else { return question }
        return localQuery(first, line: previous, previous: nil) + " " + question
    }

    /// Prefer the caller's question over a short acknowledgment from the microphone.
    public static func target(in session: TranscriptSession, selected: UUID? = nil) -> (Segment, String)? {
        if let selected, let line = session.segment(withID: selected) { return (line, latest(in: line.text) ?? line.text) }
        guard let last = session.segments.last else { return nil }
        for line in session.segments.suffix(5).reversed() where last.timestamp.timeIntervalSince(line.timestamp) <= 45 {
            guard SpeakerSide.from(source: line.source) != .you else { continue }
            if let question = latest(in: line.text) { return (line, question) }
            if let question = session.questions.last(where: { $0.segmentID == line.id && !$0.resolved }) {
                return (line, question.text)
            }
        }
        return (last, latest(in: last.text) ?? last.text)
    }
}

public struct LiveNoteMatch: Equatable {
    public enum Kind { case prepared, related, missing }
    public let kind: Kind
    public let source: MeetingNoteSource
    public fileprivate(set) var excerpt: String? = nil
    public var isLibrary: Bool { source.id.hasPrefix("library-") || isHistorical }
    public var isHistorical: Bool { source.id.hasPrefix("history-") }
    public var label: String {
        switch kind {
        case .prepared: return "Prepared answer"
        case .related: return isHistorical ? "Past research" : "Related notes"
        case .missing: return "Input needed"
        }
    }
}

/// Precompute once per edit/import. A related excerpt is a reading aid, never a confirmed answer.
public struct LiveAnswerIndex {
    private struct Entry {
        let source: MeetingNoteSource
        let prompts: Set<String>
        let keys: [Set<String>]
        let body: Set<String>
        let missing: Bool
        let topics: [Set<String>]
        let quantities: Set<String>
        var meetingSpecific: Bool { !source.id.hasPrefix("library-") || source.id.hasPrefix("library-daily-") }
    }
    private var entries: [Entry] = []
    private var distinctiveSubjects = Set<String>()
    private var vocabulary: LiveSemanticVocabulary?
    public var semanticReady: Bool { vocabulary?.isReady ?? true }
    public var semanticEnabled: Bool { vocabulary?.isEnabled ?? false }
    public init(prep: MeetingPrep, notes: String, library: [LibraryAnswer] = []) {
        for doc in prep.documents {
            for item in doc.items where item.kind != .question {
                guard !item.heading.localizedCaseInsensitiveContains("the conversation so far") else { continue }
                let daily = PrepParser.dailyAnswer(heading: item.heading, text: item.text)
                let heading = item.heading.components(separatedBy: " / ").last ?? ""
                let question = daily?.question ?? (item.kind == .preparedAnswer && heading.contains("?") ? heading : nil)
                let source = MeetingNoteSource(id: item.id.uuidString, title: doc.title, heading: item.heading,
                    text: daily?.body ?? item.text, url: doc.sourceURL, line: item.line)
                add(source, question: question, missing: item.needsInput)
            }
        }
        for note in MeetingNoteSource.notePassages(String(notes.prefix(8000))) {
            add(note, question: note.heading.hasSuffix("?") ? note.heading : nil, missing: false)
        }
        for item in library {
            add(item.source, question: item.questions.first, missing: item.missing,
                aliases: Array(item.questions.dropFirst()))
        }
        let words = entries.reduce(into: Set<String>()) { all, entry in
            for topic in entry.topics { all.formUnion(topic) }
        }
        // A long question can have one precise subject and many qualifiers.
        // Count the primary headings once, independently of the number of aliases.
        var counts: [String: Int] = [:]
        for entry in entries where !entry.meetingSpecific {
            for word in entry.keys.first ?? [] where word.count >= 5 {
                let concept = Self.equivalents[word] ?? word
                if Self.anchors.contains(concept), !Self.contextOnly.contains(concept),
                   !Self.vague.contains(word), !["process", "access", "role", "compare", "direct"].contains(concept) {
                    counts[word, default: 0] += 1
                }
            }
        }
        distinctiveSubjects = Set(counts.compactMap { $0.value == 1 ? $0.key : nil })
        vocabulary = LiveSemanticVocabulary(words: words)
    }

    private mutating func add(_ source: MeetingNoteSource, question: String?, missing: Bool, aliases: [String] = []) {
        let writtenReply = source.id.hasPrefix("library-") && question != nil &&
            QuestionSpans.normalized(source.text) != QuestionSpans.normalized(question ?? "")
        guard !source.text.isEmpty, !source.text.hasSuffix("?") || missing || writtenReply else { return }
        let questions = [question].compactMap { $0 } + aliases
        let keys = questions.map(Self.terms)
        let body = Self.terms(source.text).union(keys.first ?? [])
        let prompts = questions.map(Self.concepts)
        let topics = prompts + [Self.concepts(source.text).union(prompts.first ?? [])]
        entries.append(Entry(source: source, prompts: Set(questions.map(QuestionSpans.normalized)),
                             keys: keys, body: Set(body.map { Self.relatedTerms[$0] ?? $0 }), missing: missing,
                             topics: topics, quantities: Self.numbers(source.text + " " + (question ?? ""))))
    }

    /// Overlap can drop the opening words. A very short caller fragment can
    /// surface a relevant excerpt, but can't trigger a lookup or saved answer.
    public func context(for fragment: String) -> LiveNoteMatch? {
        let words = QuestionSpans.normalized(fragment).split(separator: " ")
        let conditional = words.first == "if"
        guard (2...(conditional ? 18 : 9)).contains(words.count),
              !["i", "we", "my", "our", "they", "he", "she", "it", "that", "this", "thanks", "yes", "no"].contains(words[0]),
              let match = match(fragment), match.kind != .missing else { return nil }
        let query = Self.terms(fragment)
        let body = Self.terms(match.source.text)
        let hits = body.intersection(query)
        let broadHits = Set(body.map { Self.relatedTerms[$0] ?? $0 })
            .intersection(query.map { Self.relatedTerms[$0] ?? $0 })
        guard match.kind == .prepared || (conditional && broadHits.count >= 3) || (hits.count >= 2 && hits.count * 4 >= query.count * 3 &&
            (hits.count >= 3 || hits.contains(where: Self.hasDigit))) else { return nil }
        return LiveNoteMatch(kind: .related, source: match.source, excerpt: match.excerpt)
    }

    public func match(_ question: String) -> LiveNoteMatch? {
        guard !entries.isEmpty, !question.isEmpty else { return nil }
        let query = Self.terms(question)
        let hasParts = AnswerEvidence.parts(question) != nil
        let normalized = QuestionSpans.normalized(question)
        let cause = !hasParts && SpokenAnswers.asksCause(normalized)
        let requirement = hasParts ? nil : PreparedReplies.roleOrBalance(normalized)
        let expanded = Set(query.map { Self.relatedTerms[$0] ?? $0 })
        let quantities = Self.numbers(question)
        let commitment = Self.commitments.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)) != nil
        let concepts = Self.concepts(question)
        let neighbors = concepts.count <= 18 ? concepts.sorted().compactMap { concept -> (String, [String: Double])? in
            guard let terms = vocabulary?.neighbors(of: concept), !terms.isEmpty else { return nil }
            return (concept, terms)
        } : []
        let subjects = query.intersection(distinctiveSubjects)
        var best: (Double, LiveNoteMatch)?
        var tied = false
        for entry in entries {
            let exact = entry.prompts.contains(normalized)
            if !exact, !entry.missing, !PreparedReplies.supports(requirement, in: entry.source.text) { continue }
            if cause && !exact && !entry.missing && !entry.prompts.contains(where: SpokenAnswers.asksCause)
                && !SpokenAnswers.explains(entry.source.text) { continue }
            // Unverified guarantees are not answered by a similar noun such as
            // a loan guarantee. Keep an explicit missing-input route available.
            if commitment && !exact && !entry.missing { continue }
            // A head-to-head question needs evidence about a comparison.
            // A passage that merely mentions testing the software is insufficient.
            if concepts.contains("headtohead") && !exact && !entry.missing &&
                !entry.topics.contains(where: { !$0.isDisjoint(with: ["headtohead", "compare", "controlled"]) }) { continue }
            if !exact && !entry.missing && !quantities.isSubset(of: entry.quantities) { continue }
            var close = 0.0, overlap = 0
            var subject = false
            for key in entry.keys {
                let hits = key.intersection(query)
                overlap = max(overlap, hits.count)
                if hits.count >= 2 && hits.count * 4 >= max(query.count, key.count) * 3,
                   query.intersection(Self.polarity) == key.intersection(Self.polarity),
                   query.filter(Self.hasDigit) == key.filter(Self.hasDigit) {
                    close = max(close, Double(hits.count) / Double(query.union(key).count))
                }
                if hits.count == 1 && query.count <= 3 && key.count <= 2 && !entry.source.id.hasPrefix("library-"),
                   (query.count <= 2 || key.count == 1),
                   hits.contains(where: { $0.count >= 4 && (!Self.vague.contains($0) || $0 == "team") }) { subject = true }
            }
            let score: Double
            let kind: LiveNoteMatch.Kind
            let local = entry.meetingSpecific ? 0.08 : 0.0
            if exact || (close > 0 && !hasParts) {
                kind = entry.missing ? .missing : .prepared
                score = (exact ? 4 : 2 + close) + local
            } else {

                // Score each historic question separately. Combining all its aliases
                // would manufacture a match that no individual question supports.
                // Broader file and review terminology is useful for finding a passage,
                // but never upgrades a paraphrase to an approved answer.
                let hits = max(overlap, entry.body.intersection(expanded).count)
                let lexical = (hits >= 2 && hits * 2 >= query.count &&
                    (entry.body.intersection(expanded).subtracting(Self.vague).count >= 2 || overlap >= 2)) || subject
                let semantic = Self.semanticScore(concepts, neighbors: neighbors, in: entry.topics)
                // Re-evaluate the full transcript. Retain support for a unique
                // heading only as a related passage. A later guarantee, changed
                // quantity or speech correction must still invalidate it.
                let subjectOnly = !entry.meetingSpecific && !entry.missing && subjects.count == 1 &&
                    query.count <= 12 && entry.keys.first?.isDisjoint(with: subjects) == false
                let held = entry.missing && (entry.topics.first?.intersection(concepts).count ?? 0) >= 2
                guard lexical || semantic > 0 || subjectOnly || held else { continue }
                if entry.missing && overlap < 2 && entry.body.intersection(expanded).count < 2 && semantic == 0 && !held { continue }
                kind = entry.missing ? .missing : .related
                let weight = entry.keys.isEmpty ? 0.0 : 0.15
                let raw = lexical ? Double(hits) / Double(query.count) + 0.09 * Double(min(4, overlap)) + (subject ? 0.18 : 0) : 0
                // An objection answered in the selected brief is more useful
                // than a generic table row that happens to use similar words.
                let focus = entry.source.id.hasPrefix("library-daily-") && entry.source.heading.contains("?")
                    && !entry.source.heading.contains(" / ") && entry.topics.first?.isDisjoint(with: concepts) == false ? 0.23 : 0.0
                score = max(raw, semantic, held ? 0.65 : subjectOnly ? 0.35 : 0) + local + weight + focus + (entry.missing ? 0.10 : 0)
            }
            if let best, best.0 >= score {
                if best.0 == score && best.1.source.text != entry.source.text { tied = true }
                continue
            }
            best = (score, LiveNoteMatch(kind: kind, source: entry.source))
            tied = false
        }
        guard !tied, var result = best?.1 else { return nil }
        // Lead with a verbatim passage. Preserve the original for expanding, copying and citation.
        if result.kind == .related && result.source.text.count > 320 {
            let passage = result.source.text
            var sentences = [String]()
            passage.enumerateSubstrings(in: passage.startIndex..<passage.endIndex, options: .bySentences) { text, _, _, _ in
                if let text { sentences.append(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
            var winning = 0
            var index = 0
            for (i, sentence) in sentences.enumerated() {
                let hits = Self.terms(sentence).intersection(query).count + Self.concepts(sentence).intersection(concepts).count
                if hits > winning { winning = hits; index = i }
            }
            if winning > 0 && sentences.count > 1 {
                var excerpt = sentences[index]
                if index > 0 && (excerpt.contains(where: \.isNumber) || excerpt.lowercased().hasPrefix("that ")) {
                    excerpt = sentences[index - 1] + " " + excerpt
                }
                if index + 1 < sentences.count && (excerpt.count + sentences[index + 1].count < 240 ||
                    sentences[index + 1].range(of: #"^(?:but|however|except|only|we (?:do not|don't|haven't|cannot)|this (?:is|does)|that (?:is|does))\b"#, options: [.regularExpression, .caseInsensitive]) != nil) {
                    excerpt += " " + sentences[index + 1]
                }
                if excerpt != result.source.text { result.excerpt = excerpt }
            }
        }
        return result
    }

    /// Never manufacture a prepared answer from embedding similarity. Each
    /// concept can support at most one query term within an individual passage.
    private static func semanticScore(_ query: Set<String>, neighbors: [(String, [String: Double])],
                                      in topics: [Set<String>]) -> Double {
        guard !query.isEmpty, query.count <= 18 else { return 0 }
        var best = 0.0
        for (i, topic) in topics.enumerated() where !topic.isEmpty {
            let prompt = i < topics.count - 1
            var shared = topic.intersection(query)
            var strength = Double(shared.count)
            for (token, alternatives) in neighbors where !shared.contains(token) {
                if let (neighbor, similarity) = alternatives.filter({ topic.contains($0.key) && !shared.contains($0.key) })
                    .max(by: { $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value }) {
                    shared.insert(neighbor)
                    strength += similarity
                }
            }
            let single = i == 0 && prompt && shared.count == 1 && query.count <= 3 &&
                (!shared.contains("team") || query.count == 1) &&
                shared.contains(where: { (anchors.contains($0) || hasDigit($0) || (query.count == 1 && topic.count == 1)) && query.contains($0) })
            let direct = shared.intersection(query)
            if query.isSuperset(of: ["direct", "compare"]) && !topic.isSuperset(of: ["direct", "compare"]) { continue }
            // Generic nouns can identify the setting without naming the requested capability.
            if (!prompt || query.count > 3) && direct.count == 2 && direct.isSubset(of: contextOnly) { continue }
            guard single || (shared.count >= 2 && strength >= max(1.45, Double(query.count) * 0.40) &&
                (direct.count >= 2 || shared.count >= 3 || (!direct.intersection(anchors).isEmpty && query.count == 2))) else { continue }
            let coverage = strength / Double(query.count)
            let focus = strength / Double(max(1, topic.count))
            let comparison = query.contains("headtohead") && topic.contains("headtohead") ? 0.30 : 0.0
            let bonus = comparison + min(0.4, Double(direct.intersection(anchors).count) * 0.20)
                + (prompt && i == 0 ? 0.18 : 0)
            best = max(best, 0.8 * coverage + 0.30 * focus + (prompt ? 0.15 : 0) + bonus)
        }
        return best
    }

    // Preserve these distinctions in direct answers. Normalize spoken variants
    // and domain equivalents only for searching related material.
    private static let contextOnly: Set<String> = ["team", "system", "company", "time", "customer", "product", "work",
                                                   "host", "software", "file", "agreement"]
    private static let commonAnchors: Set<String> = [
        "revenue", "aws", "azure", "baseline", "size", "test",
        "commercial", "team", "financial", "attachment", "process", "instruction", "metric",
        "headtohead", "accuracy", "role", "goal", "upgrade", "stakeholder",
        "proprietary", "duplicate", "hallucination", "conflict", "hire", "access", "compare", "direct"
    ]
    private static let anchors = commonAnchors
    private static let equivalents: [String: String] = {
        let groups = [
            "integration integrate integrating implementation", "storage registry", "connector connectors api apis",
            "progress advanced progressed",
            "cost charge charges costs fees fee pay", "price pricing", "forecast projection projections",
            "client clients", "purchase buy bought buying purchased",
            "host deployment deploy deployed hosting",
            "share circulate distribute forward", "materials slides deck", "sell selling sale",
            "goal goals objective objectives outcome achieve", "terms conditions", "company firm firms companies",
            "stakeholder stakeholders nontechnical",
        ]
        let shared = [
            "hire hiring recruit recruiting employ", "better stronger improved improving",
            "follow trace inspectable", "compare compared comparison benchmarked evaluating",
            "proprietary homegrown inhouse custom", "external licensed outsource outsourced",
            "component components parts pieces", "build create develop developing developed write wrote rebuild",
            "technical engineering developer developers", "model models llm llms",
            "system platform software code technology", "commercial commercially commercialized paid paying", "decision decisions call",
            "responsibility responsibilities handle handles own owns", "change changes update updates revoke revoked revokes removed remove lose loses",
            "team staff teammates members colleagues personnel contributors people", "mislead misled misleading", "speed fast quickly",
            "review check inspect verify validate rechecked checked", "access permission permissions authorization",
            "finding conclusion result results findings conclusions flag", "evidence proof citation citations sources source link links",
            "file pdf spreadsheet", "version revision replace replacing replaced superseded swap swapped",
            "approval approved approve verdict", "attachment attachments", "duplicate duplicates duplicated deduplication twice",
            "import upload ingest ingestion pull imported uploaded uploads send sent", "agreement contract contracts agreements",
            "size scale volume largest biggest throughput large big", "test testing tested experiment benchmark study trial score scoring",
            "accuracy precision recall", "baseline baselines control", "instruction instructions prompt prompts prompting guides",
            "revenue revenues sales income", "customer customers client clients", "financial financials finances",
            "timeline timing schedule duration date",
            "risk risks", "conflict disagreement disagreements", "role job position", "launch ship shipping shipped release",
            "metric metrics measurement measurements", "hallucination hallucinations hallucinate",
            "prioritize priority rank choose select priorities", "partner partnerships partners collaborate",
            "monitor detect track", "upgrade switching switch newer"
        ]
        var map = [String: String]()
        for group in shared + groups {
            let terms = group.split(separator: " ").map(String.init)
            for term in terms { map[term] = terms[0] }
        }
        return map
    }()
    private static let filler = Set("""
        those these one two might really some such thing things doing any all use used someone need person over much more
        example describe give know particular suppose own work way something business many able same mean let ever kind
        kinds looking first last based re ve ll d t got going basically versus another once after fit take takes out
        directly trying even already possible off see yet generate every instead between specifically long drawn against
        anyone should into along across ourselves however ran set taken rather than only still alone coming side
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    static func concepts(_ text: String) -> Set<String> {
        let normalized = PersonalVocabulary.current.rewrite(QuestionSpans.normalized(text))
            .replacingOccurrences(of: "in house", with: "inhouse")
            .replacingOccurrences(of: "from scratch", with: "proprietary")
            .replacingOccurrences(of: "third party", with: "external")
            .replacingOccurrences(of: "3rd party", with: "external")
            .replacingOccurrences(of: "off the shelf", with: "external")
            .replacingOccurrences(of: "artificial intelligence", with: "ai")
            .replacingOccurrences(of: "making up facts", with: "hallucination")
            .replacingOccurrences(of: "language model", with: "model")
            .replacingOccurrences(of: "how long", with: "duration")
            .replacingOccurrences(of: "non technical", with: "nontechnical")
            .replacingOccurrences(of: "day to day", with: "daily")
            .replacingOccurrences(of: "sign off", with: "approve")
            .replacingOccurrences(of: "sales team", with: "team")
            .replacingOccurrences(of: "business users", with: "stakeholder")
            .replacingOccurrences(of: "up and running", with: "implementation")
            .replacingOccurrences(of: "go live", with: "launch")
            .replacingOccurrences(of: "head to head", with: "headtohead")
            .replacingOccurrences(of: "benchmarking", with: "comparison")
            .replacingOccurrences(of: "benchmarked", with: "direct comparison")
        var result = Set(terms(normalized).compactMap { filler.contains($0) ? nil : numberWords[$0] ?? equivalents[$0] ?? $0 })
        if result.contains("timeline") && !result.isDisjoint(with: ["integration", "launch"]) {
            result.subtract(["put", "inside", "product"])
        }
        if result.contains("controlled") && !result.isDisjoint(with: ["test", "compare", "finding", "accuracy"]) {
            result.insert("headtohead")
        }
        if result.contains("headtohead") { result.insert("compare") }
        return result
    }
    private static let commitments = try! NSRegularExpression(pattern:
        #"\b(?:promise|guarantee|commit)\s+(?:to|that|a|our|this|these|any|the|no|your)|\b(?:you|we|they|it)\s+(?:guarantee|promise|commit)\b|\bguaranteed\b"#)
    private static let numberWords = ["one":"1", "two":"2", "three":"3", "four":"4", "five":"5", "six":"6",
                                      "seven":"7", "eight":"8", "nine":"9", "ten":"10", "eleven":"11", "twelve":"12"]
    private static let numeric = try! NSRegularExpression(pattern:
        #"(?<![\p{L}\p{N}])(?:[$€£]?\d+(?:,\d{3})*(?:\.\d+)?|three|four|five|six|seven|eight|nine|ten|eleven|twelve)(?:%|\s+percent\b)?(?![\p{L}\p{N}])"#)
    static func numbers(_ text: String) -> Set<String> {
        // Keep dollar amounts, decimal parts and percentages distinct from headcounts.
        let lower = text.lowercased()
        return Set(numeric.matches(in: lower, range: NSRange(lower.startIndex..., in: lower)).compactMap {
            guard let range = Range($0.range, in: lower) else { return nil }
            let raw = String(lower[range]).replacingOccurrences(of: ",", with: "").replacingOccurrences(of: " percent", with: "%")
            if raw.hasSuffix("%") {
                let value = String(raw.dropLast())
                return (numberWords[value] ?? value) + "%"
            }
            return numberWords[raw] ?? raw
        })
    }

    private static func hasDigit(_ term: String) -> Bool { term.contains(where: \.isNumber) }
    private static let polarity: Set<String> = ["not", "never", "shouldn", "wouldn", "couldn", "without", "no", "don", "doesn", "cannot", "isn", "aren", "didn", "won", "t"]
    private static let vague: Set<String> = ["work", "make", "talking", "company", "product", "doing", "people", "think", "more", "need", "take", "long", "use", "time", "team", "software"]
    private static let stop = Set("a an and are as at about around be but by can could did do does for from had has have how i if in is it like me of on or our please s so that the their there they this to us was we what when where which who why will with would you your tell show walk through explain actually sorry wait before next give get gets back want today okay well um uh happens happen talking someone".split(separator: " ").map(String.init))
    private static let relatedTerms = ["trace":"follow", "checked":"review", "checking":"review",
                                       "replaced":"version", "replacement":"version",
                                       "charge":"cost", "charges":"cost", "costs":"cost",
                                       "contract":"file", "agreement":"file", "contracts":"file",
                                       "rechecked":"review", "reviewed":"review", "recheck":"review"]
    private static let aliases = ["1st":"first", "2nd":"second", "3rd":"third", "4th":"fourth", "5th":"fifth",
                                  "gigabyte":"gb", "gigabytes":"gb", "megabyte":"mb", "megabytes":"mb",
                                  "terabyte":"tb", "terabytes":"tb", "built":"build", "building":"build", "tools":"tool", "reviewers":"reviewer",
                                  "using":"use", "uses":"use", "uploads":"upload",
                                  "uploaded":"upload", "records":"record", "teams":"team",
                                  "files":"file", "document":"file", "documents":"file", "original":"underlying",
                                  "revision":"version", "revised":"version", "updated":"version", "versions":"version",
                                  "engineer":"engineering", "engineers":"engineering", "evaluate":"compare",
                                  "comparison":"compare", "comparing":"compare", "reviews":"review", "reviewed":"review",
                                  "pricing":"price", "joining":"join", "joined":"join", "assignments":"assignment"]
    private static func terms(_ text: String) -> Set<String> {
        let words = PersonalVocabulary.current.rewrite(QuestionSpans.normalized(text)).split(separator: " ").map(String.init)
        return Set(words.compactMap { stop.contains($0) ? nil : aliases[$0] ?? $0 })
    }
}

/// Temporary, caller-only recognition state. Measure the gap to the start
/// of the next partial, not its final punctuation several seconds later.
public struct LiveQuestionTurn {
    private var prior: (text: String, end: Date)?
    private var began: Date?
    private var preview: String?
    private var callerContinuing = false
    private var yielded = false
    private var waitingForContinuation: (text: String, end: Date)?
    private var splitOpener: String?
    private var previewEnd: Date?
    // An interim may be replaced before a final ever arrives. Keep it
    // separate from committed history and use it only for local retrieval.
    private var interrupted: (text: String, end: Date, acknowledged: Bool)?

    // Dictation can put a sentence boundary after a quantity word. Only
    // repair a nearby fragment of an existing question for local search.
    public mutating func captureOpener(_ text: String, at now: Date) -> Bool {
        guard let prior, let began, (0...1.15).contains(began.timeIntervalSince(prior.end)),
              (0...2).contains(now.timeIntervalSince(began)), text.count < 24,
              splitOpener == nil else { return false }
        let words = QuestionSpans.normalized(text)
        guard ["how many","how much","and how many","and how much"].contains(words) else { return false }
        splitOpener = words
        self.prior = (prior.text, now)
        self.began = nil
        preview = nil
        previewEnd = nil
        interrupted = nil
        callerContinuing = false
        return true
    }

    public func searchText(_ raw: String, at now: Date) -> String {
        guard let splitOpener, let prior, let began, (0...1.15).contains(began.timeIntervalSince(prior.end)),
              (0...10).contains(now.timeIntervalSince(began)), raw.count < 400,
              raw.range(of: #"(?i)^(?!and\b|but\b|how\b|what\b|who\b|why\b|where\b|when\b|actually\b|sorry\b|i\b|we\b|you\b|they\b|no\b)(?:[\p{L}-]+ ){1,3}(?:are|were|will|did|do|have|had|remains?|cost|is|was)\b"#, options: .regularExpression) != nil
        else { return raw }
        return splitOpener + " " + raw
    }

    // Both recognizers can publish in the opposite order from the
    // speakers. A listener starting to take the floor can overlap a
    // caller who has already resumed. These phrases only count in that
    // overlap, and only if the entire utterance contains no answer.
    private static let overlappingInterjection = try! NSRegularExpression(pattern:
        #"^(?:(?:oh|ah|uh|um|okay|ok|yeah|right|wait|sorry|please) ){0,3}(?:"# +
        #"(?:could|can|would) you (?:please )?(?:repeat (?:that|it)|say that again|finish (?:that|your thought))|"# +
        #"(?:let me|i can|i ll) (?:take (?:that|this|it)|start (?:there|with (?:that|this))|answer (?:that|this)|wait)|"# +
        #"i (?:jumped in|interrupted(?: you)?|cut you off|thought you were (?:finished|done))|"# +
        #"(?:can|could|may) i (?:jump in|interrupt|cut in)(?: for a moment)?|(?:let me|let s) (?:see|think)|"# +
        #"you (?:go first|were saying)|pardon me|hold that thought)(?: please)?$"#)

    // An acknowledgment arriving after the next clause is underway
    // should not erase the first clause. A qualifier is a real reply.
    private static let listening = try! NSRegularExpression(pattern:
        #"^(?:(?:oh|ah|yeah|okay|ok|well|right) ){0,2}(?:(?:that s|that is|sounds) (?:right|correct|good|fair)|i (?:ll|can) (?:find (?:that|it)|(?:pull|look) (?:that|it) up)|i (?:see|remember|understand) now|i m (?:following|listening))$"#)
    private static let clarification = try! NSRegularExpression(pattern:
        #"^(?:(?:oh|sorry|wait|okay|um|uh) ){0,2}(?:(?:(?:do|did) )?you mean (?:right now|now|at the moment)|let me (?:think (?:back|it through|for a moment)|remember|recall))$"#)

    public init() {}

    public mutating func begin(at now: Date, interim: String? = nil) {
        // During overlap the recognizer can jump from a complete question
        // straight to a single new question word. Require an immediate
        // restart, a different opener, and later evidence of both speakers.
        if let previewEnd, (0...0.5).contains(now.timeIntervalSince(previewEnd)),
           let interim, ["what","which","how","where","when","who","whose","why"].contains(interim.lowercased()),
           let preview, preview.hasSuffix("?"), !AnswerEvidence.unsafe(preview),
           !preview.lowercased().hasPrefix(interim.lowercased() + " "),
           LiveQuestions.canFinishAfterPause(preview), let first = LiveQuestions.latest(in: preview) {
            interrupted = (first, previewEnd, false)
            prior = nil
            self.preview = nil
            began = now
            callerContinuing = false
        }
        previewEnd = interim?.hasSuffix("?") == true ? now : nil
        if began == nil { began = now }
        if let end = prior?.end ?? interrupted?.end, let began, (0...1.15).contains(began.timeIntervalSince(end)),
           let interim, interim.split(separator:" ",maxSplits:2).count >= 3 {
            callerContinuing = true
        }
        // A complete interim can arrive just before the 16 ms display
        // debounce is cancelled by a final. Keep it for the same segment.
        if let interim, interim.count <= 600, interim.hasSuffix("?") {
            preview = preview.flatMap { restoringPrefix(of: $0, before: interim) } ?? interim
        }
    }

    public mutating func microphone(_ text: String) {
        // A short echo can include the subject ("the schedule, right").
        // Never treat a spoken number, refusal or actual answer as an echo.
        let q = QuestionSpans.normalized(text)
        waitingForContinuation = nil
        if callerContinuing { interrupted?.acknowledged = true }
        if LiveQuestions.isBriefAcknowledgment(text) {
            yielded = prior != nil
            return
        }
        yielded = false
        // Audio queues can commit the listener between the first and second
        // words of the next clause. Its onset establishes overlap. Waiting
        // for three words here would discard a verified, already-final fact.
        if let end = prior?.end ?? interrupted?.end, let began,
           (0...1.15).contains(began.timeIntervalSince(end)), q.count <= 48,
           Self.clarification.firstMatch(in: q, range: NSRange(q.startIndex..., in: q)) != nil {
            interrupted?.acknowledged = true
            return
        }
        if let end = prior?.end ?? interrupted?.end, let began, (0...1.15).contains(began.timeIntervalSince(end)),
           q.count <= 60, Self.overlappingInterjection.firstMatch(in: q, range: NSRange(q.startIndex..., in: q)) != nil { return }
        // Mic recognition can commit a filler after the next caller phrase
        // has started. Only ignore fragments made entirely of filler sounds.
        if callerContinuing, !text.contains("?"), q.count <= 55,
           Self.listening.firstMatch(in: q, range: NSRange(q.startIndex..., in: q)) != nil { return }
        if callerContinuing, !text.contains("?"),
           q.range(of: #"^(?:(?:and |so )?(?:then )?|[mn] ?[mn] )(?:h[au]n|hm+|uh+|um+|huh)$"#, options:.regularExpression) != nil { return }
        // A listener can ask for a moment while the caller's next
        // clause is already in progress. Accept only the entire aside.
        // A malformed joined ordinal can be dictation for "one second".
        if callerContinuing, !text.contains("?"), q.count <= 45,
           q.range(of: #"^(?:(?:oh|right|yes|okay|sorry|wait) ){0,2}(?:let me (?:take a look|look (?:that|it) up|have a look)|i (?:remember|recognize|recall) (?:that|it)|(?:wait|sorry|give me|hold on|hang on) 12nd)$"#,
                   options: .regularExpression) != nil { return }
        // Only allow a phonetic "right" after a literal echo of the
        // caller's subject. Never ignore a free-standing instruction.
        let echo = q.split(separator: " ")
        if let prior, !text.contains("?"), echo.last == "write", (3...4).contains(echo.count),
           ["for","the","in","on"].contains(echo[0]), LiveAnswerIndex.numbers(q).isEmpty,
           echo.dropFirst().dropLast().allSatisfy({ $0.count >= 3 && $0 != "one" && $0 != "two" }),
           (" " + QuestionSpans.normalized(prior.text) + " ").contains(" " + echo.dropFirst().dropLast().joined(separator: " ") + " ") { return }
        // "Right, the permit" can be an echo. "Right, it expired"
        // and "Yes, after approval" are actual replies.
        if !text.contains("?"), echo.count == 3,
           q.range(of: #"^(?:(?:right|yes|yeah|okay|yep|sure) the \p{L}+|the \p{L}+ (?:right|yes|yeah|okay|yep|sure))$"#,
                   options: .regularExpression) != nil, LiveAnswerIndex.numbers(text).isEmpty { return }
        // A short interjection can be committed before any partial for the
        // caller's next clause. Hold it separately: only an immediate explicit
        // continuation can recover the previous question.
        if began == nil, q.count <= 60,
           (Self.overlappingInterjection.firstMatch(in: q, range: NSRange(q.startIndex..., in: q)) != nil ||
            q.range(of: #"^(?:(?:wait|sorry|okay|oh) )?let me (?:interrupt|jump in|cut in)$"#, options: .regularExpression) != nil) {
            waitingForContinuation = prior
        }
        prior = nil
        splitOpener = nil
        interrupted = nil
        previewEnd = nil
    }

    // A recognizer can commit just the last clause of a multi-part
    // preview. Reattach the earlier requests only when the new fragment
    // matches the beginning of the old tail, within this recognition
    // segment. Use the NEW wording for the tail, including any corrections.
    private func restoringPrefix(of preview: String, before current: String) -> String? {
        guard current.count < 600, preview.count < 600 else { return nil }
        let connector = current.range(of: #"(?i)^(?:(?:and|but|also|then|plus)[, ]+)+"#, options: .regularExpression)
        let possibleTail = preview.hasSuffix("?") && current.hasSuffix("?") && current.count < preview.count
        guard connector != nil || possibleTail, !AnswerEvidence.unsafe(current),
              !AnswerEvidence.unsafe(preview), let parts = AnswerEvidence.parts(preview), let tail = parts.last else { return nil }
        // The caller's entire question can be followed by an interim
        // containing only its exact last clause, even without an "and".
        if possibleTail, tail.split(separator: " ").count >= 4,
           QuestionSpans.normalized(current) == QuestionSpans.normalized(tail) { return preview }
        guard let connector else { return nil }
        let trimmed = String(current[connector.upperBound...])
        let words = QuestionSpans.normalized(trimmed).split(separator:" ")
        let earlier = QuestionSpans.normalized(tail).split(separator:" ")
        guard words.count >= 4, earlier.count >= 4, words.prefix(4).elementsEqual(earlier.prefix(4)),
              abs(words.count - earlier.count) <= 4,
              Set(earlier).intersection(words).count >= min(6,words.count),
              !words.contains("instead"), !words.contains("correction") else { return nil }
        let joined = (Array(parts.dropLast()) + [trimmed]).joined(separator:"? ")
        return joined.count <= 600 ? joined : nil
    }

    public mutating func query(_ current: String, at now: Date, final: Bool, utterance: String? = nil) -> String {
        defer {
            if final {
                began = nil; preview = nil; callerContinuing = false; splitOpener = nil; yielded = false
                previewEnd = nil; interrupted = nil; waitingForContinuation = nil
            }
        }
        // latest(in:) can trim a topic switch before handing us the span.
        if let utterance, utterance.range(of: #"(?i)^(?:and |but |so )?(?:new question|separately|different (?:question|topic)|switching gears|changing topics|on another note)\b"#, options: .regularExpression) != nil {
            prior = final ? (current, now) : nil
            interrupted = nil
            preview = nil
            return current
        }
        var previous = prior
        var piece = current
        // The recognizer can finalize the false start as its own question.
        // Replace only a repeated request in the same live turn. An unrelated
        // correction or a substantive mic reply must start from scratch.
        if let utterance, let restart = utterance.range(of: #"(?i)^(?:sorry|i mean|rather|no[,]? i meant|actually)\b[, ]*"#, options: .regularExpression) {
            let replacement = String(utterance[restart.upperBound...])
            if let previous, let began, (0...1.8).contains(began.timeIntervalSince(previous.end)),
               (0...15).contains(now.timeIntervalSince(began)), previous.text.count + replacement.count < 590,
               let parts = AnswerEvidence.parts(previous.text), let last = parts.last,
               let opener = replacement.range(of: #"(?i)^(?:how (?:many|much|long|often|soon)|what|which|who|whose|where|when|why)\b"#, options: .regularExpression),
               (QuestionSpans.normalized(last) + " ").hasPrefix(QuestionSpans.normalized(String(replacement[opener])) + " "),
               !AnswerEvidence.unsafe(replacement) {
                piece = (Array(parts.dropLast()) + [replacement]).joined(separator: "? ")
            }
            if final { prior = (piece, now) }
            return piece
        }
        if let preview, LiveQuestions.preservesMoreOfQuestion(preview, than: utterance ?? current) {
            piece = preview
        } else if let preview, let restored = restoringPrefix(of: preview, before: current) {
            piece = restored
        }
        if !final { preview = piece }
        let normalized = QuestionSpans.normalized(piece)
        let continuation = normalized.range(of: #"^(?:and|or|but|also|then|plus|secondly|finally)\b"#, options: .regularExpression) != nil
        if let interrupted, interrupted.acknowledged {
            if continuation || AnswerEvidence.parts(piece) != nil {
                previous = (interrupted.text, interrupted.end)
            } else if !final, !piece.hasSuffix("?"), (0...1.15).contains(now.timeIntervalSince(interrupted.end)) {
                // Avoid erasing the supported answer while a few words
                // are still arriving. A standalone final remains separate.
                return interrupted.text
            }
        }
        let resumed = continuation ? waitingForContinuation : nil
        if previous == nil { previous = resumed }
        var result = piece
        // Final-only continuations still obey the same onset and length bounds.
        let onset = began ?? (final && (yielded || resumed != nil) ? now : nil)
        // Retain a spoken scope such as "and in the mobile client, what ...".
        // The clause splitter must still confirm two independent requests.
        let scopedFollowUp = continuation && piece.range(
            of: #"(?i)^(?:and|also|then|plus) (?:in|on|for|about|regarding) [^,?]{1,85},\s+(?:what|when|where|which|how|who|why)\b"#,
            options: .regularExpression) != nil
        if let previous, let began = onset, (0...1.8).contains(began.timeIntervalSince(previous.end)),
           (0...15).contains(now.timeIntervalSince(began)), previous.text.count + piece.count < 590,
           !normalized.hasPrefix(QuestionSpans.normalized(previous.text)),
           scopedFollowUp || normalized.range(of: #"^(?:(?:and|or|but|also|then|plus|secondly|finally) )?(?:how|what|where|when|why|who|which|whose|is|are|can|could|would|will|does|did|do|should|have|has|if|once)\b"#, options: .regularExpression) != nil,
           normalized.range(of: #"^(?:and |but )?(?:actually|no|i mean|sorry|instead|new question|separately|changing topics|what about something else)\b"#, options: .regularExpression) == nil,
           continuation || began.timeIntervalSince(previous.end) <= 1.15 {
            let head = previous.text.trimmingCharacters(in: CharacterSet(charactersIn: ".,?! "))
            let combined = head + "? " + piece
            if AnswerEvidence.parts(combined) != nil { result = combined }
            else if continuation && !final { result = previous.text }
        }
        if final { prior = (result, now) }
        return result
    }
}
