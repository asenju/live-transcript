import SwiftUI
import TranscriptCore

struct VocabularySection: View {
    @ObservedObject var model: TranscriptModel
    @State private var draft = ""
    @State private var failed = false
    @State private var loaded = false
    @State private var expanded = false
    @Environment(\.controlActiveState) private var active

    var body: some View {
        Section("Vocabulary") {
            Button(expanded ? "Hide vocabulary" : "Edit vocabulary") { expanded.toggle() }
            if !expanded {
                caption("Teach Live Transcript which words mean the same thing. Stop sharing your screen before opening.")
            } else {
                if model.vocabularyReadError {
                    caption("Couldn’t read vocabulary.txt. The original file is unchanged. Check the file and reopen the app.")
                } else {
                    caption("Put equivalent phrases on one line, separated by commas. For example, “setup cost, onboarding fee”. Put a name on its own line to help speech recognition.")
                    TextEditor(text: $draft)
                        .font(.body).frame(minHeight: 84)
                        .accessibilityLabel("Personal vocabulary")
                        .onAppear {
                            draft = model.vocabularyText
                            loaded = true
                            model.refreshVocabularySuggestions()
                        }
                        .onChange(of: model.vocabularyText) { _, text in
                            if text != draft { draft = text }
                        }
                        .onDisappear { save() }
                        .task(id: draft) {
                            do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
                            save()
                        }
                    if failed {
                        caption("Couldn’t save this change. Check for duplicate groups, long entries or a full list. The previous list is still in use.")
                    } else if draft != model.vocabularyText {
                        caption("Saving changes…")
                    } else {
                        caption("Saved on this Mac. Speech hints update on the next recording.")
                    }
                    if !model.vocabularySuggestions.isEmpty {
                        caption("From this meeting. Your reply resembled a saved answer. Only pair terms you use interchangeably across meetings.")
                        ForEach(model.vocabularySuggestions) { item in
                            HStack {
                                Text(verbatim: "“\(item.heard)” and “\(item.saved)”")
                                Spacer()
                                Button("Treat as the same") { failed = !model.acceptVocabularySuggestion(item) }
                                Button("Dismiss") { model.dismissVocabularySuggestion(item) }.buttonStyle(.link)
                            }
                            .disabled(draft != model.vocabularyText)
                        }
                    }
                }
            }
        }
        .onChange(of: active) { _, state in if state != .key { expanded = false } }
        .onChange(of: model.session.id) { _, _ in expanded = false }
    }

    private func save() {
        guard loaded else { return }
        failed = !model.setVocabulary(draft)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
