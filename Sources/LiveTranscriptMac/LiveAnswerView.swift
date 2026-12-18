import SwiftUI
import TranscriptCore

/// Shared by the main assistant and the floating window: their question, marked, then your words.
/// The large serif means "you can say this". Related text and gaps stay small, labeled, and in the system font.
struct LiveAnswerView: View {
    @ObservedObject var model: TranscriptModel
    let hint: TranscriptModel.LiveHint
    var compact = false
    @AppStorage(PreferenceKey.answerCopyButtons) private var copyButtons = true

    @State private var expandedSource: String?

    @State private var privacy = AnswerPrivacy()
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        if !hint.requiresPrivateDisplay {
            answerCard
        } else if !compact {
            let visible = privacy.canShow(hint.id, active: activeState == .key, overlay: compact)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(visible ? "Private answer" : "Private answer hidden", systemImage: "lock")
                    Spacer()
                    if visible {
                        Button("Hide") { privacy.hide() }
                    } else {
                        Button("Show for 30s") { if NSApp.isActive { privacy.reveal(hint.id) } }
                        Button { model.dismissLiveHint() } label: { Image(systemName: "xmark") }
                            .accessibilityLabel("Dismiss private answer")
                    }
                }.buttonStyle(.jump).font(.callout)
                if visible {
                    answerCard.privacySensitive()
                } else {
                    Text("Stop screen sharing before revealing this answer.")
                        .font(.callout).foregroundStyle(Theme.soft)
                }
            }
            .hidePrivateContent { privacy.hide() }
            .onChange(of: activeState) { _, state in if state != .key { privacy.hide() } }
            .task(id: visible) {
                guard visible else { return }
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                privacy.hide()
            }
            .transaction { $0.animation = nil }
        }
    }

    private var answerCard: some View {
        let answer = hint.questionID.flatMap { model.answers[$0] }
        let synthesized = hint.draft != nil
        let ready = !synthesized && answer?.isReady == true
        let status = hint.questionID.flatMap { model.answerStatus[$0] }
        let source = hint.match?.source
        let preview = ready ? nil : hint.match?.excerpt
        let expanded = expandedSource == source?.id
        let checking = !ready && hint.match?.kind == .missing && hint.message != nil
        let excerpt = checking ? hint.message : hint.draft ?? (ready ? answer?.answer : (expanded ? source?.text : preview ?? source?.text))
        let prepared = hint.match?.kind == .prepared && (!ready || answer?.answer == source?.text)
        let missing = !ready && hint.match?.kind == .missing
        let fromCall = hint.evidence.first?.url.scheme == "livetranscript" && hint.evidence.first?.url.host == "segment"
        let label = !hint.unanswered.isEmpty ? "Partial match" : fromCall ? "From this conversation" : hint.extracted ? "From your notes" : synthesized ? "Suggested reply" : ready && !prepared ? "Suggested answer" : hint.match?.label ?? "Question"
        let sayable = excerpt != nil && !missing && (ready || synthesized || prepared)
        let quiet = Theme.soft, jump = JumpButtonStyle()
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                MarkedQuestion(text: hint.text, size: compact ? 13 : 15, lineLimit: compact ? 3 : nil)
                Spacer(minLength: 0)
                HStack(spacing: 2) {
                    if let excerpt, copyButtons && !missing && !hint.requiresPrivateDisplay {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(excerpt, forType: .string)
                        } label: { Image(systemName: "doc.on.doc") }
                            .help("Copy answer").accessibilityLabel("Copy answer")
                    }
                    Button { model.dismissLiveHint() } label: { Image(systemName: "xmark") }
                        .help("Dismiss").accessibilityLabel("Dismiss live answer")
                }.buttonStyle(IconButtonStyle(size: 22)).padding(.trailing, -5)
            }
            if let excerpt {
                if sayable {
                    SpokenText(excerpt, compact: compact).padding(.top, compact ? 10 : 18)
                } else {
                    Text(excerpt).font(.system(size: compact ? 14 : 16)).lineSpacing(5)
                        .foregroundStyle(missing ? Theme.ink : Theme.soft)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, compact ? 10 : 14)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                if let personal = hint.personal {
                    PersonalAnswerDetail(model: model, reply: personal, gaps: hint.unanswered, interim: hint.interim).id(hint.id)
                } else {
                    details(label: label, missing: missing, excerpt: excerpt, checking: checking, ready: ready,
                        synthesized: synthesized, answer: answer, status: status, source: source, preview: preview,
                        prepared: prepared, expanded: expanded, quiet: quiet, jump: jump)
                }
            }.padding(.top, compact ? 10 : 16)
        }
        .foregroundStyle(Theme.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Where the words came from, what is missing, and the way to the source.
    @ViewBuilder private func details(label: String, missing: Bool, excerpt: String?, checking: Bool, ready: Bool, synthesized: Bool,
                                      answer: SuggestedAnswer?, status: String?, source: MeetingNoteSource?, preview: String?,
                                      prepared: Bool, expanded: Bool, quiet: Color, jump: JumpButtonStyle) -> some View {
            HStack(spacing: 6) {
                Text(label).fontWeight(.semibold).foregroundStyle(missing ? Theme.warning : Theme.ink)
                if hint.interim { Text("Preview") }
                else if hint.drafting || synthesized { Text(hint.drafting ? "Drafting…" : "On device") }
                if synthesized { Text("·").accessibilityHidden(true); sourceToggle(jump) }
            }.font(.system(size: 13)).foregroundStyle(quiet).lineLimit(1)
            if !checking, !ready, !synthesized, !hint.drafting, let message = hint.message ?? status ?? answer?.displayStatus {
                Text(message).font(.system(size: 12)).foregroundStyle(quiet).lineLimit(2).help(message)
            }
            if !hint.unanswered.isEmpty {
                let gaps = hint.unanswered.joined(separator: " · ")
                Text("No local source for “\(gaps)”")
                    .font(.system(size: 12)).foregroundStyle(quiet).lineLimit(3).help(gaps)
            }
            if synthesized {
                if expandedSource == hint.id.uuidString {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(hint.evidence) { item in
                                VStack(alignment: .leading, spacing: 3) {
                                    Button {
                                        if item.isMeetingNotes { model.documentTab = "notes" }
                                        else if item.url.scheme == "livetranscript", item.url.host == "segment",
                                                let id = UUID(uuidString: item.url.lastPathComponent) {
                                            model.documentTab = "transcript"
                                            model.selectedSegment = id
                                        }
                                        else if item.url.isFileURL { NSWorkspace.shared.open(item.url) }
                                    } label: {
                                        Label(item.title + (item.line.map { " · line \($0)" } ?? ""), systemImage: "doc.text")
                                            .lineLimit(1).truncationMode(.middle)
                                    }.buttonStyle(jump)
                                    Text(item.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.font(.system(size: 12)).frame(maxHeight: 138)
                }
            } else if let source, !ready || prepared {
                let title = source.title + (source.line.map { " · line \($0)" } ?? "")
                HStack {
                    Button {
                        if source.isMeetingNotes { model.documentTab = "notes" }
                        else if source.url.isFileURL { NSWorkspace.shared.open(source.url) }
                    } label: {
                        Label(title, systemImage: "doc.text").lineLimit(1).truncationMode(.middle)
                    }.buttonStyle(jump).help(source.heading.isEmpty ? title : "\(title)\n\(source.heading)")
                    if preview != nil {
                        Spacer(minLength: 6)
                        Button(expanded ? "Less" : "Full passage") {
                            expandedSource = expanded ? nil : source.id
                        }.buttonStyle(jump).fixedSize()
                    }
                }.font(.system(size: 12))
            } else if let id = hint.questionID, ready {
                Button("Answer and sources") { model.openQuestion(id) }.buttonStyle(jump).font(.system(size: 12))
            }
    }

    private func sourceToggle(_ jump: JumpButtonStyle) -> some View {
        Button {
            expandedSource = expandedSource == hint.id.uuidString ? nil : hint.id.uuidString
        } label: {
            let count = hint.evidence.count
            HStack(spacing: 5) {
                Text(String(count) + (count == 1 ? " source" : " sources") +
                     (hint.evidence.contains { $0.id.hasPrefix("history-") } ? " · Past research" : ""))
                Image(systemName: expandedSource == hint.id.uuidString ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
        }.buttonStyle(jump)
    }
}
