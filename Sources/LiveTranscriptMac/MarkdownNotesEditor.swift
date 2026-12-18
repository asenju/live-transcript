import AppKit
import SwiftUI
import TranscriptCore

/// Lets the formatting bar act on the notes text view.
@MainActor final class MarkdownEditorController: ObservableObject {
    weak var textView: MarkdownTextView?
    func apply(_ command: MarkdownCommand) { textView?.apply(command) }
}

/// Meeting notes as plain Markdown, styled as you type. The saved notes stay Markdown text.
struct MarkdownNotesEditor: NSViewRepresentable {
    @Binding var text: String
    let editable: Bool
    let controller: MarkdownEditorController

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        // TextKit 1 keeps per-character cursors and tooltips, used by to-do boxes and links.
        let textView = MarkdownTextView(usingTextLayoutManager: false)
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isAutomaticLinkDetectionEnabled = false
        // "---" must stay three hyphens to remain a divider.
        textView.isAutomaticDashSubstitutionEnabled = false
        // Five points of line padding sit inside the inset, so text lines up with the meeting title.
        textView.textContainerInset = NSSize(width: Theme.pageInset - 5, height: 20)
        textView.font = MarkdownStyler.bodyFont
        textView.typingAttributes = MarkdownStyler.base
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel("Meeting notes")
        textView.delegate = context.coordinator
        textView.textStorage?.delegate = context.coordinator
        context.coordinator.textView = textView
        textView.string = text
        textView.isEditable = editable
        controller.textView = textView

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? MarkdownTextView else { return }
        context.coordinator.text = $text
        controller.textView = textView
        if textView.isEditable != editable { textView.isEditable = editable }
        // Another meeting or the example was loaded: replace the text and its undo history.
        if textView.string != text {
            textView.string = text
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.undoManager?.removeAllActions()
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        var text: Binding<String>
        weak var textView: MarkdownTextView?
        /// Styling waits while an input method is composing, so its underline stays put.
        private var stylePending = false
        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            if stylePending && !textView.hasMarkedText() {
                stylePending = false
                textView.restyle()
            }
            text.wrappedValue = textView.string
        }

        nonisolated func textStorage(_ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorageEditActions,
                                     range editedRange: NSRange, changeInLength delta: Int) {
            guard editedMask.contains(.editedCharacters) else { return }
            MainActor.assumeIsolated {
                if textView?.hasMarkedText() == true { stylePending = true; return }
                MarkdownStyler.style(textStorage)
            }
        }
    }
}

final class MarkdownTextView: NSTextView {
    func restyle() {
        guard let storage = textStorage else { return }
        storage.beginEditing()
        MarkdownStyler.style(storage)
        storage.endEditing()
    }

    func apply(_ command: MarkdownCommand) {
        guard isEditable else { return }
        window?.makeFirstResponder(self)
        let edit = MarkdownNotes.edit(command, text: string, selection: selectedRange())
        replace(edit.range, with: edit.replacement, select: edit.selection)
    }

    /// Goes through the text view so the change can be undone and reaches the notes.
    private func replace(_ range: NSRange, with replacement: String, select: NSRange?) {
        guard shouldChangeText(in: range, replacementString: replacement) else { return }
        textStorage?.replaceCharacters(in: range, with: replacement)
        didChangeText()
        if let select {
            setSelectedRange(select)
            scrollRangeToVisible(select)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isEditable, window?.firstResponder === self,
           event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "b": apply(.bold); return true
            case "i": apply(.italic); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Return continues a list, to-do or quote; on an empty item it ends the list.
    override func insertNewline(_ sender: Any?) {
        let selection = selectedRange()
        guard selection.length == 0, !hasMarkedText() else { return super.insertNewline(sender) }
        let ns = string as NSString
        var start = 0, contentsEnd = 0
        ns.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: selection)
        let line = ns.substring(with: NSRange(location: start, length: contentsEnd - start))
        switch MarkdownNotes.returnAction(line: line, column: selection.location - start) {
        case .plain:
            super.insertNewline(sender)
        case .continueList(let prefix):
            replace(selection, with: "\n" + prefix,
                    select: NSRange(location: selection.location + 1 + (prefix as NSString).length, length: 0))
        case .endList:
            replace(NSRange(location: start, length: contentsEnd - start), with: "", select: NSRange(location: start, length: 0))
        }
    }

    override func insertTab(_ sender: Any?) {
        guard !hasMarkedText(), let edit = MarkdownNotes.indent(text: string, selection: selectedRange(), outdent: false) else {
            return super.insertTab(sender)
        }
        replace(edit.range, with: edit.replacement, select: edit.selection)
    }

    override func insertBacktab(_ sender: Any?) {
        guard !hasMarkedText(), let edit = MarkdownNotes.indent(text: string, selection: selectedRange(), outdent: true) else {
            return super.insertBacktab(sender)
        }
        replace(edit.range, with: edit.replacement, select: edit.selection)
    }

    /// Click a to-do box to tick it; Command-click a link to open it.
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1, let storage = textStorage, let index = characterIndex(under: event) {
            var box = NSRange()
            if isEditable, let checked = storage.attribute(.markdownTask, at: index, effectiveRange: &box) as? Bool {
                replace(box, with: checked ? "[ ]" : "[x]", select: nil)
                return
            }
            if event.modifierFlags.contains(.command), let url = storage.attribute(.markdownURL, at: index, effectiveRange: nil) as? URL {
                NSWorkspace.shared.open(url)
                return
            }
        }
        super.mouseDown(with: event)
    }

    /// The character drawn under the pointer, if any (not the nearest one).
    private func characterIndex(under event: NSEvent) -> Int? {
        guard let layoutManager, let textContainer else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        let inContainer = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let glyph = layoutManager.glyphIndex(for: inContainer, in: textContainer, fractionOfDistanceThroughGlyph: &fraction)
        guard glyph < layoutManager.numberOfGlyphs,
              layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).contains(inContainer)
        else { return nil }
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        return index < (textStorage?.length ?? 0) ? index : nil
    }
}

extension NSAttributedString.Key {
    static let markdownTask = NSAttributedString.Key("LiveTranscript.markdownTask")
    static let markdownURL = NSAttributedString.Key("LiveTranscript.markdownURL")
}

/// Display attributes for Markdown notes. Colors adapt to light and dark.
@MainActor enum MarkdownStyler {
    static let bodyFont = NSFont.systemFont(ofSize: 17)
    static let accent = NSColor(Theme.accent)
    static var base: [NSAttributedString.Key: Any] {
        [.font: bodyFont, .foregroundColor: NSColor(Theme.ink), .paragraphStyle: paragraph()]
    }

    static func style(_ storage: NSTextStorage) {
        let full = NSRange(location: 0, length: storage.length)
        storage.setAttributes(base, range: full)
        guard full.length > 0 else { return }
        let text = storage.string as NSString
        let spans = MarkdownNotes.spans(in: storage.string)
        // Lines first, then emphasis on top of their fonts, then the faint Markdown punctuation.
        for span in spans { line(span, storage, text) }
        for span in spans { inline(span, storage) }
        for span in spans { marker(span, storage) }
    }

    private static func line(_ span: MarkdownSpan, _ storage: NSTextStorage, _ text: NSString) {
        let range = span.range
        switch span.style {
        case .heading(let level):
            storage.addAttribute(.font, value: headingFont(level), range: range)
            storage.addAttribute(.paragraphStyle, value: paragraph(spacingBefore: range.location == 0 ? 0 : 10), range: range)
        case .codeBlock:
            storage.addAttribute(.font, value: monoFont(15), range: range)
            storage.addAttribute(.backgroundColor, value: NSColor.quinaryLabel, range: range)
        case .table:
            storage.addAttribute(.font, value: monoFont(15), range: range)
        case .quoteLine(let prefix):
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: range)
            storage.addAttribute(.paragraphStyle, value: paragraph(indent: width(text, range, prefix)), range: range)
        case .listLine(let prefix):
            storage.addAttribute(.paragraphStyle, value: paragraph(indent: width(text, range, prefix)), range: range)
        case .rule:
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: range)
        default: break
        }
    }

    private static func inline(_ span: MarkdownSpan, _ storage: NSTextStorage) {
        let range = span.range
        switch span.style {
        case .bold: addTraits(.bold, storage, range)
        case .italic: addTraits(.italic, storage, range)
        case .boldItalic: addTraits([.bold, .italic], storage, range)
        case .strikethrough:
            storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        case .inlineCode:
            storage.enumerateAttribute(.font, in: range) { value, sub, _ in
                let size = (value as? NSFont)?.pointSize ?? bodyFont.pointSize
                storage.addAttribute(.font, value: monoFont(size * 0.9), range: sub)
            }
            storage.addAttribute(.backgroundColor, value: NSColor.quinaryLabel, range: range)
        case .link(let target):
            storage.addAttributes([.foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue], range: range)
            if let url = URL(string: target), ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                storage.addAttributes([.markdownURL: url, .toolTip: "Command-click to open \(target)"], range: range)
            }
        case .doneTask:
            storage.addAttributes([.foregroundColor: NSColor.secondaryLabelColor,
                                   .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: range)
        default: break
        }
    }

    private static func marker(_ span: MarkdownSpan, _ storage: NSTextStorage) {
        let range = span.range
        switch span.style {
        case .syntax:
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: range)
        case .listMarker:
            storage.addAttribute(.foregroundColor, value: accent, range: range)
        case .task(let checked):
            // Monospaced so ticking a box does not shift the line.
            storage.addAttributes([.foregroundColor: accent, .font: monoFont(bodyFont.pointSize, weight: .semibold),
                                   .markdownTask: checked, .cursor: NSCursor.pointingHand,
                                   .toolTip: checked ? "Click to mark as not done" : "Click to mark as done"], range: range)
        default: break
        }
    }

    static func paragraph(indent: CGFloat = 0, spacingBefore: CGFloat = 0) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 6
        style.headIndent = indent
        style.paragraphSpacingBefore = spacingBefore
        return style
    }

    private static func headingFont(_ level: Int) -> NSFont {
        switch level {
        case 1: return serif(27)
        case 2: return serif(23)
        case 3: return .systemFont(ofSize: 19, weight: .semibold)
        default: return .systemFont(ofSize: 17, weight: .semibold)
        }
    }

    /// The meeting title's serif, for the two largest headings.
    private static func serif(_ size: CGFloat) -> NSFont {
        let font = NSFont.systemFont(ofSize: size, weight: .semibold)
        guard let descriptor = font.fontDescriptor.withDesign(.serif) else { return font }
        return NSFont(descriptor: descriptor, size: size) ?? font
    }

    private static func monoFont(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: weight)
    }

    private static func addTraits(_ traits: NSFontDescriptor.SymbolicTraits, _ storage: NSTextStorage, _ range: NSRange) {
        storage.enumerateAttribute(.font, in: range) { value, sub, _ in
            guard let font = value as? NSFont else { return }
            let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(traits))
            storage.addAttribute(.font, value: NSFont(descriptor: descriptor, size: font.pointSize) ?? font, range: sub)
        }
    }

    /// Width of a list or quote prefix, so wrapped lines line up with the text after it.
    private static func width(_ text: NSString, _ line: NSRange, _ prefix: Int) -> CGFloat {
        let prefixText = text.substring(with: NSRange(location: line.location, length: min(prefix, line.length)))
        return (prefixText as NSString).size(withAttributes: [.font: bodyFont]).width
    }
}

/// Formatting buttons above the notes. Each tooltip shows the Markdown it types.
struct MarkdownFormatBar: View {
    let editor: MarkdownEditorController
    var body: some View {
        // A narrow notes pane folds the three heading buttons into one menu.
        ViewThatFits(in: .horizontal) {
            bar {
                text("H1", "Heading 1", "# Heading", .heading1)
                text("H2", "Heading 2", "## Heading", .heading2)
                text("H3", "Heading 3", "### Heading", .heading3)
            }
            bar {
                Menu {
                    Button("Heading 1") { editor.apply(.heading1) }
                    Button("Heading 2") { editor.apply(.heading2) }
                    Button("Heading 3") { editor.apply(.heading3) }
                } label: { Image(systemName: "textformat.size").font(.system(size: 13, weight: .medium)) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 30, height: 24)
                    .tint(Theme.soft).help("Heading · # Heading").accessibilityLabel("Heading")
            }
        }
        .padding(.horizontal, Theme.pageInset - 6).padding(.top, 10)
    }

    private func bar<Headings: View>(@ViewBuilder headings: () -> Headings) -> some View {
        HStack(spacing: 2) {
            headings()
            separator
            icon("bold", "Bold (Command-B)", "**text**", .bold)
            icon("italic", "Italic (Command-I)", "*text*", .italic)
            icon("strikethrough", "Strikethrough", "~~text~~", .strikethrough)
            icon("chevron.left.forwardslash.chevron.right", "Code", "`text`", .inlineCode)
            icon("link", "Link", "[text](https://…)", .link)
            separator
            icon("list.bullet", "Bulleted list", "- item", .bulletList)
            icon("list.number", "Numbered list", "1. item", .numberedList)
            icon("checklist", "Checklist", "- [ ] to-do", .taskList)
            icon("text.quote", "Quote", "> text", .quote)
            icon("curlybraces", "Code block", "```", .codeBlock)
            icon("minus", "Divider", "---", .divider)
            Spacer(minLength: 0)
        }
    }

    private var separator: some View {
        Divider().frame(height: 16).padding(.horizontal, 6)
    }

    private func text(_ label: String, _ name: String, _ syntax: String, _ command: MarkdownCommand) -> some View {
        button(name, syntax, command) { Text(label).font(.system(size: 12, weight: .semibold)) }
    }

    private func icon(_ symbol: String, _ name: String, _ syntax: String, _ command: MarkdownCommand) -> some View {
        button(name, syntax, command) { Image(systemName: symbol).font(.system(size: 13, weight: .medium)) }
    }

    private func button<Label: View>(_ name: String, _ syntax: String, _ command: MarkdownCommand,
                                     @ViewBuilder label: () -> Label) -> some View {
        Button { editor.apply(command) } label: {
            label().frame(width: 28, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.icon)
        .help("\(name) · \(syntax)").accessibilityLabel(name)
    }
}
