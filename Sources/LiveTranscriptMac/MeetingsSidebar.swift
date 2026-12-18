import AppKit
import SwiftUI
import TranscriptCore

struct MeetingsSidebar: View {
    @ObservedObject var model: TranscriptModel
    @ObservedObject var calendar: MeetingCalendar
    @ObservedObject var search: MeetingSearchState
    @FocusState private var searchFocused: Bool
    @State private var renamingID: UUID?
    @State private var renameText = ""
    @State private var trashing: MeetingSummary?
    /// The open meeting is marked once, in whichever list shows it first.
    private var openMeetingIsUpcoming: Bool {
        model.meetingEvent.map { event in model.scheduledMeetings.contains { $0.id == event.id } } ?? false
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                Text("Meetings").font(.system(size: 15, weight: .semibold)).tracking(-0.15)
                Spacer()
                if calendar.connected {
                    Menu {
                        ForEach(calendar.calendars) { choice in
                            Toggle(choice.title, isOn: Binding(get: { calendar.selectedIDs.contains(choice.id) }, set: { _ in calendar.toggle(choice.id) }))
                        }
                    } label: { Image(systemName: "calendar").font(.system(size: 13, weight: .medium)) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).tint(Theme.soft).frame(width: 28, height: 28)
                        .help("Choose calendars").accessibilityLabel("Calendars")
                }
                Button { calendar.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.icon)
                    .help("Refresh meetings").accessibilityLabel("Refresh meetings")
            }.padding(.leading, 20).padding(.trailing, 12).padding(.top, 16).padding(.bottom, 10)
            searchField
            if model.connected.settings.usesConnector && !model.isDemo {
                ImportStatus(model: model).padding(.horizontal, 20)
            }
            if !calendar.connected {
                VStack(alignment: .leading, spacing: 8) {
                    if calendar.authorization == .denied || calendar.authorization == .writeOnly {
                        Link("Open Calendar Settings", destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
                            .foregroundStyle(Theme.accent)
                    } else if calendar.authorization != .restricted {
                        Button("Connect Calendar") { Task { await calendar.connect() } }.buttonStyle(ActionButtonStyle(role: .quiet))
                    }
                    Text(calendar.status)
                        .foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
                }.font(.system(size: 12)).padding(.horizontal, 20).padding(.bottom, 12)
            } else if model.scheduledMeetings.isEmpty {
                Text(calendar.status).font(.system(size: 12)).foregroundStyle(Theme.soft).padding(.horizontal, 20).padding(.bottom, 12)
            }
            if !search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                SearchResultsList(model: model, search: search)
            } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if calendar.connected && model.scheduledMeetings.isEmpty {
                        Text("No upcoming meetings.").font(.system(size: 13)).foregroundStyle(Theme.soft).padding(.horizontal, 10).padding(.vertical, 8)
                    }
                    ForEach(model.scheduledMeetings) { event in
                        if startsDay(event) { sectionLabel(MeetingDay.day(event.start)).padding(.top, event.id == model.scheduledMeetings.first?.id ? 8 : 18) }
                        Button { model.selectMeeting(event) } label: {
                            let running = event.start <= Date() && Date() < event.end
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(running ? "Now" : event.start.formatted(date: .omitted, time: .shortened))
                                    .font(.system(size: 12, weight: running ? .semibold : .regular)).monospacedDigit()
                                    .foregroundStyle(running ? Theme.accent : Theme.soft)
                                    .lineLimit(1).frame(width: 58, alignment: .leading)
                                Text(event.title).font(.system(size: 13, weight: .medium)).lineSpacing(2).lineLimit(2).multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }.padding(.horizontal, 10).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(MeetingRowStyle(selected: model.meetingEvent?.id == event.id))
                            .disabled(model.recording || model.starting)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(event.title), \(event.start.formatted(date: .abbreviated, time: .shortened))")
                            .accessibilityAddTraits(model.meetingEvent?.id == event.id ? .isSelected : [])
                    }
                    sectionLabel("Saved").padding(.top, 26)
                    ForEach(model.meetings.filter { $0.hasContent || $0.id == model.session.id }.sorted { $0.updatedAt > $1.updatedAt }) { record in
                        Button { model.selectSavedMeeting(record.id) } label: {
                            let date = record.event?.start ?? record.updatedAt
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(record.title).font(.system(size: 13)).lineSpacing(2).lineLimit(2).multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                                Text(MeetingDay.short(date)).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.faint).fixedSize()
                                    .help(MeetingDay.label(date))
                            }.padding(.horizontal, 10).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(MeetingRowStyle(selected: record.id == model.session.id && !openMeetingIsUpcoming))
                            .disabled(model.recording || model.starting)
                            .accessibilityAddTraits(record.id == model.session.id ? .isSelected : [])
                            .contextMenu {
                                Button("Rename…") { renameText = record.title; renamingID = record.id }
                                Button("Move to Trash…") { trashing = record }
                                    .disabled(record.id == model.session.id && (model.recording || model.starting))
                            }
                    }
                }.padding(.horizontal, 10).padding(.bottom, 20)
            }
            }
            Hairline()
            HStack(spacing: 2) {
                Button { model.reset() } label: { Label("New meeting", systemImage: "plus").font(.system(size: 13, weight: .medium)) }
                    .buttonStyle(.plain).padding(.leading, 4).opacity(model.recording || model.starting || !model.isLoaded ? 0.45 : 1)
                    .disabled(model.recording || model.starting || !model.isLoaded)
                    .help("Save and start a new meeting (Command-N)")
                Spacer()
                SettingsLink { Image(systemName: "gearshape") }.buttonStyle(.icon)
                    .help("Settings (Command-comma)").accessibilityLabel("Settings")
            }.padding(.leading, 16).padding(.trailing, 12).frame(height: 46)
        }.frame(maxHeight: .infinity, alignment: .top).background(Theme.side.ignoresSafeArea())
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in calendar.refresh() }

            .alert("Rename meeting", isPresented: Binding(get: { renamingID != nil }, set: { if !$0 { renamingID = nil } })) {
                TextField("Meeting name", text: $renameText)
                Button("Rename") { if let id = renamingID { model.renameMeeting(id, to: renameText) }; renamingID = nil }
                Button("Cancel", role: .cancel) { renamingID = nil }
            } message: { Text("Leave the name empty to use the calendar title.") }
            .confirmationDialog("Move “\(trashing?.title ?? "")” to the Trash folder?",
                                isPresented: Binding(get: { trashing != nil }, set: { if !$0 { trashing = nil } })) {
                Button("Move to Trash", role: .destructive) { if let id = trashing?.id { model.moveMeetingToTrash(id) }; trashing = nil }
                Button("Cancel", role: .cancel) { trashing = nil }
            } message: { Text("The file moves to the Trash folder inside your meetings folder. You can restore it from Finder.") }
    }
    private func startsDay(_ event: ScheduledMeeting) -> Bool {
        guard let index = model.scheduledMeetings.firstIndex(where: { $0.id == event.id }), index > 0 else { return true }
        return !Calendar.current.isDate(event.start, inSameDayAs: model.scheduledMeetings[index - 1].start)
    }
    private func sectionLabel(_ title: String) -> some View {
        Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.soft)
            .padding(.horizontal, 10).padding(.bottom, 5)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.soft)
            TextField("Search meetings", text: $search.query, prompt: Text("Search meetings").foregroundStyle(Theme.faint)).textFieldStyle(.plain).focused($searchFocused)
                .onExitCommand { search.query = ""; searchFocused = false }
            if !search.query.isEmpty {
                Button { search.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(Theme.faint).help("Clear search").accessibilityLabel("Clear search")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10).frame(height: 32)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(searchFocused ? Theme.accent : Theme.line) }
        .padding(.horizontal, 12).padding(.bottom, 10)
        .help("Search titles, notes, write-ups and transcripts of saved meetings (Shift-Command-F)")
        .onChange(of: search.query) { _, _ in model.runSearch() }
        .onChange(of: search.focusRequest) { _, _ in searchFocused = true }
    }
}

private struct MeetingRowStyle: ButtonStyle {
    let selected: Bool
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(selected ? Theme.accent.opacity(0.14) : Theme.ink.opacity(hovered ? 0.05 : 0),
                        in: RoundedRectangle(cornerRadius: 9))
            .opacity(configuration.isPressed ? 0.65 : 1)
            .onHover { hovered = $0 }
    }
}

/// Dates the way you would say them: "Today, 9:30 AM", "Yesterday, 2:00 PM", "Mon, Dec 21, 12:00 PM".
enum MeetingDay {
    static func label(_ date: Date, now: Date = Date()) -> String {
        day(date, now: now) + ", " + date.formatted(date: .omitted, time: .shortened)
    }
    static func day(_ date: Date, now: Date = Date()) -> String {
        relative(date, now) ?? date.formatted(sameYear(date, now) ? style.weekday(.abbreviated) : style.weekday(.abbreviated).year())
    }
    /// For narrow columns: "Today", "Yesterday", "Dec 11".
    static func short(_ date: Date, now: Date = Date()) -> String {
        relative(date, now) ?? date.formatted(sameYear(date, now) ? style : style.year())
    }
    private static let style = Date.FormatStyle.dateTime.month(.abbreviated).day()
    private static func sameYear(_ date: Date, _ now: Date) -> Bool { Calendar.current.isDate(date, equalTo: now, toGranularity: .year) }
    private static func relative(_ date: Date, _ now: Date) -> String? {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        return [-1: "Yesterday", 0: "Today", 1: "Tomorrow"][days]
    }
}

/// Matches across saved meetings, grouped under each meeting, with the matched words in bold.
struct SearchResultsList: View {
    @ObservedObject var model: TranscriptModel
    @ObservedObject var search: MeetingSearchState
    var body: some View {
        let groups = Dictionary(grouping: search.hits, by: \.meetingID)
        let order = search.hits.map(\.meetingID).reduce(into: [UUID]()) { if !$0.contains($1) { $0.append($1) } }
        let terms = MeetingSearchIndex.tokens(search.query)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                if search.hits.isEmpty {
                    Text("No saved meeting matches.").font(.system(size: 13)).foregroundStyle(Theme.soft).padding(.vertical, 12).padding(.horizontal, 10)
                }
                ForEach(order, id: \.self) { id in
                    let hits = groups[id] ?? []
                    if let first = hits.first {
                        Text(first.meetingTitle).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.soft).lineLimit(1)
                            .padding(.top, 12).padding(.horizontal, 10)
                        ForEach(hits) { hit in
                            Button { model.openSearchHit(hit) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(highlighted(hit.snippet, terms)).font(.system(size: 13)).lineSpacing(2).lineLimit(3).multilineTextAlignment(.leading)
                                    Text("\(hit.kind.title) · \(MeetingDay.label(hit.date))")
                                        .font(.system(size: 11)).foregroundStyle(Theme.faint)
                                }.padding(9).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(MeetingRowStyle(selected: false))
                                .disabled((model.recording || model.starting) && hit.meetingID != model.session.id)
                                .help(hit.meetingID == model.session.id ? "Show in this meeting" : "Open this meeting at the match")
                        }
                    }
                }
            }.padding(.horizontal, 10).padding(.bottom, 20)
        }
    }
    private func highlighted(_ snippet: String, _ terms: [String]) -> AttributedString {
        var text = AttributedString(snippet)
        text.foregroundColor = Theme.soft
        for term in terms where term.count >= 2 {
            for range in TranscriptSearch.ranges(of: term, in: snippet) {
                guard let attributed = Range(range, in: text) else { continue }
                text[attributed].foregroundColor = Theme.ink
                text[attributed].inlinePresentationIntent = .stronglyEmphasized
            }
        }
        return text
    }
}
