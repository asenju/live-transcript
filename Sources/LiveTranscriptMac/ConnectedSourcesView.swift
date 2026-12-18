import SwiftUI
import AppKit
import TranscriptCore

struct SourcesButton: View {
    @ObservedObject var model: TranscriptModel
    @State private var open = false
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Button { open = true } label: {
                    Label(model.connected.settings.enabled ? "Manage sources…" : "Connect sources…", systemImage: "square.stack.3d.up")
                }.disabled(model.recording || model.starting || model.isDemo)
                if model.syncing { ProgressView().controlSize(.small) }
            }
            if model.connected.settings.enabled {
                if model.connected.settings.automaticDaily == true {
                    Text("Daily answers for this meeting: \(model.automaticNotes?.brief(for: model.meetingEvent)?.count ?? 0)")
                        .font(.callout).foregroundStyle(.secondary)
                } else if model.connected.settings.dailyNotes != nil {
                    Text("\(model.dailyCount) daily answers for this meeting · \(model.availableSources) other answers")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("\(model.availableSources) available here · \(model.connected.count) indexed on this Mac")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if let message = model.syncStatus ?? model.connected.notices.first {
                Text(verbatim: message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.sheet(isPresented: $open, onDismiss: { SourceOnboarding.finish() }) {
            ConnectedSourcesView(model: model)
        }
    }
}

struct ConnectedSourcesView: View {
    @ObservedObject var model: TranscriptModel
    var firstLaunch = false
    @Environment(\.dismiss) private var dismiss
    @State private var settings = ConnectedAnswers.Settings()
    @State private var showDailyFolder = false
    @State private var githubSlug = ""
    @State private var key = ""
    @State private var granola = false
    @State private var usesLocalConnector = true
    @State private var issue: String?
    @State private var confirmDisconnect = false
    @State private var accountEmail = ""
    @State private var accountCheck: Task<Void, Never>?
    private var needsAccountCheck: Bool {
        !AppProfile.privateSetup && granola && usesLocalConnector && !model.connected.hasGranolaBinding
    }

    private func choose(_ target: Binding<URL?>) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        panel.prompt = "Choose folder"
        guard panel.runModal() == .OK, let folder = panel.url?.resolvingSymlinksInPath() else { return }
        guard folder.path != "/" else {
            issue = "Choose a dedicated folder instead of the whole disk."
            return
        }
        issue = nil
        target.wrappedValue = folder
    }
    private func source<Content: View>(_ name: String, symbol: String, detail: String, @ViewBuilder action: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(Theme.accent).frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).fontWeight(.semibold)
                Text(detail).foregroundStyle(Theme.soft).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            action()
        }.padding(.vertical, 6)
    }
    private func folder(_ name: String, _ icon: String, _ detail: String, _ selection: Binding<URL?>) -> some View {
        source(name, symbol: icon, detail: detail) {
            if let url = selection.wrappedValue {
                HStack {
                    Button(url.lastPathComponent) { choose(selection) }.help(url.path).lineLimit(1).frame(maxWidth: 135)
                    Button { selection.wrappedValue = nil } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(.plain).help("Disconnect \(name)").accessibilityLabel("Disconnect \(name)")
                }
            } else { Button("Choose folder…") { choose(selection) } }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(firstLaunch ? "Connect your sources" : "Answer sources").font(.title.bold())
            Text("Choose a calendar and at least one answer source for automatic notes.")
                .foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    if settings.dailyNotes == nil {
                        DailySetup(model: model, calendar: model.calendar, settings: $settings)
                    }
                    OfflineAnswerExample()
                    Divider()
                    source("Granola", symbol: "waveform", detail: "Find past replies in matching meetings from the last 90 days.") {
                        Toggle("Use Granola", isOn: $granola).labelsHidden().toggleStyle(.switch)
                    }
                    if granola {
                        Picker("Granola connection", selection: $usesLocalConnector) {
                            Text("Signed-in Codex").tag(true)
                            Text("Personal key").tag(false)
                        }.pickerStyle(.segmented).labelsHidden()
                        if usesLocalConnector {
                            if model.connected.granolaProgress?.completed == nil || model.connected.granolaProgress?.unavailable == true {
                                Text("Sign in to the ChatGPT or Codex desktop app. Connect Granola with that same account, then return here. No API key needed.")
                                    .font(.callout).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
                                Link("Connect Granola in ChatGPT ↗", destination: URL(string: "https://chatgpt.com/plugins/granola")!)
                                    .font(.callout.weight(.medium))
                            }
                            if needsAccountCheck {
                                TextField("Your Granola email", text: $accountEmail)
                                    .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                                Text("Checked once on this Mac before any meetings are read. The email you enter isn’t saved.")
                                    .font(.caption).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
                            }
                            Text("Codex reads meetings you captured. Live Transcript indexes microphone replies to other speakers on this Mac. Sync doesn’t call a model.")
                                .font(.caption).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
                            if let counts = model.connected.granolaCounts {
                                let complete = counts.pending == 0 && counts.failed == 0
                                Label("\(counts.synced) of \(counts.total) transcripts synced",
                                      systemImage: complete ? "checkmark.circle" : counts.pending > 0 ? "arrow.triangle.2.circlepath" : "exclamationmark.circle")
                                    .foregroundStyle(Theme.accent).font(.callout.weight(.medium))
                                if counts.pending > 0 {
                                    ProgressView(value: Double(counts.synced), total: Double(counts.total)).tint(Theme.accent)
                                }
                                if counts.failed > 0 { Text("\(counts.failed) unavailable. Will retry automatically.").font(.caption) }
                                if let stamp = model.connected.granolaProgress?.completed {
                                    Text("Last Granola check \(stamp.formatted(date:.abbreviated, time:.standard))").font(.caption)
                                }
                            }
                        }
                    }
                    if granola && settings.granola == nil && !usesLocalConnector {
                        SecureField("Granola personal API key", text: $key).textFieldStyle(.roundedBorder)
                        Text("When you connect, the key goes into Keychain. Live Transcript uses it only for Granola requests.")
                            .font(.caption).foregroundStyle(Theme.soft)
                    }
                    Divider()
                    folder("Notes", "books.vertical", "Read reusable Markdown and text files in this folder and its subfolders across meetings.", $settings.notes)
                    Divider()
                    Text("Choose folders you can use in every meeting.").font(.caption).foregroundStyle(Theme.soft)
                    Divider()
                    source("Saved meetings", symbol: "clock.arrow.circlepath", detail: "Find replies from your microphone in recent Live Transcript calls.") {
                        Toggle("Use saved meetings", isOn: $settings.history).labelsHidden().toggleStyle(.switch)
                    }
                    Divider()
                    if let remote = settings.repository, !remote.isFileURL {
                        source("GitHub · main", symbol: "chevron.left.forwardslash.chevron.right",
                               detail: "\(remote.path.dropFirst()) · Checks about once a minute, including during calls.") {
                            Button("Disconnect") { settings.repository = nil; githubSlug = "" }
                        }
                    } else {
                        folder("Local Git checkout", "chevron.left.forwardslash.chevron.right",
                               "Read routes and limits from files on this Mac.", $settings.repository)
                        HStack {
                            TextField("owner/repository", text: $githubSlug)
                            Button("Watch main") { settings.repository = GitHubMain.source(githubSlug) }
                                .disabled(GitHubMain.source(githubSlug) == nil)
                        }
                        Text("Watch main over SSH with your existing GitHub access. Downloads a temporary copy on changes. Replaces the local folder.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if settings.repository == model.connected.settings.repository, model.connected.watchesMain {
                        if let message = model.connected.mainStatus {
                            Text(verbatim: message).font(.caption).foregroundStyle(model.connected.mainPending == true ? Theme.warning : Theme.soft)
                        }
                        if let when = model.connected.mainCheckedAt {
                            Text("Last verified \(when.formatted(date: .abbreviated, time: .standard))").font(.caption)
                        }
                    }
                    if settings.automaticDaily != true {
                        Divider()
                        DisclosureGroup("Use an existing daily notes folder", isExpanded: $showDailyFolder) {
                            folder("Daily Meeting Notes", "calendar.badge.clock",
                                   "Use dated files from your own workflow instead of automatic preparation.", $settings.dailyNotes)
                            if settings.dailyNotes != nil && settings.dailyNotes == model.connected.settings.dailyNotes {
                                Text("Daily answers for this meeting: \(model.dailyCount)").font(.caption)
                            }
                        }
                    }
                    if let last = model.connected.lastSync {
                        Divider()
                        Text("Last refresh \(last.formatted(date: .abbreviated, time: .shortened))").font(.callout.weight(.medium))
                        ForEach([PersonalAnswerSource.granolaConnected, .granola, .savedMeeting, .github, .knowledge], id: \.rawValue) { source in
                            let docs = model.connected.visibleDocuments.filter { $0.source == source }
                            if !docs.isEmpty {
                                LabeledContent(source.label, value: "\(docs.reduce(0) { $0 + $1.drafts.count }) answers")
                            }
                        }
                        ForEach(model.connected.notices, id: \.self) { notice in Text(notice).font(.caption).foregroundStyle(Theme.warning) }
                    }
                }.padding(.trailing, 10)
            }
            .disabled(accountCheck != nil)
            Text("Personal and linked answers start hidden. Stop sharing before revealing them. Other meeting content can still be visible.")
                .font(.callout).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
            if firstLaunch {
                Text("Change sources anytime in Settings → Assistant → Answer sources.")
                    .font(.caption).foregroundStyle(Theme.soft)
            }
            if let issue { Text(issue).foregroundStyle(Theme.warning).font(.callout) }
            Divider()
            HStack {
                if accountCheck != nil { ProgressView().controlSize(.small); Text("Checking account…") }
                else if model.syncing { ProgressView().controlSize(.small); Text("Refreshing…") }
                else if model.connected.settings.enabled { Button("Refresh now") { model.refreshSources() } }
                Spacer()
                Button(model.connected.settings.enabled ? "Cancel" : (firstLaunch && !AppProfile.privateSetup ? "Skip setup" : "Not now")) {
                    dismiss()
                }.keyboardShortcut(.cancelAction)
                Button(model.connected.settings.enabled ? "Save changes" : "Connect and sync") {
                    if (settings.granola != nil && (!granola || usesLocalConnector)) ||
                        (settings.usesConnector && (!granola || !usesLocalConnector)) {
                        confirmDisconnect = true
                    } else { apply() }
                }.keyboardShortcut(.defaultAction).disabled(accountCheck != nil || model.recording || model.starting ||
                    (needsAccountCheck && !accountEmail.contains("@")) ||
                    (granola && settings.granola == nil && !usesLocalConnector && key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) ||
                    (!model.connected.settings.enabled && !granola && !settings.enabled))
            }
        }.padding(24).frame(width: 600, height: 580)
        .onAppear {
            settings = model.connected.settings
            showDailyFolder = settings.dailyNotes != nil
            if firstLaunch, !settings.enabled, model.calendar.connected, !model.calendar.selectedIDs.isEmpty {
                settings.automaticDaily = true
            }
            granola = settings.granola != nil || settings.usesConnector
            usesLocalConnector = settings.granola == nil
        }
        .onDisappear {
            accountCheck?.cancel()
            accountCheck = nil
            accountEmail = ""
            key = ""
        }
        .confirmationDialog(granola ? "Switch Granola connections?" : "Disconnect Granola?", isPresented: $confirmDisconnect) {
            Button(granola ? "Remove old imports and switch" : "Disconnect and remove imports", role: .destructive) { apply() }
        } message: {
            Text("This removes synced answers, direct imports and any previous sync key on this Mac. Original meetings, pasted copies and the connection in Codex stay intact.")
        }
        .privateSheet()
    }

    private func apply() {
        guard accountCheck == nil else { return }
        if settings.automaticDaily == true {
            guard model.calendar.connected, model.calendar.calendars.contains(where: { model.calendar.selectedIDs.contains($0.id) }) else {
                issue = "Choose a calendar for daily notes or turn off daily preparation."
                return
            }
            guard granola || settings.history || settings.repository != nil || settings.notes != nil || settings.importedMeetings == true else {
                issue = "Add an answer source or turn off daily preparation."
                return
            }
        }
        guard settings.separateDailyFolder else {
            issue = "Choose a Daily Meeting Notes folder separate from Notes and GitHub. They can’t contain each other."
            return
        }
        guard needsAccountCheck else { save(); return }
        issue = nil
        let email = accountEmail
        accountCheck = Task { @MainActor in
            defer { accountCheck = nil }
            do {
                let account = try await GranolaBackground.verify(email: email)
                try Task.checkCancellation()
                guard needsAccountCheck else { return }
                save(verifiedGranola: account)
            } catch is CancellationError {
                return
            } catch GranolaConnector.Failure.accountChanged {
                issue = "The connected account doesn’t match. Check your Granola email and the account signed in on this Mac."
            } catch GranolaConnector.Failure.notInstalled {
                issue = "Install the ChatGPT or Codex desktop app in Applications, then sign in and try again."
            } catch {
                issue = "Couldn’t verify Granola. Check your desktop sign-in and Granola connection, then try again."
            }
        }
    }

    private func save(verifiedGranola: Data? = nil) {
        var next = settings
        var added: UUID?
        do {
            next.granolaViaCodex = granola && usesLocalConnector ? true : nil
            if !granola || usesLocalConnector { next.granola = nil }
            else if next.granola == nil {
                added = try GranolaSync.connect(key: key)
                next.granola = added
            }
            if granola && !usesLocalConnector { next.importedMeetings = nil }
            if !granola && (settings.usesConnector || settings.granola != nil) { next.disconnectGranola() }
            try model.configureSources(next, verifiedGranola: verifiedGranola)
            dismiss()
        } catch {
            if let added { try? GranolaSync.disconnect(connection: added) }
            issue = granola && !usesLocalConnector ? "Couldn’t save changes. Check the Granola key and folder access." : "Couldn’t save changes. Check access to your local files."
        }
    }
}
