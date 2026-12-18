import Foundation

/// What the notes editor styles. Ranges are UTF-16 (`NSRange`), as the text view counts them.
/// Notes stay plain Markdown text; styling is display only.
public enum MarkdownStyle: Equatable {
    case heading(Int)
    /// A list or to-do line; `prefixLength` covers the indent, marker and box, for hanging indents.
    case listLine(prefixLength: Int)
    case quoteLine(prefixLength: Int)
    case codeBlock
    case table
    case rule
    case bold, italic, boldItalic, strikethrough, inlineCode
    case link(String)
    /// Markdown punctuation such as `#`, `**` or `](url)`, shown faintly.
    case syntax
    case listMarker
    /// The `[ ]` or `[x]` box of a to-do.
    case task(checked: Bool)
    case doneTask
}

public struct MarkdownSpan: Equatable {
    public let range: NSRange
    public let style: MarkdownStyle
    public init(_ range: NSRange, _ style: MarkdownStyle) {
        self.range = range
        self.style = style
    }
}

/// The formatting bar's commands.
public enum MarkdownCommand: CaseIterable {
    case heading1, heading2, heading3
    case bold, italic, strikethrough, inlineCode, link
    case bulletList, numberedList, taskList, quote, codeBlock, divider
}

/// One replacement: put `replacement` at `range`, then select `selection` (in the new text).
public struct MarkdownEdit: Equatable {
    public let range: NSRange
    public let replacement: String
    public let selection: NSRange
    public init(range: NSRange, replacement: String, selection: NSRange) {
        self.range = range
        self.replacement = replacement
        self.selection = selection
    }
}

/// What Return does on the current line.
public enum MarkdownReturn: Equatable {
    case plain
    /// Start the next line with this list or quote prefix.
    case continueList(String)
    /// The item is empty: clear the line and leave the list.
    case endList
}

public enum MarkdownNotes {
    // MARK: Styling

    public static func spans(in text: String) -> [MarkdownSpan] {
        let ns = text as NSString
        var spans: [MarkdownSpan] = []
        var fence: String?
        var location = 0
        while location < ns.length {
            var end = 0, contentsEnd = 0
            ns.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            let line = ns.substring(with: NSRange(location: location, length: contentsEnd - location))
            spans += lineSpans(line, offset: location, fence: &fence)
            location = end
        }
        return spans
    }

    private static func lineSpans(_ line: String, offset: Int, fence: inout String?) -> [MarkdownSpan] {
        let ns = line as NSString
        let whole = NSRange(location: 0, length: ns.length)
        var spans: [MarkdownSpan] = []
        func add(_ range: NSRange, _ style: MarkdownStyle) {
            spans.append(MarkdownSpan(NSRange(location: range.location + offset, length: range.length), style))
        }
        if let open = fence {
            add(whole, .codeBlock)
            if line.trimmingCharacters(in: .whitespaces).hasPrefix(open) { add(whole, .syntax); fence = nil }
            return spans
        }
        if let m = Pattern.fence.firstMatch(in: line, range: whole) {
            fence = ns.substring(with: m.range(at: 1))
            add(whole, .codeBlock); add(whole, .syntax)
            return spans
        }
        if let m = Pattern.heading.firstMatch(in: line, range: whole) {
            add(whole, .heading(m.range(at: 1).length)); add(m.range, .syntax)
            inline(ns, from: m.range.upperBound, add)
            return spans
        }
        if Pattern.rule.firstMatch(in: line, range: whole) != nil {
            add(whole, .rule)
            return spans
        }
        if let m = Pattern.quote.firstMatch(in: line, range: whole) {
            add(whole, .quoteLine(prefixLength: m.range.length)); add(m.range, .syntax)
            inline(ns, from: m.range.upperBound, add)
            return spans
        }
        if let m = Pattern.task.firstMatch(in: line, range: whole) {
            let box = m.range(at: 4)
            let checked = ns.substring(with: box).lowercased() == "[x]"
            add(whole, .listLine(prefixLength: m.range.length)); add(m.range(at: 2), .listMarker)
            add(box, .task(checked: checked))
            if checked { add(NSRange(location: m.range.upperBound, length: ns.length - m.range.upperBound), .doneTask) }
            inline(ns, from: m.range.upperBound, add)
            return spans
        }
        if let m = Pattern.list.firstMatch(in: line, range: whole) {
            add(whole, .listLine(prefixLength: m.range.length)); add(m.range(at: 2), .listMarker)
            inline(ns, from: m.range.upperBound, add)
            return spans
        }
        if Pattern.table.firstMatch(in: line, range: whole) != nil {
            add(whole, .table)
            if Pattern.tableDivider.firstMatch(in: line, range: whole) != nil {
                add(whole, .syntax)
            } else {
                for pipe in Pattern.pipe.matches(in: line, range: whole) { add(pipe.range, .syntax) }
                inline(ns, from: 0, add)
            }
            return spans
        }
        inline(ns, from: 0, add)
        return spans
    }

    /// Code, links, bare URLs, then emphasis. Delimiters already used, code and link targets are not reused.
    private static func inline(_ line: NSString, from start: Int, _ add: (NSRange, MarkdownStyle) -> Void) {
        guard start < line.length else { return }
        let text = line as String
        let range = NSRange(location: start, length: line.length - start)
        var taken: [NSRange] = []
        func free(_ r: NSRange) -> Bool { !taken.contains { NSIntersectionRange($0, r).length > 0 } }

        let has = { (needle: String) in line.range(of: needle, options: .literal, range: range).location != NSNotFound }
        for m in has("`") ? Pattern.code.matches(in: text, range: range) : [] {
            let open = m.range(at: 1), body = m.range(at: 2)
            add(open, .syntax); add(NSRange(location: body.upperBound, length: open.length), .syntax)
            add(body, .inlineCode); taken.append(m.range)
        }
        for m in has("](") ? Pattern.link.matches(in: text, range: range) : [] where free(m.range) {
            add(m.range(at: 1), .syntax); add(m.range(at: 3), .syntax)
            add(m.range(at: 2), .link(line.substring(with: m.range(at: 4))))
            taken += [m.range(at: 1), m.range(at: 3)]
        }
        for m in has("://") ? Pattern.url.matches(in: text, range: range) : [] where free(m.range) {
            add(m.range, .link(line.substring(with: m.range))); taken.append(m.range)
        }
        guard has("*") || has("_") || has("~") else { return }
        for (pattern, style) in Pattern.emphasis {
            for m in pattern.matches(in: text, range: range) {
                let open = m.range(at: 1), body = m.range(at: 2)
                let close = NSRange(location: body.upperBound, length: open.length)
                guard free(open), free(close) else { continue }
                add(open, .syntax); add(close, .syntax); add(body, style)
                taken += [open, close]
            }
        }
    }

    // MARK: Typing

    /// Return on a list, to-do or quote line continues it; on an empty item it ends the list.
    public static func returnAction(line: String, column: Int) -> MarkdownReturn {
        let ns = line as NSString
        let whole = NSRange(location: 0, length: ns.length)
        let prefix: NSRange, next: String
        if let m = Pattern.task.firstMatch(in: line, range: whole) {
            prefix = m.range
            next = ns.substring(with: m.range(at: 1)) + ns.substring(with: m.range(at: 2)) + " [ ] "
        } else if let m = Pattern.list.firstMatch(in: line, range: whole) {
            prefix = m.range
            let marker = ns.substring(with: m.range(at: 2))
            let indent = ns.substring(with: m.range(at: 1))
            if let number = Int(marker.dropLast()) {
                next = indent + "\(number + 1)" + String(marker.last!) + " "
            } else {
                next = indent + marker + " "
            }
        } else if let m = Pattern.quote.firstMatch(in: line, range: whole) {
            prefix = m.range
            next = ns.substring(with: m.range)
        } else {
            return .plain
        }
        guard column >= prefix.upperBound else { return .plain }
        let rest = ns.substring(from: prefix.upperBound).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? .endList : .continueList(next)
    }

    /// Tab and Shift-Tab on list lines: nest or un-nest by four spaces. Nil when no selected line is a list item.
    public static func indent(text: String, selection: NSRange, outdent: Bool) -> MarkdownEdit? {
        let ns = text as NSString
        let lines = selectedLines(ns, selection).text.components(separatedBy: "\n")
        guard lines.contains(where: isListLine) else { return nil }
        return lineEdit(ns, selection) { lines in
            lines.map { line in
                guard isListLine(line) else { return line }
                if !outdent { return "    " + line }
                let spaces = line.prefix(4).prefix { $0 == " " }.count
                return spaces > 0 ? String(line.dropFirst(spaces)) : line.hasPrefix("\t") ? String(line.dropFirst()) : line
            }
        }
    }

    private static func isListLine(_ line: String) -> Bool {
        let range = NSRange(location: 0, length: (line as NSString).length)
        return Pattern.task.firstMatch(in: line, range: range) != nil || Pattern.list.firstMatch(in: line, range: range) != nil
    }

    // MARK: Formatting bar

    public static func edit(_ command: MarkdownCommand, text: String, selection: NSRange) -> MarkdownEdit {
        let ns = text as NSString
        let location = min(max(0, selection.location), ns.length)
        let selection = NSRange(location: location, length: min(max(0, selection.length), ns.length - location))
        switch command {
        case .heading1: return heading(1, ns, selection)
        case .heading2: return heading(2, ns, selection)
        case .heading3: return heading(3, ns, selection)
        case .bold: return wrap("**", ns, selection)
        case .italic: return wrap("*", ns, selection)
        case .strikethrough: return wrap("~~", ns, selection)
        case .inlineCode: return wrap("`", ns, selection)
        case .link: return link(ns, selection)
        case .bulletList: return list(.bullet, ns, selection)
        case .numberedList: return list(.numbered, ns, selection)
        case .taskList: return list(.task, ns, selection)
        case .quote: return quote(ns, selection)
        case .codeBlock: return codeBlock(ns, selection)
        case .divider: return divider(ns, selection)
        }
    }

    /// Adds or removes a delimiter pair. `***x***` counts as both bold and italic.
    private static func wrap(_ delimiter: String, _ ns: NSString, _ selection: NSRange) -> MarkdownEdit {
        let char = (delimiter as NSString).character(at: 0)
        let n = (delimiter as NSString).length
        func run(_ s: NSString, from index: Int, step: Int) -> Int {
            var i = index, count = 0
            while i >= 0 && i < s.length && s.character(at: i) == char { count += 1; i += step }
            return count
        }
        func matches(_ left: Int, _ right: Int) -> Bool { n == 1 ? left % 2 == 1 && right % 2 == 1 : left >= n && right >= n }
        let selected = ns.substring(with: selection)
        // Delimiters just outside the selection: remove them.
        if selection.location >= n, selection.upperBound + n <= ns.length,
           matches(run(ns, from: selection.location - 1, step: -1), run(ns, from: selection.upperBound, step: 1)) {
            return MarkdownEdit(range: NSRange(location: selection.location - n, length: selection.length + 2 * n),
                                replacement: selected, selection: NSRange(location: selection.location - n, length: selection.length))
        }
        // Delimiters included in the selection: remove them.
        let inner = selected as NSString
        if inner.length > 2 * n, matches(run(inner, from: 0, step: 1), run(inner, from: inner.length - 1, step: -1)) {
            let stripped = inner.substring(with: NSRange(location: n, length: inner.length - 2 * n))
            return MarkdownEdit(range: selection, replacement: stripped,
                                selection: NSRange(location: selection.location, length: (stripped as NSString).length))
        }
        // Wrap, keeping surrounding spaces outside the delimiters.
        let core = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !core.isEmpty else {
            let at = selection.upperBound
            return MarkdownEdit(range: NSRange(location: at, length: 0), replacement: delimiter + delimiter,
                                selection: NSRange(location: at + n, length: 0))
        }
        let leading = (selected as NSString).range(of: core).location
        let coreRange = NSRange(location: selection.location + leading, length: (core as NSString).length)
        return MarkdownEdit(range: coreRange, replacement: delimiter + core + delimiter,
                            selection: NSRange(location: coreRange.location + n, length: coreRange.length))
    }

    private static func link(_ ns: NSString, _ selection: NSRange) -> MarkdownEdit {
        let selected = ns.substring(with: selection)
        if selected.isEmpty {
            return MarkdownEdit(range: selection, replacement: "[link](https://)", selection: NSRange(location: selection.location + 1, length: 4))
        }
        if selected.hasPrefix("http://") || selected.hasPrefix("https://") {
            return MarkdownEdit(range: selection, replacement: "[](\(selected))", selection: NSRange(location: selection.location + 1, length: 0))
        }
        let length = (selected as NSString).length
        return MarkdownEdit(range: selection, replacement: "[\(selected)](https://)",
                            selection: NSRange(location: selection.location + length + 3, length: 8))
    }

    private static func heading(_ level: Int, _ ns: NSString, _ selection: NSRange) -> MarkdownEdit {
        lineEdit(ns, selection) { lines in
            let levels = lines.map(headingLevel)
            let removing = lines.indices.allSatisfy { lines[$0].isEmpty && lines.count > 1 || levels[$0] == level }
            return lines.map { line in
                let body = stripHeading(line)
                if removing { return body }
                if line.isEmpty && lines.count > 1 { return line }
                return String(repeating: "#", count: level) + " " + body
            }
        }
    }

    private static func headingLevel(_ line: String) -> Int? {
        Pattern.heading.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length))?.range(at: 1).length
    }

    private static func stripHeading(_ line: String) -> String {
        let ns = line as NSString
        guard let m = Pattern.heading.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return line }
        return ns.substring(from: m.range.upperBound)
    }

    private enum ListKind { case bullet, numbered, task }

    private static func list(_ kind: ListKind, _ ns: NSString, _ selection: NSRange) -> MarkdownEdit {
        lineEdit(ns, selection) { lines in
            let parts = lines.map(splitListPrefix)
            let removing = lines.indices.allSatisfy { lines[$0].isEmpty && lines.count > 1 || parts[$0].kind == kind }
            var number = 0
            return lines.indices.map { i in
                let (indent, _, body) = parts[i]
                if removing { return indent + body }
                if lines[i].isEmpty && lines.count > 1 { return lines[i] }
                number += 1
                switch kind {
                case .bullet: return indent + "- " + body
                case .numbered: return indent + "\(number). " + body
                case .task: return indent + "- [ ] " + body
                }
            }
        }
    }

    private static func splitListPrefix(_ line: String) -> (indent: String, kind: ListKind?, body: String) {
        let ns = line as NSString
        let whole = NSRange(location: 0, length: ns.length)
        if let m = Pattern.task.firstMatch(in: line, range: whole) {
            return (ns.substring(with: m.range(at: 1)), .task, ns.substring(from: m.range.upperBound))
        }
        if let m = Pattern.list.firstMatch(in: line, range: whole) {
            let marker = ns.substring(with: m.range(at: 2))
            return (ns.substring(with: m.range(at: 1)), marker.first?.isNumber == true ? .numbered : .bullet, ns.substring(from: m.range.upperBound))
        }
        let indent = line.prefix { $0 == " " || $0 == "\t" }
        return (String(indent), nil, String(line.dropFirst(indent.count)))
    }

    private static func quote(_ ns: NSString, _ selection: NSRange) -> MarkdownEdit {
        lineEdit(ns, selection) { lines in
            let quoted = lines.map { line in
                Pattern.quote.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length))
            }
            let removing = lines.indices.allSatisfy { lines[$0].isEmpty && lines.count > 1 || quoted[$0] != nil }
            return lines.indices.map { i in
                if removing, let m = quoted[i] { return (lines[i] as NSString).substring(from: m.range.upperBound) }
                if removing || (lines[i].isEmpty && lines.count > 1) { return lines[i] }
                return "> " + lines[i]
            }
        }
    }

    private static func codeBlock(_ ns: NSString, _ selection: NSRange) -> MarkdownEdit {
        let block = selectedLines(ns, selection)
        var lines = block.text.components(separatedBy: "\n")
        if lines.count >= 2, lines[0].trimmingCharacters(in: .whitespaces).hasPrefix("```"),
           lines[lines.count - 1].trimmingCharacters(in: .whitespaces) == "```" {
            lines.removeFirst(); lines.removeLast()
            let replacement = lines.joined(separator: "\n")
            return MarkdownEdit(range: block.range, replacement: replacement,
                                selection: NSRange(location: block.range.location, length: (replacement as NSString).length))
        }
        let replacement = "```\n" + block.text + "\n```"
        return MarkdownEdit(range: block.range, replacement: replacement,
                            selection: NSRange(location: block.range.location + 4, length: (block.text as NSString).length))
    }

    /// A rule on its own line, with a blank line above so the line before does not become a heading.
    private static func divider(_ ns: NSString, _ selection: NSRange) -> MarkdownEdit {
        var start = 0, contentsEnd = 0
        ns.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: selection.upperBound, length: 0))
        let insert: String, at: Int
        if contentsEnd == start {
            var previousStart = 0
            if start > 0 { ns.getLineStart(&previousStart, end: nil, contentsEnd: nil, for: NSRange(location: start - 1, length: 0)) }
            let previousEmpty = start == 0 || start - 1 == previousStart
            insert = (previousEmpty ? "" : "\n") + "---\n"
            at = start
        } else {
            insert = "\n\n---\n"
            at = contentsEnd
        }
        return MarkdownEdit(range: NSRange(location: at, length: 0), replacement: insert,
                            selection: NSRange(location: at + (insert as NSString).length, length: 0))
    }

    /// The whole lines touched by the selection, without the final line break.
    private static func selectedLines(_ ns: NSString, _ selection: NSRange) -> (range: NSRange, text: String) {
        var target = selection
        // A selection that ends at the start of a line does not include that line.
        if target.length > 0, ns.character(at: target.upperBound - 1) == 10 { target.length -= 1 }
        var start = 0, contentsEnd = 0
        ns.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: target)
        let range = NSRange(location: start, length: contentsEnd - start)
        return (range, ns.substring(with: range))
    }

    /// Rewrites the selected lines. A cursor keeps its distance from the end of its line.
    private static func lineEdit(_ ns: NSString, _ selection: NSRange, transform: ([String]) -> [String]) -> MarkdownEdit {
        let block = selectedLines(ns, selection)
        let lines = block.text.components(separatedBy: "\n")
        let replacement = transform(lines).joined(separator: "\n")
        let length = (replacement as NSString).length
        if selection.length == 0 && lines.count == 1 {
            let fromEnd = max(0, block.range.upperBound - selection.location)
            return MarkdownEdit(range: block.range, replacement: replacement,
                                selection: NSRange(location: block.range.location + max(0, length - fromEnd), length: 0))
        }
        return MarkdownEdit(range: block.range, replacement: replacement, selection: NSRange(location: block.range.location, length: length))
    }

    private enum Pattern {
        static func make(_ pattern: String) -> NSRegularExpression {
            // The patterns are constants; a typo should fail loudly in tests.
            try! NSRegularExpression(pattern: pattern)
        }
        static let fence = make(#"^ {0,3}(```|~~~)"#)
        static let heading = make(#"^ {0,3}(#{1,6})(?:[ \t]+|$)"#)
        static let rule = make(#"^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$"#)
        static let quote = make(#"^ {0,3}>(?:[ \t]?>)*[ \t]?"#)
        static let task = make(#"^([ \t]*)([-*+])([ \t]+)(\[[ xX]\])(?=[ \t]|$)[ \t]?"#)
        static let list = make(#"^([ \t]*)([-*+]|\d{1,9}[.)])([ \t]+)"#)
        static let table = make(#"^[ \t]*\|.*\|"#)
        static let tableDivider = make(#"^[ \t]*\|?(?:[ \t]*:?-+:?[ \t]*\|)+[ \t]*:?-*:?[ \t]*$"#)
        static let pipe = make(#"(?<!\\)\|"#)
        static let code = make(#"(?<![\\`])(`+)(?!`)(.+?)(?<!`)\1(?!`)"#)
        static let link = make(#"(!?\[)([^\]\n]+)(\]\(([^)\s]+)(?:[ \t]+"[^"\n]*")?\))"#)
        static let url = make(#"(?<![\w/(])https?://[^\s<>]*[^\s<>.,;:!?'")\]]"#)
        static let emphasis: [(NSRegularExpression, MarkdownStyle)] = [
            (make(#"(?<![\\*])(\*\*\*)(?=[^\s*])(.+?)(?<=[^\s*])\*\*\*(?!\*)"#), .boldItalic),
            (make(#"(?<![\\\w_])(___)(?=[^\s_])(.+?)(?<=[^\s_])___(?![\w_])"#), .boldItalic),
            (make(#"(?<![\\*])(\*\*)(?=[^\s*])(.+?)(?<=[^\s*])\*\*(?!\*)"#), .bold),
            (make(#"(?<![\\\w_])(__)(?=[^\s_])(.+?)(?<=[^\s_])__(?![\w_])"#), .bold),
            (make(#"(?<![\\~])(~~)(?=[^\s~])(.+?)(?<=[^\s~])~~(?!~)"#), .strikethrough),
            (make(#"(?<![\\*\w])(\*)(?=[^\s*])(.+?)(?<=[^\s*])\*(?![*\w])"#), .italic),
            (make(#"(?<![\\\w_])(_)(?=[^\s_])(.+?)(?<=[^\s_])_(?![\w_])"#), .italic),
        ]
    }
}
