import AppKit
import Carbon.HIToolbox
import TranscriptCore

/// System-wide shortcuts that work while Zoom or a browser is in front. Carbon `RegisterEventHotKey`
/// needs no Accessibility permission. Each one is switchable in Settings and unregistered when switched off or on quit.
@MainActor final class GlobalHotKeys {
    enum Action: UInt32, CaseIterable {
        case whatToSay = 2, toggleOverlay = 3
        var keyCode: UInt32 {
            switch self {
            case .whatToSay: return UInt32(kVK_ANSI_K)
            case .toggleOverlay: return UInt32(kVK_ANSI_Backslash)
            }
        }
        var preferenceKey: String {
            switch self {
            case .whatToSay: return PreferenceKey.hotKeyWhatToSay
            case .toggleOverlay: return PreferenceKey.hotKeyToggleOverlay
            }
        }
        var title: String {
            switch self {
            case .whatToSay: return "Option-Command-K"
            case .toggleOverlay: return "Option-Command-Backslash"
            }
        }
    }

    var onAction: ((Action) -> Void)?
    private(set) var unavailable: Set<Action> = []
    private var registered: [Action: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    /// 'LTHK'
    nonisolated static let signature: OSType = 0x4C54_484B

    /// Registers the wanted shortcuts and unregisters the rest.
    func update(enabled: Set<Action>) {
        for action in Action.allCases {
            if enabled.contains(action) {
                if registered[action] == nil { register(action) }
            } else {
                unavailable.remove(action)
                if let ref = registered.removeValue(forKey: action) { UnregisterEventHotKey(ref) }
            }
        }
        if registered.isEmpty, let handler {
            RemoveEventHandler(handler)
            self.handler = nil
        }
    }

    func unregisterAll() { update(enabled: []) }

    static func enabledActions(_ defaults: UserDefaults = .standard) -> Set<Action> {
        Set(Action.allCases.filter { defaults.bool(forKey: $0.preferenceKey) })
    }

    private func register(_ action: Action) {
        installHandler()
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(action.keyCode, UInt32(cmdKey | optionKey), EventHotKeyID(signature: Self.signature, id: action.rawValue),
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            registered[action] = ref
            unavailable.remove(action)
        } else {
            unavailable.insert(action)
        }
    }

    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var hotKey = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            guard status == noErr, hotKey.signature == GlobalHotKeys.signature,
                  let action = GlobalHotKeys.Action(rawValue: hotKey.id) else { return OSStatus(eventNotHandledErr) }
            // Carbon delivers hot keys on the main thread.
            MainActor.assumeIsolated {
                Unmanaged<GlobalHotKeys>.fromOpaque(context).takeUnretainedValue().onAction?(action)
            }
            return noErr
        }, 1, &spec, context, &handler)
    }
}
