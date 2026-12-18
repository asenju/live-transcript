import AppKit
import Speech
import SwiftUI
import TranscriptCore

struct TranscriptSettings: View {
    @ObservedObject var model: TranscriptModel
    var body: some View {
        TabView {
            RecordingSettingsTab(model: model).tabItem { Label("Recording", systemImage: "mic") }
            TranscriptSettingsTab().tabItem { Label("Transcript", systemImage: "text.alignleft") }
            AssistantSettingsTab(model: model).tabItem { Label("Assistant", systemImage: "bubble.left.and.text.bubble.right") }
            SavingSettingsTab(model: model).tabItem { Label("Saving and Export", systemImage: "externaldrive") }
            DiagnosticsSettingsTab(model: model).tabItem { Label("Diagnostics", systemImage: "waveform.path.ecg") }
        }
        .frame(width: 680, height: 600)
    }
}

private struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

private enum SpeechLanguages {
    /// Locales Apple Speech supports, by display name. Computed once.
    static let all: [(id: String, name: String)] = SFSpeechRecognizer.supportedLocales()
        .map { ($0.identifier.replacingOccurrences(of: "_", with: "-"),
                Locale.current.localizedString(forIdentifier: $0.identifier) ?? $0.identifier) }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}

struct RecordingSettingsTab: View {
    @ObservedObject var model: TranscriptModel
    @AppStorage(PreferenceKey.speechLocale) private var speechLocale = Preferences.defaultSpeechLocale
    @AppStorage(PreferenceKey.pauseBeforeCommit) private var pause = Preferences.defaultPause
    @AppStorage(PreferenceKey.restartInterval) private var restartInterval = Preferences.defaultRestartInterval
    @AppStorage(PreferenceKey.showLevelMeter) private var showLevelMeter = false
    @AppStorage(PreferenceKey.silenceWarning) private var silenceWarning = true
    @AppStorage(PreferenceKey.keepScreenAwake) private var keepScreenAwake = false
    @AppStorage(PreferenceKey.offerAtMeetingStart) private var offerAtMeetingStart = false
    var body: some View {
        Form {
            Section("Audio") {
                Picker("Audio to record", selection: $model.captureMode) {
                    ForEach(SpeechCaptureMode.allCases) { mode in Text(mode.title).tag(mode) }
                }.disabled(model.recording || model.starting)
                Picker("Speech language", selection: $speechLocale) {
                    if !SpeechLanguages.all.contains(where: { $0.id == speechLocale }) {
                        Text(Locale.current.localizedString(forIdentifier: speechLocale) ?? speechLocale).tag(speechLocale)
                    }
                    ForEach(SpeechLanguages.all, id: \.id) { language in Text(language.name).tag(language.id) }
                }.disabled(model.recording || model.starting)
                if model.recording || model.starting {
                    Caption("Stop recording to change the audio or language.")
                }
                Caption("Mac audio includes calls and other audio playing on your Mac. Speech is recognized on this Mac; a language may need a Dictation download first.")
                Link("Open Dictation Settings", destination: RecordingSettings.dictation.url)
            }
            Section("Recognition") {
                LabeledContent("Pause before a line ends") {
                    HStack {
                        Slider(value: $pause, in: Preferences.pauseRange, step: 0.1).frame(width: 180)
                        Text(String(format: "%.1f s", pause)).monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                Caption("Shorter pauses start a new line sooner. Longer pauses keep sentences together. Default 1.6 s.")
                LabeledContent("Restart recognition after") {
                    HStack {
                        Slider(value: $restartInterval, in: Preferences.restartIntervalRange, step: 5).frame(width: 180)
                        Text("\(Int(restartInterval)) s").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                Caption("Apple Speech works in short sessions. The app restarts at the next pause after this time and carries unfinished sentences across. Default 50 s. Changes apply the next time you record.")
            }
            Section("While recording") {
                Toggle("Show input level meter", isOn: $showLevelMeter)
                Toggle("Warn when the microphone is silent", isOn: $silenceWarning)
                Toggle("Keep the screen awake", isOn: $keepScreenAwake)
                    .onChange(of: keepScreenAwake) { _, _ in model.refreshKeepAwake() }
                Caption("Your Mac does not go to sleep during a recording. This also keeps the display on.")
                Toggle("Offer to record when a calendar meeting starts", isOn: $offerAtMeetingStart)
                    .onChange(of: offerAtMeetingStart) { _, _ in model.checkMeetingStartOffer() }
            }
        }.formStyle(.grouped)
    }
}

struct TranscriptSettingsTab: View {
    @AppStorage(PreferenceKey.followAutomatically) private var followAutomatically = true
    @AppStorage(PreferenceKey.textSize) private var textSize = Preferences.defaultTextSize
    @AppStorage(PreferenceKey.compactDensity) private var compact = false
    @AppStorage(PreferenceKey.hideTimestamps) private var hideTimestamps = false
    @AppStorage(PreferenceKey.showMeetingClock) private var showMeetingClock = true
    @AppStorage(PreferenceKey.bookmarks) private var bookmarks = true
    @AppStorage(PreferenceKey.highlightFindMatches) private var highlightFindMatches = true
    var body: some View {
        Form {
            Section("Text") {
                LabeledContent("Text size") {
                    HStack {
                        Slider(value: $textSize, in: Preferences.textSizeRange, step: 1).frame(width: 180)
                        Text("\(Int(textSize)) pt").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                Caption("Use Command-plus and Command-minus to change the size. Command-0 resets it to \(Int(Preferences.defaultTextSize)) pt.")
                Toggle("Compact spacing", isOn: $compact)
                Toggle("Hide timestamps", isOn: $hideTimestamps)
            }
            Section("Behavior") {
                Toggle("Follow new speech automatically", isOn: $followAutomatically)
                Toggle("Show meeting clock", isOn: $showMeetingClock)
                Caption("Elapsed time while recording, and time left in the selected calendar meeting.")
                Toggle("Bookmarks", isOn: $bookmarks)
                Caption("Press Command-B to bookmark the current moment in the transcript.")
                Toggle("Highlight every find match", isOn: $highlightFindMatches)
                Caption("When off, Command-F highlights only the current match.")
            }
        }.formStyle(.grouped)
    }
}

struct AssistantSettingsTab: View {
    @ObservedObject var model: TranscriptModel
    @AppStorage(PreferenceKey.speechTerms) private var speechTerms = ""
    @AppStorage(PreferenceKey.answerCopyButtons) private var copyButtons = true

    var body: some View {
        Form {
            Section("Answer sources") {
                SourcesButton(model: model)
                PersonalLibraryButton(model: model)
            }
            Section("Local answers") {
                Toggle("Auto-answer incoming questions", isOn: Binding(get: { model.automaticAnswers }, set: model.setAutomaticAnswers))
                    .disabled(model.isDemo)
                Toggle("Copy buttons on answers", isOn: $copyButtons)
                Caption("Live Transcript checks your notes on this Mac. Turn off auto-answer to use Answer now for individual questions.")
            }
            Section("Speech recognition") {
                TextField("Custom terms", text: $speechTerms, prompt: Text("Names or technical terms"))
                Caption("Separate terms with commas. The next recording uses up to 25 terms.")
            }
            VocabularySection(model: model)
            JevConnectionSettings()
            Section("Privacy") {
                Caption("Speech recognition and automatic answers run on your Mac. Jev receives text only when you review and send it.")
            }
        }
        .formStyle(.grouped)
    }
}

struct SavingSettingsTab: View {
    @ObservedObject var model: TranscriptModel
    @AppStorage(PreferenceKey.autosaveInterval) private var autosaveInterval = Preferences.defaultAutosaveInterval
    @AppStorage(PreferenceKey.exportFormat) private var exportFormat = TranscriptExportFormat.plainText.rawValue
    @AppStorage(PreferenceKey.exportIncludesAssistant) private var includeAssistant = true
    var body: some View {
        Form {
            Section("Saving") {
                Picker("Save changes", selection: $autosaveInterval) {
                    ForEach(Preferences.autosaveChoices, id: \.self) { seconds in
                        Text(seconds == 1 ? "Every second" : "Every \(seconds.formatted()) seconds").tag(seconds)
                    }
                }
                SaveStatusRow(status: model.saveStatus, retry: model.retrySave)
                Caption("Saving runs in the background. Stopping a recording, switching meetings and quitting save immediately.")
                HStack {
                    Button("Show Meetings Folder") { NSWorkspace.shared.open(model.meetingsFolder) }
                    Button("Show Deleted Meetings") {
                        try? FileManager.default.createDirectory(at: model.trashFolder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(model.trashFolder)
                    }
                }
                Caption("Deleting a meeting moves its file to the Trash folder inside the meetings folder. Move it back to restore it.")
            }
            Section("Export") {
                Picker("Command-E exports as", selection: $exportFormat) {
                    ForEach(TranscriptExportFormat.allCases) { format in Text(format.title).tag(format.rawValue) }
                }
                Toggle("Include meeting notes, questions and answers", isOn: $includeAssistant)
                Caption("Applies to Markdown and JSON. Plain text and subtitles contain only the transcript. Other formats are in File → Export As.")
            }
        }.formStyle(.grouped)
    }
}

private struct SaveStatusRow: View {
    @ObservedObject var status: SaveStatus
    let retry: () -> Void
    var body: some View {
        if let failure = status.failure {
            LabeledContent("Last save") {
                HStack {
                    Text(failure).foregroundStyle(.orange).lineLimit(2)
                    Button("Retry", action: retry)
                }
            }
        } else {
            LabeledContent("Last saved", value: status.lastSaved.map { $0.formatted(date: .omitted, time: .standard) } ?? "Not yet")
        }
    }
}

struct DiagnosticsSettingsTab: View {
    @ObservedObject var model: TranscriptModel
    var body: some View {
        Form {
            Section("Status") {
                LabeledContent("Recording", value: model.captureStatus)
                if let warning = model.captureWarning { LabeledContent("Warning", value: warning) }
                LabeledContent("Audio source", value: model.captureSource)
                LabeledContent("Question detection", value: model.insightStatus)
                if !model.suggestionStatus.isEmpty { LabeledContent("Follow-ups", value: model.suggestionStatus) }
                if model.recording { InputLevels(live: model.live, mode: model.captureMode) }
            }
        }.formStyle(.grouped)
    }
}

private struct InputLevels: View {
    @ObservedObject var live: LiveAudioState
    let mode: SpeechCaptureMode
    var body: some View {
        if mode.includesMicrophone {
            LabeledContent("Microphone level") { ProgressView(value: live.microphoneLevel).frame(width: 100).accessibilityLabel("Microphone audio level") }
        }
        if mode.includesMeetingAudio {
            LabeledContent("Mac audio level") { ProgressView(value: live.playbackLevel).frame(width: 100).accessibilityLabel("Mac audio level") }
        }
    }
}

private struct HotKeyStatus: View {
    @ObservedObject var overlay: OverlayState
    var body: some View {
        if !overlay.unavailableHotKeys.isEmpty {
            Text("\(overlay.unavailableHotKeys.joined(separator: ", ")) could not be set up; another app may be using it.")
                .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }
}

