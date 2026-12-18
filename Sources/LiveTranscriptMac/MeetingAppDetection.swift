import Foundation

/// Window metadata only. This detector does not inspect a browser tab, history, or page.
struct MeetingAppWindow: Equatable {
    let processID: Int32
    let bundleIdentifier: String
    let applicationName: String
    let title: String
}

enum DetectedMeetingService: String, Equatable, CaseIterable {
    case zoom = "Zoom"
    case googleMeet = "Google Meet"
    case microsoftTeams = "Microsoft Teams"
}

struct DetectedMeetingApp: Equatable {
    let processID: Int32
    let applicationName: String
    var services: [DetectedMeetingService]
    var selectionReason = "detected"
}

enum MeetingAppDetectionResult: Equatable {
    case none
    case single(DetectedMeetingApp)
    case ambiguous([DetectedMeetingApp])
}

enum MeetingAppDetection {
    static let supportedBundleIdentifiers: Set<String> = ["us.zoom.xos", "com.google.Chrome"]

    /// Prefer meeting-window evidence, then the selected event's link, then a sole supported app.
    /// A fallback selects an audio source; it does not claim that the call is connected.
    static func selectApplication(windows: [MeetingAppWindow], preferredBundleIdentifier: String? = nil) -> MeetingAppDetectionResult {
        let detected = detect(windows: windows)
        if case .single = detected { return detected }
        var available: [Int32: MeetingAppWindow] = [:]
        for window in windows where supportedBundleIdentifiers.contains(window.bundleIdentifier) {
            available[window.processID] = window
        }
        if let preferredBundleIdentifier, supportedBundleIdentifiers.contains(preferredBundleIdentifier) {
            let preferred = available.values.filter { $0.bundleIdentifier == preferredBundleIdentifier }
            if preferred.count == 1, let window = preferred.first {
                return .single(DetectedMeetingApp(processID: window.processID, applicationName: window.applicationName,
                    services: [], selectionReason: "calendar meeting"))
            }
            // Do not select Chrome merely because the calendar's Zoom app is closed (or vice versa).
            if preferred.isEmpty { return detected }
        }
        if case .ambiguous = detected { return detected }
        let candidates = available.values.map {
            DetectedMeetingApp(processID: $0.processID, applicationName: $0.applicationName,
                               services: [], selectionReason: "automatic")
        }.sorted { $0.processID < $1.processID }
        if candidates.count == 1 { return .single(candidates[0]) }
        return candidates.isEmpty ? .none : .ambiguous(candidates)
    }

    /// Only the app identifier is retained, never calendar notes, meeting URLs or passcodes.
    static func preferredBundleIdentifier(in calendarFields: [String]) -> String? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        var bundles = Set<String>()
        for text in calendarFields {
            for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let url = match.url, let host = url.host?.lowercased() else { continue }
                let path = url.path.lowercased()
                if (host == "zoom.us" || host.hasSuffix(".zoom.us") || host == "zoomgov.com" || host.hasSuffix(".zoomgov.com")),
                   ["/j/", "/s/", "/w/", "/my/"].contains(where: path.hasPrefix) {
                    bundles.insert("us.zoom.xos")
                } else if host == "meet.google.com", matches(path, #"^/[a-z]{3}-[a-z]{4}-[a-z]{3}/?$"#) {
                    bundles.insert("com.google.Chrome")
                } else if ["teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft"].contains(host),
                          path.hasPrefix("/l/meetup-join/") || path.hasPrefix("/meet/") {
                    bundles.insert("com.google.Chrome")
                }
            }
        }
        return bundles.count == 1 ? bundles.first : nil
    }

    /// A meeting-specific title is evidence of an open meeting window, not proof a call is connected.
    static func detect(windows: [MeetingAppWindow]) -> MeetingAppDetectionResult {
        var candidates: [Int32: DetectedMeetingApp] = [:]
        for window in windows {
            guard let service = service(for: window) else { continue }
            if var existing = candidates[window.processID] {
                if !existing.services.contains(service) { existing.services.append(service) }
                candidates[window.processID] = existing
            } else {
                candidates[window.processID] = DetectedMeetingApp(processID: window.processID, applicationName: window.applicationName, services: [service])
            }
        }
        let matches = candidates.values.map { candidate in
            var candidate = candidate
            candidate.services.sort { $0.rawValue < $1.rawValue }
            return candidate
        }.sorted { $0.processID < $1.processID }
        if matches.isEmpty { return .none }
        if matches.count == 1 { return .single(matches[0]) }
        return .ambiguous(matches)
    }

    private static func service(for window: MeetingAppWindow) -> DetectedMeetingService? {
        let title = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")
            .lowercased()
        if window.bundleIdentifier == "us.zoom.xos" {
            return ["zoom meeting", "zoom workplace meeting"].contains(title) ? .zoom : nil
        }
        guard window.bundleIdentifier == "com.google.Chrome" else { return nil }
        let browserlessTitle = title.replacingOccurrences(of: #"\s+[-|]\s+google chrome$"#, with: "", options: .regularExpression)
        // Google's meeting-code title is distinct from its home and marketing pages.
        if matches(browserlessTitle, #"^(?:meet\s*-\s*[a-z]{3}-[a-z]{4}-[a-z]{3}|[a-z]{3}-[a-z]{4}-[a-z]{3}\s*[-|]\s*google meet)$"#) {
            return .googleMeet
        }
        // Generic Teams, chat, calendar and join titles are ambiguous and require the chooser.
        let nonMeetingPrefix = #"^(?:join|schedule|create|new|start|plan|help|how to)\b"#
        guard !matches(browserlessTitle, nonMeetingPrefix) else { return nil }
        if matches(browserlessTitle, #"^(?:meeting|meeting in .+|.+ meeting)\s*[-|]\s*microsoft teams$"#) || browserlessTitle == "microsoft teams meeting" {
            return .microsoftTeams
        }
        return nil
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}
