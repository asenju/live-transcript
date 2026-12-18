import SwiftUI
import TranscriptCore

/// Aggregate counters only. No questions, project labels, source paths or meeting identifiers.
enum PersonalMetrics {
    static func value(_ key: String) -> Int { UserDefaults.standard.integer(forKey: "privateAnswers." + key) }
    static func count(_ key: String, by count: Int = 1) {
        UserDefaults.standard.set(value(key) + count, forKey: "privateAnswers." + key)
    }
}

extension PersonalAnswerSource {
    var label: String {
        switch self {
        case .granola: "Granola import"
        case .granolaConnected: "Granola"
        case .manual: "Transcript"
        case .savedMeeting: "Saved meeting"
        case .github: "Code"
        case .astra: "Astra selection"
        case .knowledge: "Reference notes"
        }
    }
}

struct PersonalSource: View {
    let draft: PersonalAnswerDraft
    var edited = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            let date = draft.date?.formatted(date: .abbreviated, time: .omitted) ?? "Date unknown"
            let person = draft.source == .github ? "Source code" : draft.speaker ?? "Speaker unknown"
            let sourceLabel = draft.source == .github ? (draft.title.contains(" · GitHub main · ") ? "GitHub main" : "Local checkout") : draft.source.label
            Text(verbatim: "\(sourceLabel) · \(date) · \(person)" + (draft.partial ? " · Excerpt" : "") + (edited ? " · Edited" : ""))
                .foregroundStyle(.secondary)
            if draft.source == .github, let marker = draft.title.range(of: " · GitHub main · ") {
                let revision = draft.title[marker.upperBound...].prefix(10)
                Text(verbatim: String(draft.title[..<marker.lowerBound]) + " · " + revision)
                    .fontWeight(.medium).help(draft.title)
            } else {
                Text(verbatim: draft.title).fontWeight(.medium)
            }
            if !draft.lines.isEmpty {
                Text("Lines " + draft.lines.map(String.init).joined(separator: ", ")).foregroundStyle(.secondary)
            }
            Text(verbatim: draft.excerpt).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }.font(.callout)
    }
}

struct PersonalAnswerDetail: View {
    @ObservedObject var model: TranscriptModel
    let reply: PersonalReply
    let gaps: [String]
    let interim: Bool
    @State private var rated = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let pending = interim && reply.text == nil && gaps.isEmpty && reply.caveat == nil
            Text(pending ? "Listening…" : reply.label + (interim ? " · Preview" : " · Private")).font(.callout.weight(.semibold))
            if let caveat = reply.caveat { Text(caveat).foregroundStyle(Theme.warning) }
            else if let info = reply.saved.compactMap({ $0.syncInfo }).first { Text(info).foregroundStyle(.secondary) }
            ForEach(gaps, id: \.self) { gap in
                Text(verbatim: "Needs confirmation · " + gap).font(.callout).foregroundStyle(.secondary)
            }
            DisclosureGroup("Sources") {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(reply.current) { note in
                        Text(verbatim: note.title + (note.line.map { " · line \($0)" } ?? "")).font(.caption)
                    }
                    ForEach(reply.saved) { item in
                        PersonalSource(draft: item.draft, edited: item.edited)
                        if item.syncInfo != nil {
                            Button("Exclude from future answers") { model.excludeSourceAnswer(item.draft) }.buttonStyle(.link)
                        }
                    }
                }.padding(.top, 6)
            }
            if !interim, reply.text != nil, model.recording {
                if rated { Text("Feedback saved on this Mac").foregroundStyle(.secondary) }
                else {
                    HStack {
                        if reply.saved.contains(where: { $0.meetingID != model.session.id && reply.current.isEmpty }) {
                            Button("Reused and saved time") { PersonalMetrics.count("usefulReuse"); rated = true }
                        }
                        Button("Wrong suggestion") { PersonalMetrics.count("wrong"); rated = true }
                    }.buttonStyle(.link)
                }
            }
        }.font(.callout)
    }
}

struct PersonalLibraryButton: View {
    @ObservedObject var model: TranscriptModel
    @State private var show = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { show = true } label: {
                Label("Personal answers…", systemImage: "lock.doc")
            }.buttonStyle(ActionButtonStyle(role: .quiet))
            Text(model.personalIssue ?? "\(model.personalAnswers.count) saved · Stop sharing before opening")
                .font(.callout).foregroundStyle(.secondary)
        }.sheet(isPresented: $show) {
            PersonalLibraryView(model: model, meeting: model.session.id).privateSheet()
        }
    }
}

private struct PersonalLibraryView: View {
    @ObservedObject var model: TranscriptModel
    let meeting: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var title = ""
    @State private var date = Date()
    @State private var dated = false
    @State private var project = ""
    @State private var source: PersonalAnswerSource = .granola
    @State private var drafts = [PersonalAnswerDraft]()
    @State private var openAll = false
    @State private var manualLines = ""
    @State private var manualQuestion = ""
    @State private var issue = ""
    @State private var astra = false
    @State private var editItem: PersonalAnswer?
    @State private var task: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var reviewSince: Date?

    private var sourceTitle: String { title.isEmpty ? source.label : title }
    private var valid: Bool { meeting == model.session.id && !model.isDemo }
    private var scope: String { model.personalProject ?? "This meeting only" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Personal answers").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("Saved answers stay out of meeting exports and the overlay. Close this window before sharing your screen.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            scopeView
            if let message = model.personalIssue { Text(message).foregroundStyle(Theme.warning) }
            if !issue.isEmpty { Text(issue).foregroundStyle(Theme.warning).textSelection(.enabled) }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    AnswerSourcesView(model: model, onImport: { results in
                        guard valid else { return }
                        reset(); accept(results)
                    }, onDisconnect: {
                        reset()
                        var settings = model.connected.settings
                        let hasSync = settings.granola != nil || settings.usesConnector
                        if hasSync || settings.importedMeetings == true {
                            settings.disconnectGranola()
                            try model.configureSources(settings)
                        }
                        if !hasSync { try model.changePersonalAnswers { try $0.disconnectGranola() } }
                        if model.personalIssue != nil { throw CocoaError(.fileWriteUnknown) }
                    }).disabled(!drafts.isEmpty || task != nil)
                    importView
                    if !drafts.isEmpty { review }
                    Divider()
                    saved
                    Text("Forget removes the saved answer and its excerpt. Original files, meetings, Trash, previous exports and approved requests remain.")
                        .font(.caption).foregroundStyle(.secondary)
                    DisclosureGroup("Local feedback") {
                        Text("Reused and saved time: \(PersonalMetrics.value("usefulReuse")) · Wrong suggestions: \(PersonalMetrics.value("wrong")) · Edits: \(PersonalMetrics.value("edits"))")
                        Text("Review time · \(PersonalMetrics.value("reviewSeconds")) s   ·   Astra requests · \(PersonalMetrics.value("astraAttempts"))")
                        Text("Count only answers that saved more time on a later call than review took. Sharing is off.")
                    }.font(.caption)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 10)
            }
        }
        .padding(22).frame(minWidth: 580, idealWidth: 640, minHeight: 520, idealHeight: 680)
        .onChange(of: model.session.id) { _, _ in dismiss() }
        .onDisappear { reset() }
        .sheet(isPresented: $astra) {
            AstraReviewView(text: text, directory: model.personalDirectory) { answers in
                guard valid else { return }
                let lines = AstraImport.lines(text)
                let suggestions = answers.map { item in
                    PersonalAnswerDraft(question: item.question, answer: item.answer,
                        excerpt: item.supportingLines.map { lines[$0 - 1] }.joined(separator: "\n"),
                        title: sourceTitle, source: .astra, lines: item.supportingLines,
                        date: dated ? date : nil, speaker: item.speaker, partial: true, isOpen: item.needsConfirmation)
                }
                PersonalMetrics.count("astraReviews")
                accept(suggestions)
            }.privateSheet()
        }
        .sheet(item: $editItem) { item in
            AnswerEditor(draft: item.draft) { q, a in
                if mutate({ try $0.edit(item.id, question: q, answer: a) }) {
                    PersonalMetrics.count("edits")
                    editItem = nil
                }
            }
        }
    }

    private var scopeView: some View {
        HStack {
            Menu {
                Button("This meeting only") { select(nil) }
                ForEach(model.personalProjects, id: \.self) { choice in Button(choice) { select(choice) } }
            } label: { Text(verbatim: scope) }.frame(maxWidth: 230)
            TextField("New project or customer", text: $project)
            Button("Use project") { select(project) }
                .disabled(project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.disabled(!drafts.isEmpty || task != nil)
    }

    @ViewBuilder private var importView: some View {
        if drafts.isEmpty {
            HStack {
                Text("Paste transcript").font(.headline)
                Spacer()
                Menu("Use saved meeting…") {
                    ForEach(model.meetings) { item in
                        Button(item.title) {
                            guard let record = model.records[item.id] else { return }
                            reset()
                            source = .savedMeeting; title = item.title
                            let segments = item.id == meeting ? model.session.segments : record.session.segments
                            if let first = segments.first { date = first.timestamp; dated = true }
                            text = segments.map { SpeakerSide.from(source: $0.source).shortLabel + ": " + $0.text }.joined(separator: "\n")
                            extract()
                        }
                    }
                }.fixedSize()
            }
            HStack {
                Picker("From", selection: $source) {
                    Text("Granola").tag(PersonalAnswerSource.granola)
                    Text("Other").tag(PersonalAnswerSource.manual)
                    if source == .savedMeeting { Text("Saved meeting").tag(PersonalAnswerSource.savedMeeting) }
                }.frame(width: 168)
                TextField("Source title", text: $title)
                Toggle("Date", isOn: $dated)
                if dated { DatePicker("Date", selection: $date, displayedComponents: .date).labelsHidden() }
            }
            TextEditor(text: $text).font(.body.monospaced()).frame(height: 104)
                .border(Color.secondary.opacity(0.2)).textSelection(.enabled)
            HStack {
                Button("Find answers") { extract() }.disabled(task != nil || text.isEmpty)
                Button("Review with Astra…") { astra = true }.disabled(text.isEmpty || task != nil)
                if task != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("Discard import") { reset() }
            }
            Text("Use speaker labels, one turn per line. Pasted material is marked as an excerpt. Only kept answers and supporting lines survive closing this window.")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Choose reply lines yourself") {
                VStack(alignment: .leading) {
                    if !text.isEmpty {
                        ScrollView {
                            let rows = PersonalAnswerLibrary.sourceLines(text)
                            LazyVStack(alignment: .leading) {
                                ForEach(rows.indices, id: \.self) { i in Text(verbatim: "\(i + 1)  " + rows[i]).textSelection(.enabled) }
                            }.font(.caption)
                        }.frame(height: 102)
                    }
                    TextField("Question", text: $manualQuestion)
                    HStack {
                        TextField("Reply lines, e.g. 3, 5", text: $manualLines)
                        Button("Review selection") { chooseLines() }
                    }
                }
            }
        } else {
            Button("Discard remaining suggestions") { reset() }
        }
    }

    @ViewBuilder private var review: some View {
        Text("Review for \(scope) · \(drafts.count)").font(.headline)
        ForEach(Array(drafts.prefix(openAll ? drafts.count : 3))) { draft in
            ReviewAnswer(draft: draft, onKeep: { changed in
                var saved = draft
                saved.question = changed.question
                saved.answer = changed.answer
                let revised = saved != draft
                guard mutate({ store in
                    _ = try store.keep(saved, meetingID: meeting, project: model.personalProject, edited: revised)
                }) else { return }
                if revised { PersonalMetrics.count("edits") }
                PersonalMetrics.count("kept." + draft.source.rawValue)
                discard(draft.id)
            }, onSkip: { discard(draft.id) })
        }
        if drafts.count > 3 { Button(openAll ? "Show first three" : "Show all \(drafts.count)") { openAll.toggle() } }
    }

    @ViewBuilder private var saved: some View {
        Text("Available in this meeting · \(model.personalAnswers.count)").font(.headline)
        ForEach(model.personalAnswers) { item in
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: item.draft.question).fontWeight(.semibold)
                Text(verbatim: item.draft.answer).textSelection(.enabled)
                DisclosureGroup("Source · \(item.project ?? "This meeting only")") {
                    PersonalSource(draft: item.draft, edited: item.edited)
                }
                HStack {
                    Button("Edit") { editItem = item }
                    if item.project != nil {
                        Button("Restrict to this meeting") { mutate { try $0.restrict(item.id, to: meeting) } }
                    } else if let project = model.personalProject {
                        Button("Use in " + project) { mutate { try $0.useInSelectedProject(item.id, from: meeting) } }
                    }
                    Button("Forget", role: .destructive) {
                        reset()
                        mutate { try $0.forget(item.id) }
                    }
                }.controlSize(.small)
            }.padding(12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func select(_ project: String?) {
        if mutate({ try $0.setProject(project, for: meeting) }) { self.project = "" }
    }
    @discardableResult private func mutate(_ change: (inout PersonalAnswerLibrary) throws -> Void) -> Bool {
        guard valid else { return false }
        do { try model.changePersonalAnswers(change); issue = ""; return true }
        catch { issue = "Couldn’t save that change. Check the source, scope and answer, then try again."; return false }
    }
    private func reset() {
        task?.cancel(); task = nil; generation = UUID()
        drafts = []; openAll = false; text = ""; title = ""; source = .granola; dated = false
        manualQuestion = ""; manualLines = ""; issue = ""; reviewSince = nil
    }
    private func accept(_ results: [PersonalAnswerDraft]) {
        drafts = results; openAll = false; reviewSince = Date()
        issue = results.isEmpty ? "No clear reply found. Check speaker labels or choose the reply lines yourself." : ""
    }
    private func extract() {
        task?.cancel()
        let batch = UUID(), raw = text, name = sourceTitle, kind = source, time = dated ? date : nil
        generation = batch
        task = Task {
            let results = await Task.detached(priority: .utility) {
                PersonalAnswerLibrary.extract(raw, title: name, source: kind, date: time, partial: true)
            }.value
            guard !Task.isCancelled, valid, batch == generation else { return }
            task = nil
            guard raw == text else { issue = "Text changed. Find answers again."; return }
            accept(results)
        }
    }
    private func chooseLines() {
        let tokens = manualLines.split(separator: ",")
        let lines = tokens.compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard tokens.count == lines.count, let result = PersonalAnswerLibrary.selected(text, lines: lines,
            question: manualQuestion, title: sourceTitle, source: source, date: dated ? date : nil) else {
            issue = "Select the lines of one answer and supply its question."; return
        }
        accept([result])
    }
    private func discard(_ id: UUID) {
        drafts.removeAll { $0.id == id }
        if drafts.isEmpty {
            if let reviewSince { PersonalMetrics.count("reviewSeconds", by: max(0, Int(Date().timeIntervalSince(reviewSince)))) }
            reset()
        }
    }
}

private struct ReviewAnswer: View {
    let draft: PersonalAnswerDraft
    let onKeep: (PersonalAnswerDraft) -> Void
    let onSkip: () -> Void
    @State private var changed: PersonalAnswerDraft?
    @State private var editing = false

    var body: some View {
        let current = changed ?? draft
        VStack(alignment: .leading, spacing: 7) {
            Text(verbatim: current.question).fontWeight(.semibold)
            if current.isOpen { Text("Open question · Needs confirmation").foregroundStyle(.secondary) }
            else { Text(verbatim: current.answer).textSelection(.enabled) }
            DisclosureGroup("Supporting lines") { PersonalSource(draft: draft) }
            HStack {
                Button("Keep") { onKeep(current) }.disabled(current.isOpen || current.answer.isEmpty)
                Button("Edit") { editing = true }
                Button("Skip") { onSkip() }
            }
        }.padding(12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .sheet(isPresented: $editing) {
            AnswerEditor(draft: current) { q, a in
                var next = current
                next.question = q; next.answer = a; next.isOpen = false
                changed = next; editing = false
            }
        }
    }
}

private struct AnswerEditor: View {
    let draft: PersonalAnswerDraft
    let save: (String, String) -> Void
    @State private var question = ""
    @State private var answer = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit saved wording").font(.headline)
            TextField("Question", text: $question)
            TextEditor(text: $answer).frame(height: 100)
            ScrollView { PersonalSource(draft: draft) }.frame(maxHeight: 140)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") { save(question, answer) }.disabled(question.isEmpty || answer.isEmpty)
            }
        }.padding().frame(width: 480)
        .onAppear { question = draft.question; answer = draft.answer }
        .privateSheet()
    }
}
