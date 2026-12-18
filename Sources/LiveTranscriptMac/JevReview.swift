import SwiftUI
import TranscriptCore

struct JevConnectionSettings: View {
    @AppStorage(JevNoteService.preference) private var connection = ""
    @State private var key = ""
    @State private var busy = false
    @State private var issue = ""

    var body: some View {
        Section("Jev for unanswered questions") {
            if let id = UUID(uuidString: connection) {
                LabeledContent("Key saved on this Mac") {
                    Button("Remove key") { update(removing: id) }.disabled(busy)
                }
            } else {
                HStack {
                    SecureField("TypeSafe API key", text: $key).privacySensitive()
                    Button("Save in Keychain") { update(removing: nil) }
                        .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                }.disabled(busy)
            }
            Text("Optional. If a local answer is missing or incomplete, choose Check with Jev in Q&A. You review the question and select the text to send. TypeSafe may bill your account.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !issue.isEmpty { Text(issue).font(.caption).foregroundStyle(.red) }
        }.onDisappear { key = "" }
    }

    private func update(removing id: UUID?) {
        guard !busy else { return }
        let input = key
        key = ""; busy = true; issue = ""
        Task { @MainActor in
            defer { busy = false }
            do {
                if let id {
                    try await JevNoteService.shared.remove(id)
                    connection = ""
                } else {
                    let saved = try await JevNoteService.shared.save(input)
                    connection = saved.uuidString
                }
            } catch { issue = "Couldn’t update Keychain. Check the key and Keychain permissions." }
        }
    }
}

extension TranscriptModel.LiveHint {
    var canCheckWithJev: Bool {
        guard !interim, !waitingForSpeech, !drafting, !text.isEmpty else { return false }
        if !unanswered.isEmpty { return true }
        if let personal { return personal.text == nil }
        return readyText == nil
    }
}

/// This snapshot belongs to the window, not the saved meeting. A new speaker
/// must not change the question or passages while someone reviews them.
struct JevReview: Identifiable {
    let id = UUID()
    let meeting: UUID
    let connection: UUID
    let question: String
    let notes: [MeetingNoteSource]
    let truncated: Bool

    init(meeting: UUID, connection: UUID, question: String, typedNotes: String) {
        self.meeting = meeting
        self.connection = connection
        self.question = question
        // No prep documents, linked passages, transcript context or account history.
        self.notes = MeetingNoteSource.candidates(prep: MeetingPrep(sessionID: meeting), notes: typedNotes)
            .filter { $0.isMeetingNotes }
        self.truncated = typedNotes.count > 8000
    }
}

struct JevReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(JevNoteService.preference) private var connection = ""
    let review: JevReview
    @State private var question: String
    @State private var selected = Set<String>()
    @State private var extra = ""
    @State private var work: Task<Void, Never>?
    @State private var message = ""
    @State private var result: (text: String, source: String)?

    init(review: JevReview) {
        self.review = review
        _question = State(initialValue: review.question)
    }

    private var choices: [(text: String, source: String)] {
        var items = review.notes.filter { selected.contains($0.id) }.map { note in
            (text: note.text, source: "Notes" + (note.line.map { " · line " + String($0) } ?? ""))
        }
        if !extra.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append((text: extra, source: "Text you added"))
        }
        return items
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Check with Jev", systemImage: "text.magnifyingglass").font(.title2.bold())
            if let result {
                Text(question).font(.headline).textSelection(.enabled)
                ScrollView {
                    Text(result.text).font(.title3).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(result.source).foregroundStyle(.secondary)
                Text("This passage may answer only part of your question. Check it before you reply.")
                    .font(.callout)
            } else {
                Text("TypeSafe receives the question and only the passages you choose below. If Jev finds a match, it checks that passage again against the question. Your account may be charged for up to two requests.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                selection.disabled(work != nil)
            }
            if !message.isEmpty { Text(message).font(.callout).foregroundStyle(.secondary) }
            Divider()
            HStack {
                if work != nil { ProgressView().controlSize(.small); Text("Checking notes…") }
                Spacer()
                Button(result == nil ? "Cancel" : "Done") { close() }.keyboardShortcut(.cancelAction)
                if result == nil {
                    Button("Send to TypeSafe") { submit() }
                        .buttonStyle(.borderedProminent)
                        .disabled(work != nil || preview == nil)
                }
            }
        }
        .padding(22).frame(width: 520, height: 510)
        .privateSheet()
        .onChange(of: connection) { _, value in if UUID(uuidString: value) != review.connection { close() } }
        .onDisappear { work?.cancel() }
    }

    private var selection: some View {
        VStack(alignment: .leading, spacing: 9) {
            TextField("Question", text: $question, axis: .vertical)
                .lineLimit(1...3).textFieldStyle(.roundedBorder)
            if !review.notes.isEmpty {
                HStack {
                    Text("Choose passages from Notes").fontWeight(.medium)
                    Spacer()
                    Button(selected.count == review.notes.count ? "Clear" : "Select all") {
                        selected = selected.count == review.notes.count ? [] : Set(review.notes.map(\.id))
                        message = ""
                    }.buttonStyle(.link)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(review.notes) { note in
                            Toggle(isOn: Binding(get: { selected.contains(note.id) }, set: { on in
                                if on { selected.insert(note.id) } else { selected.remove(note.id) }
                                message = ""
                            })) {
                                Text(note.text).fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.toggleStyle(.checkbox)
                        }
                    }.padding(4)
                }
                if review.truncated { Text("Showing the first 8,000 characters of Notes.").font(.caption) }
            }
            TextField("Paste a passage to check", text: $extra, axis: .vertical)
                .lineLimit(2...5).textFieldStyle(.roundedBorder)
            if choices.isEmpty {
                Text("Select or paste text you’re allowed to share.").font(.callout)
            } else if preview == nil {
                Text("Use a question of up to 3,000 characters and up to 24 passages totaling 8,000 characters.").font(.caption)
            }
            if review.notes.isEmpty { Spacer() }
        }
        .onChange(of: question) { message = "" }
        .onChange(of: extra) { message = "" }
    }

    private var preview: JevNoteCheck? {
        JevNoteCheck(question: question, passages: choices.map(\.text))
    }

    private func close() {
        work?.cancel()
        dismiss()
    }

    private func submit() {
        guard work == nil, let preview, UUID(uuidString: connection) == review.connection else { return }
        let snapshot = choices
        message = ""
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let index = try await JevNoteService.shared.check(preview, connection: review.connection)
                try Task.checkCancellation()
                guard UUID(uuidString: connection) == review.connection else { return }
                if let index { result = snapshot[index] }
                else { message = "Jev couldn’t verify an answer in the selected text." }
            } catch is CancellationError { return }
            catch JevCheckError.key { message = "Couldn’t read your Jev key. Check Settings → Assistant." }
            catch JevCheckError.rejected { message = "TypeSafe declined this key. Check your access in Settings → Assistant." }
            catch { message = "Couldn’t verify a reply from Jev. Your request may have been billed." }
        }
    }
}
