import AppKit
import SwiftUI
import TranscriptCore

/// "My notes" or "Write-up", beside the Transcript and Notes switch.
struct NotesModePicker: View {
    @ObservedObject var state: WriteUpState
    var body: some View {
        PillPicker(title: "Notes view", options: [("notes", "My notes"), ("writeUp", "Write-up")], selection: $state.notesMode)
        .onChange(of: state.notesMode) { _, value in if value == "writeUp" { state.readyNotice = false } }
        .help("Your own notes, or the write-up (Shift-Command-W)")
    }
}

/// The Notes tab: your editable notes, or the write-up.
struct NotesDocument: View {
    @ObservedObject var model: TranscriptModel
    @ObservedObject var state: WriteUpState
    @StateObject private var editor = MarkdownEditorController()
    var body: some View {
        if AppProfile.privateSetup && state.notesMode == "writeUp" {
            WriteUpPane(model: model, state: state)
        } else {
            let editable = !model.isDemo && model.isLoaded
            VStack(spacing: 0) {
                MarkdownFormatBar(editor: editor).disabled(!editable)
                ZStack(alignment: .topLeading) {
                    MarkdownNotesEditor(text: $model.meetingNotes, editable: editable, controller: editor)
                    if model.meetingNotes.isEmpty {
                        // Granola-style prompt: rough notes now, a full write-up afterwards.
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Type notes here to use them in answers during this meeting.")
                            // Verbatim: a literal would render the example Markdown instead of showing it.
                            Text(verbatim: "Markdown works: # Heading, **bold**, *italic*, - list, - [ ] to-do, > quote.")
                        }
                        .font(.system(size: 17)).lineSpacing(6).foregroundStyle(Theme.faint)
                        .padding(.leading, Theme.pageInset).padding(.top, 20).padding(.trailing, Theme.pageInset)
                        .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            }
        }
    }
}

/// Recording-bar note while a write-up is being written, or once it is ready.
struct WriteUpStatusLabel: View {
    @ObservedObject var model: TranscriptModel
    @ObservedObject var state: WriteUpState
    var body: some View {
        if state.generating && !(model.documentTab == "notes" && state.notesMode == "writeUp") {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Writing up your notes…")
            }.foregroundStyle(Theme.soft)
        } else if state.readyNotice {
            Button("Write-up ready") { model.showWriteUp() }.buttonStyle(.jump)
        }
    }
}

struct WriteUpPane: View {
    @ObservedObject var model: TranscriptModel
    @ObservedObject var state: WriteUpState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if let failure = state.failure, !state.generating {
                    HStack(spacing: 10) {
                        Label(failure, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("Try again") { model.writeUpNotes() }.buttonStyle(ActionButtonStyle(role: .quiet))
                    }.font(.system(size: 13))
                }
                if state.generating {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Writing up your notes…").font(.system(size: 14, weight: .medium))
                            Text("Usually under a minute. Recording and notes keep working.").font(.system(size: 12)).foregroundStyle(Theme.soft)
                        }
                    }
                }
                if let writeUp = state.writeUp {
                    content(writeUp).opacity(state.generating ? 0.55 : 1)
                } else if !state.generating {
                    emptyState
                }
            }
            .padding(.horizontal, Theme.pageInset).padding(.vertical, 20).frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Turn your notes into a write-up").font(.serif(26, .medium)).tracking(-0.3)
            Text("Use your notes, the transcript and key moments to summarize the meeting and list decisions, action items and open questions. Your own words stay in dark text; additions from the conversation are grey.")
                .font(.system(size: 15)).lineSpacing(5).foregroundStyle(Theme.soft).frame(maxWidth: 480, alignment: .leading)
            Button("Write up notes") { model.writeUpNotes() }
                .buttonStyle(ActionButtonStyle(role: model.canWriteUp ? .primary : .quiet))
                .disabled(!model.canWriteUp).help("Shift-Command-W")
            if !model.canWriteUp {
                Text("Record or type some notes first.").font(.system(size: 13)).foregroundStyle(Theme.soft)
            }
            let items = model.actionItems
            if !items.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    heading("Action items so far").padding(.top, 14)
                    ActionItemRows(model: model, items: items)
                }
            }
        }.padding(.top, 30)
    }

    @ViewBuilder private func content(_ writeUp: MeetingWriteUp) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text("\(writeUp.templateName) · written \(writeUp.generatedAt.formatted(date: .omitted, time: .shortened))")
                .font(.system(size: 12)).foregroundStyle(Theme.soft)
            Spacer()
            Button("Regenerate") { model.writeUpNotes() }.buttonStyle(.jump).disabled(state.generating || !model.canWriteUp || model.isDemo)
                .help("Write the notes again from the current transcript and notes")
            Menu("Copy") {
                Button("Copy as Markdown") { model.copyWriteUpMarkdown() }
                Button("Copy follow-up email") { model.copyFollowUpEmail() }.disabled(writeUp.followUpEmail == nil)
                Button("Copy action items") { model.copyActionItems() }.disabled(model.actionItems.isEmpty)
            }.menuStyle(.borderlessButton).fixedSize().padding(.leading, 8)
        }.font(.system(size: 12)).padding(.bottom, -10)
        if !writeUp.summary.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(writeUp.summary).font(.serif(20)).lineSpacing(7).textSelection(.enabled)
                citations(writeUp.summarySegmentIDs)
            }
        }
        ForEach(writeUp.sections) { section in itemList(section.title, section.items) }
        itemList("Decisions", writeUp.decisions)
        let items = model.actionItems
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                heading("Action items")
                ActionItemRows(model: model, items: items)
            }
        }
        itemList("Open questions", writeUp.openQuestions)
        if let email = writeUp.followUpEmail {
            DisclosureGroup("Follow-up email draft") {
                VStack(alignment: .leading, spacing: 10) {
                    Text(email.subject).font(.system(size: 14, weight: .semibold)).textSelection(.enabled)
                    Text(email.body).font(.system(size: 14)).lineSpacing(5).textSelection(.enabled)
                    Button("Copy email") { model.copyFollowUpEmail() }.buttonStyle(ActionButtonStyle(role: .quiet))
                }.padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
            }.font(.system(size: 14, weight: .medium))
        }
        Text("Dark text comes from your notes; grey text was added from the conversation. Click a time to see the line.")
            .font(.system(size: 12)).foregroundStyle(Theme.faint)
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 15, weight: .semibold)).tracking(-0.15)
    }

    @ViewBuilder private func itemList(_ title: String, _ items: [WriteUpItem]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                heading(title)
                ForEach(items) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("•").foregroundStyle(Theme.faint).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.text).font(.system(size: 15)).lineSpacing(4).textSelection(.enabled)
                                .foregroundStyle(item.origin == .yourNotes ? Theme.ink : Theme.soft)
                            citations(item.segmentIDs)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityHint(item.origin == .yourNotes ? "From your notes" : "Added from the conversation")
                }
            }
        }
    }

    @ViewBuilder private func citations(_ ids: [UUID]) -> some View {
        let segments = ids.prefix(4).compactMap { model.session.segment(withID: $0) }
        if !segments.isEmpty {
            HStack(spacing: 8) {
                ForEach(segments) { segment in
                    Button(segment.timestamp.formatted(date: .omitted, time: .shortened)) { model.showSegment(segment.id) }
                        .buttonStyle(.jump).font(.system(size: 12).monospacedDigit())
                        .help("Show this line in the transcript")
                }
            }
        }
    }
}

/// Write-up action items and live commitments, with saved ticks.
struct ActionItemRows: View {
    @ObservedObject var model: TranscriptModel
    let items: [ActionItem]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                HStack(alignment: .top, spacing: 10) {
                    Button { model.toggleActionItem(item.id) } label: {
                        Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 17, weight: .light)).foregroundStyle(item.done ? Theme.accent : Theme.faint)
                            .frame(width: 24, height: 24).contentShape(Rectangle())
                    }.buttonStyle(.plain).padding(.leading, -3).help(item.done ? "Mark as not done" : "Mark as done")
                        .accessibilityLabel(item.done ? "Mark as not done" : "Mark as done").accessibilityValue(item.text)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.text).font(.system(size: 15)).lineSpacing(4).textSelection(.enabled)
                            .foregroundStyle(item.done || item.origin == .transcript ? Theme.soft : Theme.ink)
                            .strikethrough(item.done, color: Theme.soft)
                        HStack(spacing: 8) {
                            if let owner = item.owner { Text(owner) }
                            if let due = item.due { Text(due) }
                            if item.detectedLive == true { Text("Said in the meeting") }
                            if let id = item.segmentIDs.first, let segment = model.session.segment(withID: id) {
                                Button(segment.timestamp.formatted(date: .omitted, time: .shortened)) { model.showSegment(id) }
                                    .buttonStyle(.jump).monospacedDigit()
                            }
                        }.font(.system(size: 12)).foregroundStyle(Theme.soft)
                    }.padding(.top, 2)
                }.padding(.vertical, 8)
                if item.id != items.last?.id { Hairline().padding(.leading, 31) }
            }
        }
    }
}
