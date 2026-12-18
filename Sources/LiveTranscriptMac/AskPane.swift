import SwiftUI
import TranscriptCore

/// "Ask about this meeting", at the bottom of the assistant column (Command-K).
struct AskBar: View {
    @ObservedObject var model: TranscriptModel
    @ObservedObject var state: AskState
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if state.asking, let question = state.pendingQuestion {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text(question).font(.system(size: 12)).foregroundStyle(Theme.soft).lineLimit(2)
                }.padding(.horizontal, 8)
            } else if state.showLatest, let latest = state.history.last {
                ScrollView {
                    AskExchangeView(model: model, exchange: latest)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 190).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
                .overlay(alignment: .topTrailing) {
                    Button { state.showLatest = false } label: { Image(systemName: "xmark") }
                        .buttonStyle(.smallIcon).help("Hide this answer")
                        .accessibilityLabel("Hide answer")
                }
            }
            // One composer: the question, then where to look for the answer.
            VStack(spacing: 8) {
                let prompt = state.scope == .thisMeeting ? "Ask about this meeting" : "Ask about all meetings"
                TextField(prompt, text: $state.draft, prompt: Text(prompt).foregroundStyle(Theme.faint))
                    .textFieldStyle(.plain).font(.system(size: 14)).focused($focused)
                    .onSubmit { model.ask(state.draft) }
                    .disabled(!model.isLoaded)
                    .help("Ask a custom question (Command-K)")
                    .frame(height: 20).padding(.horizontal, 4)
                HStack(spacing: 10) {
                    PillPicker(title: "Ask scope", options: AskScope.allCases.map { ($0, $0.title) }, selection: $state.scope)
                    Spacer(minLength: 4)
                    if state.history.count > 1 || (!state.showLatest && !state.history.isEmpty) {
                        Button("Earlier (\(state.history.count))") { model.sidebar = "ask" }.buttonStyle(.jump).font(.system(size: 12))
                    }
                    if !focused && state.draft.isEmpty {
                        Text("⌘K").font(.system(size: 12)).foregroundStyle(Theme.faint).frame(height: 24).padding(.trailing, 4).accessibilityHidden(true)
                    } else {
                        Button { model.ask(state.draft) } label: {
                            Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.onAction)
                                .frame(width: 24, height: 24).background(Theme.action, in: Circle())
                        }.buttonStyle(.plain).accessibilityLabel("Ask question").help("Ask question (Return)")
                            .opacity(canAsk ? 1 : 0.4).disabled(!canAsk)
                    }
                }
            }.padding(10)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14))
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(focused ? Theme.ink.opacity(0.35) : Theme.line) }
        }
        .padding(.horizontal, Theme.paneInset - 8).padding(.vertical, 14)
        .onChange(of: state.focusRequest) { _, _ in focused = true }
    }
    private var canAsk: Bool {
        model.isLoaded && !state.asking && !state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// One question and answer with clickable sources.
struct AskExchangeView: View {
    @ObservedObject var model: TranscriptModel
    let exchange: AskExchange
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(exchange.question).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.soft).padding(.trailing, 24)
            if exchange.failed == true {
                Label(exchange.answer, systemImage: "exclamationmark.triangle.fill").font(.system(size: 14)).foregroundStyle(Theme.warning)
            } else if exchange.notFound {
                Text(exchange.answer.isEmpty ? (exchange.scope == .thisMeeting ? "Not in the transcript." : "Not found in your saved meetings.") : exchange.answer)
                    .font(.system(size: 14)).foregroundStyle(Theme.soft)
            } else {
                Text(exchange.answer).font(.system(size: 14)).lineSpacing(4).textSelection(.enabled)
            }
            if !exchange.citations.isEmpty {
                FlowCitations(citations: exchange.citations) { model.openCitation($0) }
            }
        }
    }
}

/// Citation links that wrap onto more lines when needed.
struct FlowCitations: View {
    let citations: [AskCitation]
    let open: (AskCitation) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(citations.prefix(6).enumerated()), id: \.offset) { _, citation in
                Button { open(citation) } label: {
                    Label(citation.label, systemImage: citation.kind == .notes ? "note.text" : "text.alignleft")
                        .lineLimit(1)
                }.buttonStyle(.jump).font(.system(size: 12).monospacedDigit())
                    .help(citation.kind == .notes ? "Open your notes" : "Show this line")
            }
        }
    }
}

/// Earlier questions for this meeting, newest first.
struct AskHistoryPane: View {
    @ObservedObject var model: TranscriptModel
    @ObservedObject var state: AskState
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Questions you asked").font(.system(size: 15, weight: .semibold)).padding(.bottom, 8)
                if state.history.isEmpty {
                    Text("Ask about this meeting, or switch to All meetings to search everything you have saved. Press Command-K to start.")
                        .font(.system(size: 14)).lineSpacing(4).foregroundStyle(Theme.soft)
                }
                ForEach(state.history.reversed()) { exchange in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(exchange.askedAt.formatted(date: .omitted, time: .shortened)) · \(exchange.scope.title)")
                            .font(.system(size: 11)).foregroundStyle(Theme.faint)
                        AskExchangeView(model: model, exchange: exchange)
                    }.padding(.vertical, 14)
                    Hairline()
                }
            }.padding(.horizontal, Theme.paneInset).padding(.vertical, 18)
        }
    }
}
