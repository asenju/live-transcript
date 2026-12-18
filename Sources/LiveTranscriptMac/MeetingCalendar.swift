import EventKit
import SwiftUI
import TranscriptCore

@MainActor final class MeetingCalendar: ObservableObject {
    struct CalendarChoice: Identifiable { var id: String; var title: String }
    @Published private(set) var meetings: [ScheduledMeeting] = []
    @Published private(set) var calendars: [CalendarChoice] = []
    @Published private(set) var status = "Connect Calendar to see upcoming meetings"
    @Published private(set) var authorization = EKAuthorizationStatus.notDetermined
    @Published private(set) var connected = false
    @Published private(set) var selectedIDs: Set<String> = []
    @Published private(set) var checkedAt: Date?
    var collectDaily = false
    var matchGranolaInvites = false
    private(set) var dailyEvents = [ScheduledMeeting]()
    private(set) var dailyQuestions = [String: [String]]()
    var didRefresh: (() -> Void)?
    private lazy var store = EKEventStore()
    private var observer: NSObjectProtocol?
    private var timer: Timer?
    init() {
        selectedIDs = Set(UserDefaults.standard.stringArray(forKey: PreferenceKey.calendarIDs) ?? [])
        if AppProfile.privateSetup || UserDefaults.standard.bool(forKey: PreferenceKey.calendarConnected) {
            observeCalendar()
        }
        refresh()
    }
    private func observeCalendar() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh(timerTick: true) }
        }
    }
    func connect() async {
        do {
            guard try await store.requestFullAccessToEvents() else {
                if AppProfile.privateSetup {
                    refresh()
                } else {
                    authorization = EKEventStore.authorizationStatus(for: .event)
                    status = "Calendar access was denied. You can start a meeting manually."
                }
                return
            }
            if !AppProfile.privateSetup { UserDefaults.standard.set(true, forKey: PreferenceKey.calendarConnected) }
            observeCalendar()
            refresh()
        } catch { status = "Calendar could not connect: \(error.localizedDescription)" }
    }
    func toggle(_ id: String) {
        if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
        UserDefaults.standard.set(Array(selectedIDs), forKey: PreferenceKey.calendarIDs)
        refresh()
    }
    func refresh(timerTick: Bool = false) {
        defer { didRefresh?() }
        let cachedToday = timerTick ? dailyEvents : []
        dailyEvents = []
        dailyQuestions = [:]
        guard AppProfile.privateSetup || UserDefaults.standard.bool(forKey: PreferenceKey.calendarConnected) else { return }
        authorization = EKEventStore.authorizationStatus(for: .event)
        guard authorization == .fullAccess else {
            connected = false
            meetings = []
            calendars = []
            checkedAt = nil
            switch authorization {
            case .denied, .writeOnly:
                status = "Allow Live Transcript full access in System Settings → Privacy & Security → Calendars. You can also start a meeting manually."
            case .restricted:
                status = "Calendar access is restricted on this Mac. You can start a meeting manually."
            default:
                status = "Connect Calendar to see upcoming meetings."
            }
            return
        }
        connected = true
        let available = store.calendars(for: .event)
        calendars = available.map { CalendarChoice(id: $0.calendarIdentifier, title: "\($0.title) · \($0.source.title)") }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let selected = available.filter { selectedIDs.contains($0.calendarIdentifier) }
        guard !selected.isEmpty else { meetings = []; status = "Choose a calendar"; checkedAt = Date(); return }
        let now = Date(), start = Calendar.current.startOfDay(for: now)
        let end = Calendar.current.date(byAdding: .day, value: 8, to: start)!
        let events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: selected))
        var seen = Set<String>()
        var recurring = Set<String>()
        var selectedMeetings = events.compactMap { event -> ScheduledMeeting? in
            guard collectDaily || event.endDate > now else { return nil }
            guard !event.isAllDay, event.status != .canceled,
                  event.attendees?.first(where: \.isCurrentUser)?.participantStatus != .declined else { return nil }
            let external = event.calendarItemExternalIdentifier ?? event.calendarItemIdentifier
            let id = ScheduledMeeting.stableID(calendarID: event.calendar.calendarIdentifier, externalID: external,
                occurrence: event.occurrenceDate, recurring: event.hasRecurrenceRules || event.isDetached)
            guard seen.insert(id).inserted else { return nil }
            if collectDaily, Calendar.current.isDate(event.startDate, inSameDayAs: now) {
                dailyQuestions[id] = DailyAutomation.agenda(event.notes ?? "")
            }
            let emails = (event.attendees ?? []).filter { !$0.isCurrentUser }.compactMap { attendee -> String? in
                guard attendee.url.scheme == "mailto" else { return nil }
                return attendee.url.absoluteString.dropFirst(7).removingPercentEncoding
            }
            if event.hasRecurrenceRules || event.isDetached || external.contains("/RID="),
               emails.count == event.attendees?.filter({ !$0.isCurrentUser }).count { recurring.insert(id) }
            return ScheduledMeeting(id: id, title: event.title ?? "Untitled meeting", start: event.startDate,
                end: event.endDate, calendarTitle: event.calendar.title, attendeeEmails: emails,
                sourceEventIDs: [external, external.replacingOccurrences(of: "@google.com", with: ""), event.calendarItemIdentifier, event.eventIdentifier ?? ""],
                meetingAppBundleIdentifier: MeetingAppDetection.preferredBundleIdentifier(in:
                    [event.url?.absoluteString, event.location, event.notes].compactMap { $0 }))
        }.sorted { $0.start < $1.start }
        if collectDaily && matchGranolaInvites {
            // Recheck on store changes or a new day, never scan history on each minute tick.
            let cached = timerTick && checkedAt.map { Calendar.current.isDate($0, inSameDayAs: now) } == true
            let previous = cached ? cachedToday + meetings : []
            var series: [String: [Int]] = [:]
            for i in selectedMeetings.indices {
                let e = selectedMeetings[i]
                guard recurring.contains(e.id), !e.attendeeEmails.isEmpty, let external = e.sourceEventIDs.first,
                      let uid = ScheduledMeeting.googleSeries(external) else { continue }
                if let saved = previous.first(where: { $0.id == e.id && $0.title == e.title && $0.start == e.start &&
                    $0.end == e.end && $0.attendeeEmails == e.attendeeEmails && $0.sourceEventIDs == e.sourceEventIDs &&
                    $0.meetingAppBundleIdentifier == e.meetingAppBundleIdentifier && $0.calendarTitle == e.calendarTitle }) {
                    selectedMeetings[i] = saved
                } else {
                    series[uid, default: []].append(i)
                }
            }
            if !series.isEmpty, let since = Calendar.current.date(byAdding: .day, value: -90, to: now) {
                let history = store.predicateForEvents(withStart: since, end: start, calendars: selected)
                for prior in store.events(matching: history) {
                    guard !prior.isAllDay, prior.status != .canceled, prior.endDate <= start,
                          let external = prior.calendarItemExternalIdentifier, let uid = ScheduledMeeting.googleSeries(external),
                          let indices = series[uid], let original = prior.occurrenceDate, let name = prior.title,
                          let attendees = prior.attendees, !attendees.contains(where: { $0.isCurrentUser && $0.participantStatus == .declined })
                    else { continue }
                    let guests = attendees.filter { !$0.isCurrentUser }
                    guard guests.allSatisfy({ $0.url.scheme == "mailto" }) else { continue }
                    let emails = guests.compactMap { $0.url.absoluteString.dropFirst(7).removingPercentEncoding }
                    guard emails.count == guests.count else { continue }
                    for i in indices where selectedMeetings[i].id.hasPrefix(prior.calendar.calendarIdentifier + "|") {
                        selectedMeetings[i].verifyPriorInvite(external: external, originalStart: original, name: name, guests: emails)
                    }
                }
            }
        }
        if collectDaily { dailyEvents = selectedMeetings.filter { Calendar.current.isDate($0.start, inSameDayAs: now) } }
        meetings = selectedMeetings.filter { $0.end > now }
        checkedAt = now
        status = "From macOS Calendar · next 7 days"
    }
}
