import AppKit
import SwiftUI

/// Paper, ink and a highlighter. The transcript is a quiet page; the assistant is a dark prompter
/// beside it. `marker` has one job: their question, wherever it appears.
enum Theme {
    /// The transcript and notes page.
    static let page = dynamic(light: 0xFEFEFC, dark: 0x111412)
    /// The meetings list, one step back from the page.
    static let side = dynamic(light: 0xF4F5F2, dark: 0x171B19)
    /// The prompter. Its content always uses the dark half of this palette; see `onStage()`.
    static let stage = dynamic(light: 0x0D3527, dark: 0x0E3023)
    /// Fields and cards. Translucent in the dark half, so it sits on both `side` and `stage`.
    static let raised = dynamic(light: 0xFFFFFF, dark: 0xFFFFFF, darkAlpha: 0.08)
    /// Opaque, for controls that float over text.
    static let floating = dynamic(light: 0xFFFFFF, dark: 0x27302C)
    /// The selected half of a `PillPicker`.
    static let pill = dynamic(light: 0xFFFFFF, dark: 0xFFFFFF, darkAlpha: 0.18)
    static let line = dynamic(light: 0x16241E, dark: 0xFFFFFF, lightAlpha: 0.11, darkAlpha: 0.12)
    static let ink = dynamic(light: 0x14201B, dark: 0xF1F5F2)
    /// Your own words in the transcript: readable, but quieter than the other side's.
    static let ownWords = dynamic(light: 0x5A665F, dark: 0xA3AFA9)
    static let soft = dynamic(light: 0x55625B, dark: 0xB0BEB7)
    static let faint = dynamic(light: 0x66726B, dark: 0x94A39B)
    static let accent = dynamic(light: 0x1F6B57, dark: 0x93D9C3)
    /// Primary buttons: ink on paper, paper on the prompter.
    static let action = dynamic(light: 0x0D3527, dark: 0xF1F5F2)
    static let onAction = dynamic(light: 0xFFFFFF, dark: 0x0D3527)
    /// Their question. Always under `onMarker` text.
    static let marker = dynamic(light: 0xFFE45C, dark: 0xF7DA4A)
    static let onMarker = dynamic(light: 0x17211C, dark: 0x17211C)
    static let warning = dynamic(light: 0x95560F, dark: 0xF2B26E)
    static let recording = dynamic(light: 0xC6362A, dark: 0xFF8A7C)

    /// Left and right margins of the page, and of the two side panes.
    static let pageInset: CGFloat = 36
    static let paneInset: CGFloat = 28

    private static func dynamic(light: Int, dark: Int, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? rgb(dark).withAlphaComponent(darkAlpha) : rgb(light).withAlphaComponent(lightAlpha)
        })
    }
    private static func rgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// The meeting title's serif (New York), also used for words you could say.
extension Font {
    static func serif(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
}

extension View {
    /// Puts a pane on the prompter: the dark palette on deep green, whatever the system appearance.
    func onStage() -> some View {
        foregroundStyle(Theme.ink).tint(Theme.accent)
            .background(Theme.stage.ignoresSafeArea())
            .environment(\.colorScheme, .dark)
    }
}

/// Words to say, as large as their length allows. Long passages scroll instead of shrinking away.
struct SpokenText: View {
    let text: AttributedString
    var compact = false
    init(_ text: String, compact: Bool = false) {
        self.text = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        self.compact = compact
    }
    private var length: Int { text.characters.count }
    private var size: CGFloat {
        let full: CGFloat = length < 64 ? 35 : length < 130 ? 30 : length < 230 ? 25 : length < 380 ? 21 : 18
        return compact ? max(16, (full * 0.66).rounded()) : full
    }
    var body: some View {
        let words = Text(text).font(.serif(size)).tracking(size > 24 ? -0.4 : -0.1).lineSpacing(size * 0.2)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        if !compact && length > 560 { ScrollView { words }.frame(height: 270) } else { words }
    }
}

/// Their question, marked the same way in the transcript and on the prompter.
struct MarkedQuestion: View {
    let text: String
    var size: CGFloat = 15
    var lineLimit: Int? = nil
    var body: some View {
        Text(marked).font(.system(size: size, weight: .medium)).lineSpacing(size * 0.34).lineLimit(lineLimit).help(text)
            .accessibilityLabel("Question: " + text)
    }
    private var marked: AttributedString {
        var words = AttributedString("\u{2009}\u{2009}" + text + "\u{2009}\u{2009}")
        words.backgroundColor = Theme.marker
        words.foregroundColor = Theme.onMarker
        return words
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Theme.line).frame(height: 1).accessibilityHidden(true) }
}

// MARK: Buttons

/// Start, stop, answer. Only one `primary` button should be on screen at a time.
struct ActionButtonStyle: ButtonStyle {
    enum Role { case primary, tinted, quiet, stop }
    var role = Role.primary
    var large = false
    func makeBody(configuration: Configuration) -> some View { Label(configuration: configuration, role: role, large: large) }

    private struct Label: View {
        let configuration: Configuration
        let role: Role
        let large: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false
        private var ink: Color {
            switch role {
            case .primary: return Theme.onAction
            case .tinted: return Theme.accent
            case .quiet: return Theme.ink
            case .stop: return Theme.recording
            }
        }
        private var fill: Color {
            switch role {
            case .primary: return Theme.action
            case .tinted: return Theme.accent.opacity(hovered ? 0.21 : 0.15)
            case .quiet: return Theme.ink.opacity(hovered ? 0.11 : 0.07)
            case .stop: return Theme.recording.opacity(hovered ? 0.18 : 0.12)
            }
        }
        var body: some View {
            configuration.label
                .font(.system(size: large ? 15 : 13, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(ink)
                .padding(.horizontal, large ? 18 : 13)
                .frame(height: large ? 40 : 30)
                .background(fill, in: Capsule())
                .overlay { Capsule().fill(Theme.onAction.opacity(role == .primary && hovered ? 0.10 : 0)) }
                .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
                .contentShape(Capsule())
                .contentShape(.focusEffect, Capsule())
                .onHover { hovered = $0 }
        }
    }
}

/// Small icon actions: a quiet symbol that gains a background under the pointer.
struct IconButtonStyle: ButtonStyle {
    var size: CGFloat = 28
    var color = Theme.soft
    func makeBody(configuration: Configuration) -> some View { Label(configuration: configuration, size: size, color: color) }

    private struct Label: View {
        let configuration: Configuration
        let size: CGFloat
        let color: Color
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false
        var body: some View {
            configuration.label
                .font(.system(size: size > 24 ? 13 : 11, weight: .medium))
                .foregroundStyle(color)
                .frame(width: size, height: size)
                .background(color.opacity(hovered && enabled ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 7))
                .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
        }
    }
}

/// Every text link: jumps inside the app, your own files, and the web (marked with a globe).
struct JumpButtonStyle: ButtonStyle {
    var color = Theme.accent
    func makeBody(configuration: Configuration) -> some View { Label(configuration: configuration, color: color) }

    private struct Label: View {
        let configuration: Configuration
        let color: Color
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false
        var body: some View {
            configuration.label
                .fontWeight(.medium)
                .underline(hovered && enabled)
                .foregroundStyle(color)
                .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.45)
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
                .modifier(LinkPointer())
        }
    }
}

private struct LinkPointer: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15, *) { content.pointerStyle(.link) } else { content }
    }
}

extension ButtonStyle where Self == JumpButtonStyle {
    static var jump: JumpButtonStyle { JumpButtonStyle() }
}
extension ButtonStyle where Self == IconButtonStyle {
    static var icon: IconButtonStyle { IconButtonStyle() }
    static var smallIcon: IconButtonStyle { IconButtonStyle(size: 22) }
}

// MARK: Tabs

/// The label for every tab in the app. The hidden semibold copy keeps the width steady when selected.
struct TabLabel: View {
    let title: String
    let selected: Bool
    var count = 0
    var body: some View {
        HStack(spacing: 5) {
            Text(title).fontWeight(.semibold).hidden()
                .overlay(alignment: .leading) { Text(title).fontWeight(selected ? .semibold : .regular).fixedSize() }
            if count > 0 {
                Text("\(count)").font(.system(size: 10, weight: .bold)).monospacedDigit()
                    .foregroundStyle(Theme.onAction)
                    .frame(minWidth: 16, minHeight: 16).background(Theme.action, in: Capsule())
            }
        }
        .font(.system(size: 13)).lineLimit(1)
        .foregroundStyle(selected ? Theme.ink : Theme.soft)
        .frame(height: 38)
        .overlay(alignment: .bottom) { if selected { Rectangle().fill(Theme.ink).frame(height: 2) } }
        .contentShape(Rectangle())
    }
}

/// A two-way switch inside a pane, in the app's neutrals instead of the system accent color.
struct PillPicker<Value: Hashable>: View {
    let title: String
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                let selected = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.title).font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize()
                        .foregroundStyle(selected ? Theme.ink : Theme.soft)
                        .padding(.horizontal, 10).frame(height: 22)
                        .background { if selected { Capsule().fill(Theme.pill).shadow(color: .black.opacity(0.12), radius: 1, y: 0.5) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2).background(Theme.ink.opacity(0.07), in: Capsule())
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}
