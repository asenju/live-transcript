import Foundation

/// The local-only bundle has its own storage and cannot activate the private integrations.
public enum AppProfile {
    public static let directoryName = "LiveTranscriptPublic"
    public static let privateSetup = false
}


/// UserDefaults keys for optional behavior. Existing `assistant.insights`, `assistant.answers`,
/// `assistant.prep` and `assistant.notifications` keys are unchanged.
public enum PreferenceKey {
    // Do not treat a legacy or globally supplied preference as consent to access a source.
    public static func sourceKey(_ key: String) -> String {
        AppProfile.privateSetup ? key : AppProfile.directoryName + "." + key
    }
    public static let calendarConnected = sourceKey("calendar.connected")
    public static let calendarIDs = sourceKey("meetingCalendarIDs")
    public static let dailyFolder = sourceKey("prep.dailyFolder")
    public static let speechTerms = "recording.speechTerms"
    // Recording
    public static let captureMode = "recording.captureMode"
    public static let speechLocale = "recording.speechLocale"
    public static let pauseBeforeCommit = "recording.pauseBeforeCommit"
    public static let restartInterval = "recording.restartInterval"
    public static let showLevelMeter = "recording.showLevelMeter"
    public static let silenceWarning = "recording.warnWhenSilent"
    public static let keepScreenAwake = "recording.keepScreenAwake"
    public static let offerAtMeetingStart = "recording.offerAtMeetingStart"
    // Transcript
    public static let followAutomatically = "transcript.followAutomatically"
    public static let textSize = "transcript.textSize"
    public static let compactDensity = "transcript.compactDensity"
    public static let hideTimestamps = "transcript.hideTimestamps"
    public static let showMeetingClock = "transcript.showMeetingClock"
    public static let bookmarks = "transcript.bookmarks"
    public static let highlightFindMatches = "transcript.highlightFindMatches"
    // Assistant
    public static let automaticAnswers = "assistant.automaticAnswers"
    public static let quietMode = "assistant.quietMode"
    public static let miniWindow = "assistant.miniWindow"
    public static let showMarkerConfidence = "assistant.showMarkerConfidence"
    public static let answerCopyButtons = "assistant.answerCopyButtons"
    public static let askBox = "assistant.askBox"
    // Notes and write-ups
    public static let autoWriteUp = "notes.autoWriteUp"
    public static let writeUpMinimumWords = "notes.autoWriteUpMinimumWords"
    public static let writeUpTemplate = "notes.template"
    public static let templateFromCalendar = "notes.templateFromCalendar"
    public static let customTemplate = "notes.customTemplate"
    public static let includeFollowUpEmail = "notes.includeFollowUpEmail"
    // Lookups
    public static let automaticLookups = "lookups.automatic"
    public static let lookupPeople = "lookups.people"
    public static let lookupCompanies = "lookups.companiesAndProducts"
    public static let lookupClaims = "lookups.numbersAndClaims"
    public static let lookupTerms = "lookups.terms"
    public static let lookupCuePhrases = "lookups.cuePhrases"
    public static let lookupShortcut = "lookups.commandJ"
    public static let lookupMaxPerWindow = "lookups.maxPerTenMinutes"
    public static let lookupSpacing = "lookups.minimumSpacing"
    public static let lookupDepth = "lookups.depth"
    public static let lookupLocalOnly = "lookups.localOnly"
    public static let lookupMiniWindow = "lookups.showInMiniWindow"
    // Overlay (the floating mini window)
    public static let overlayWhileRecording = "overlay.showWhileRecording"
    public static let overlayHideFromSharing = "overlay.hideFromScreenSharing"
    public static let overlayProactive = "overlay.proactive"
    public static let overlayFollowUps = "overlay.showFollowUps"
    public static let overlayOpacity = "overlay.opacity"
    public static let overlayCollapsed = "overlay.collapsed"
    public static let hotKeyPullThatUp = "overlay.hotKeyPullThatUp"
    public static let hotKeyWhatToSay = "overlay.hotKeyWhatToSay"
    public static let hotKeyToggleOverlay = "overlay.hotKeyToggle"
    // Saving and export
    public static let autosaveInterval = "saving.autosaveInterval"
    public static let exportFormat = "export.defaultFormat"
    public static let exportIncludesAssistant = "export.includeNotesAndAnswers"
}

public enum Preferences {
    public static let defaultSpeechLocale = "en-US"
    public static let defaultTextSize = 15.0
    public static let defaultPause = 1.6
    public static let defaultRestartInterval = 50.0
    public static let defaultAutosaveInterval = 1.5
    public static let textSizeRange: ClosedRange<Double> = 13...30
    public static let pauseRange: ClosedRange<Double> = 0.8...4
    public static let restartIntervalRange: ClosedRange<Double> = 30...55
    public static let autosaveChoices: [Double] = [1, 1.5, 3, 5, 10]
    public static let defaultWriteUpMinimumWords = 150
    public static let writeUpMinimumChoices = [50, 150, 300, 600, 1000]
    public static let defaultCuePhrases = LookupDetector.defaultCuePhrases.joined(separator: ", ")
    public static let defaultLookupsPerWindow = 8
    public static let defaultLookupSpacing = 20.0
    public static let defaultOverlayOpacity = 0.95
    public static let overlayOpacityRange: ClosedRange<Double> = 0.5...1

    /// Registered at launch. Visual or interruptive extras start off.
    public static var defaults: [String: Any] { [
        PreferenceKey.captureMode: "meetingAndMicrophone",
        PreferenceKey.speechLocale: defaultSpeechLocale,
        PreferenceKey.pauseBeforeCommit: defaultPause,
        PreferenceKey.restartInterval: defaultRestartInterval,
        PreferenceKey.showLevelMeter: false,
        PreferenceKey.silenceWarning: true,
        PreferenceKey.keepScreenAwake: false,
        PreferenceKey.offerAtMeetingStart: false,
        PreferenceKey.followAutomatically: true,
        PreferenceKey.textSize: defaultTextSize,
        PreferenceKey.compactDensity: false,
        PreferenceKey.hideTimestamps: false,
        PreferenceKey.showMeetingClock: true,
        PreferenceKey.bookmarks: true,
        PreferenceKey.highlightFindMatches: true,
        PreferenceKey.quietMode: false,
        PreferenceKey.automaticAnswers: true,
        PreferenceKey.miniWindow: false,
        PreferenceKey.showMarkerConfidence: true,
        PreferenceKey.answerCopyButtons: true,
        PreferenceKey.askBox: AppProfile.privateSetup,
        PreferenceKey.autoWriteUp: AppProfile.privateSetup,
        PreferenceKey.writeUpMinimumWords: defaultWriteUpMinimumWords,
        PreferenceKey.writeUpTemplate: WriteUpTemplate.general.id,
        PreferenceKey.templateFromCalendar: AppProfile.privateSetup,
        PreferenceKey.customTemplate: WriteUpTemplate.defaultCustomText,
        PreferenceKey.includeFollowUpEmail: AppProfile.privateSetup,
        PreferenceKey.automaticLookups: false,
        PreferenceKey.lookupPeople: false,
        PreferenceKey.lookupCompanies: false,
        PreferenceKey.lookupClaims: false,
        PreferenceKey.lookupTerms: false,
        PreferenceKey.lookupCuePhrases: defaultCuePhrases,
        PreferenceKey.lookupShortcut: false,
        PreferenceKey.lookupMaxPerWindow: defaultLookupsPerWindow,
        PreferenceKey.lookupSpacing: defaultLookupSpacing,
        PreferenceKey.lookupDepth: LookupDepth.fast.rawValue,
        PreferenceKey.lookupLocalOnly: true,
        PreferenceKey.lookupMiniWindow: false,
        PreferenceKey.overlayWhileRecording: AppProfile.privateSetup,
        PreferenceKey.overlayHideFromSharing: true,
        PreferenceKey.overlayProactive: AppProfile.privateSetup,
        PreferenceKey.overlayFollowUps: AppProfile.privateSetup,
        PreferenceKey.overlayOpacity: defaultOverlayOpacity,
        PreferenceKey.overlayCollapsed: false,
        PreferenceKey.hotKeyPullThatUp: false,
        PreferenceKey.hotKeyWhatToSay: AppProfile.privateSetup,
        PreferenceKey.hotKeyToggleOverlay: AppProfile.privateSetup,
        PreferenceKey.autosaveInterval: defaultAutosaveInterval,
        PreferenceKey.exportFormat: TranscriptExportFormat.plainText.rawValue,
        PreferenceKey.exportIncludesAssistant: true
    ] }

    public static func clamped(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(range.upperBound, max(range.lowerBound, value))
    }

    /// Command-plus/minus move one point; Command-0 (step 0) returns to the default.
    public static func textSize(from current: Double, step: Int) -> Double {
        guard step != 0 else { return defaultTextSize }
        return clamped(current.rounded() + Double(step), to: textSizeRange, fallback: defaultTextSize)
    }
}
