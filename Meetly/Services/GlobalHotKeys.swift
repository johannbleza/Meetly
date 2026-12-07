import AppKit
import Carbon.HIToolbox
import Observation

/// What a global hot key does. Works in any app, through Carbon's `RegisterEventHotKey`.
enum HotKeyAction: String, CaseIterable, Identifiable {
    case toggleOverlay
    case toggleRecording
    case pauseRecording
    case addBookmark
    case answerQuestion

    var id: String { rawValue }

    var title: String {
        switch self {
        case .toggleOverlay: "Show or hide the overlay"
        case .toggleRecording: "Start or stop recording"
        case .pauseRecording: "Pause or resume recording"
        case .addBookmark: "Bookmark this moment of the call"
        case .answerQuestion: "Answer the question you were just asked"
        }
    }

    /// Only the overlay has one out of the box: a recording key would take that combination
    /// away from every other app.
    var defaultCombo: HotKeyCombo? {
        switch self {
        case .toggleOverlay: HotKeyCombo(keyCode: UInt32(kVK_ANSI_Backslash), modifiers: UInt32(cmdKey), keyName: "\\")
        case .toggleRecording, .pauseRecording, .addBookmark, .answerQuestion: nil
        }
    }

    fileprivate var carbonID: UInt32 { UInt32(Self.allCases.firstIndex(of: self)! + 1) }
}

/// A key with Carbon modifiers, plus the key's name as typed, for display.
struct HotKeyCombo: Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let keyName: String

    /// "⌃⌥⌘R"-style pieces, in the menu order.
    var symbols: [String] {
        var parts: [String] = []
        if modifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
        if modifiers & UInt32(optionKey) != 0 { parts.append("⌥") }
        if modifiers & UInt32(shiftKey) != 0 { parts.append("⇧") }
        if modifiers & UInt32(cmdKey) != 0 { parts.append("⌘") }
        return parts + [keyName]
    }

    var displayString: String { symbols.joined() }

    fileprivate var stored: String { "\(keyCode):\(modifiers):\(keyName)" }

    fileprivate init(keyCode: UInt32, modifiers: UInt32, keyName: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyName = keyName
    }

    fileprivate init?(stored: String) {
        let parts = stored.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let keyCode = UInt32(parts[0]), let modifiers = UInt32(parts[1]), !parts[2].isEmpty else { return nil }
        self.init(keyCode: keyCode, modifiers: modifiers, keyName: String(parts[2]))
    }

    /// A key pressed in the recorder. Needs ⌘, ⌥ or ⌃ (or a function key), so typing can't be taken.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: UInt32 = 0
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        let keyCode = UInt32(event.keyCode)
        let functionKey = Self.functionKeyNames[Int(keyCode)]
        guard modifiers & UInt32(cmdKey | optionKey | controlKey) != 0 || functionKey != nil else { return nil }
        let name = functionKey ?? Self.specialKeyNames[Int(keyCode)]
            ?? event.charactersIgnoringModifiers?.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard let name, !name.isEmpty else { return nil }
        self.init(keyCode: keyCode, modifiers: modifiers, keyName: name)
    }

    private static let functionKeyNames: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18",
    ]

    private static let specialKeyNames: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    ]
}

/// The user's hot keys. A missing value means the default; "none" means cleared.
enum HotKeySettings {
    private static var defaults: UserDefaults { AppSettings.testSafeDefaults }

    private static func key(_ action: HotKeyAction) -> String { "hotKey." + action.rawValue }

    static func combo(for action: HotKeyAction) -> HotKeyCombo? {
        guard let stored = defaults.string(forKey: key(action)) else { return action.defaultCombo }
        return HotKeyCombo(stored: stored)
    }

    static func set(_ combo: HotKeyCombo?, for action: HotKeyAction) {
        if combo == action.defaultCombo {
            defaults.removeObject(forKey: key(action))
        } else {
            defaults.set(combo?.stored ?? "none", forKey: key(action))
        }
    }
}

/// Registers the global hot keys and runs their actions. Settings changes re-register them
/// (`reload()`); a combination macOS refuses is reported in `conflicts`.
@MainActor
@Observable
final class GlobalHotKeys {
    static let shared = GlobalHotKeys()
    private static let signature: OSType = OSType(0x4D_4C_59_4F) // "MLYO"

    /// Actions whose key macOS wouldn't register. (Carbon doesn't refuse a key another app
    /// registered; both then get it.)
    private(set) var conflicts: Set<HotKeyAction> = []
    /// Bumped when the keys change, so views showing them refresh.
    private(set) var revision = 0

    @ObservationIgnored private weak var sessionManager: SessionManager?
    @ObservationIgnored private var hotKeyRefs: [HotKeyAction: EventHotKeyRef] = [:]
    @ObservationIgnored private var eventHandlerRef: EventHandlerRef?
    @ObservationIgnored private var isSuspended = false

    private init() {}

    func configure(sessionManager: SessionManager) {
        self.sessionManager = sessionManager
        guard eventHandlerRef == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), Self.hotKeyEventHandler, 1, &eventType, nil, &eventHandlerRef)
        guard status == noErr else { return }
        reload()
    }

    func combo(for action: HotKeyAction) -> HotKeyCombo? {
        HotKeySettings.combo(for: action)
    }

    func set(_ combo: HotKeyCombo?, for action: HotKeyAction) {
        // A key belongs to one action: taking it clears it from the other.
        if let combo {
            for other in HotKeyAction.allCases where other != action && self.combo(for: other) == combo {
                HotKeySettings.set(nil, for: other)
            }
        }
        HotKeySettings.set(combo, for: action)
        reload()
    }

    /// While a key is being recorded the keys are let go, so pressing one records it instead.
    func suspend(_ suspended: Bool) {
        isSuspended = suspended
        reload()
    }

    func reload() {
        for ref in hotKeyRefs.values { UnregisterEventHotKey(ref) }
        hotKeyRefs = [:]
        var failed: Set<HotKeyAction> = []
        if !isSuspended, eventHandlerRef != nil {
            var taken: [String: HotKeyAction] = [:]
            for action in HotKeyAction.allCases {
                guard let combo = combo(for: action) else { continue }
                // Two actions on one key: the first keeps it.
                guard taken[combo.stored] == nil else { failed.insert(action); continue }
                var ref: EventHotKeyRef?
                let status = RegisterEventHotKey(
                    combo.keyCode, combo.modifiers,
                    EventHotKeyID(signature: Self.signature, id: action.carbonID),
                    GetApplicationEventTarget(), 0, &ref
                )
                if status == noErr, let ref {
                    hotKeyRefs[action] = ref
                    taken[combo.stored] = action
                } else {
                    failed.insert(action)
                }
            }
        }
        if !isSuspended { conflicts = failed }
        revision += 1
    }

    fileprivate func perform(_ action: HotKeyAction) {
        guard let sessionManager else { return }
        #if DEBUG
        if E2EDriver.isActive { E2EDriver.shared.log("hotkey \(action.rawValue)") }
        #endif
        switch action {
        case .toggleOverlay:
            sessionManager.handleOverlayShortcut()
        case .toggleRecording:
            Task {
                switch sessionManager.state {
                case .idle: await sessionManager.startMeeting()
                case .recording, .paused: await sessionManager.stopMeeting()
                case .summarizing: break
                }
            }
        case .addBookmark:
            sessionManager.addBookmark()
        case .answerQuestion:
            Task { await sessionManager.answerAskedQuestion() }
        case .pauseRecording:
            Task {
                switch sessionManager.state {
                case .recording: await sessionManager.pauseMeeting()
                case .paused: await sessionManager.resumeMeeting()
                case .idle, .summarizing: break
                }
            }
        }
    }

    private static let hotKeyEventHandler: EventHandlerUPP = { _, event, _ -> OSStatus in
        guard let event else { return OSStatus(eventNotHandledErr) }
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
            nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID
        )
        guard status == noErr, hotKeyID.signature == GlobalHotKeys.signature,
              let action = HotKeyAction.allCases.first(where: { $0.carbonID == hotKeyID.id })
        else { return OSStatus(eventNotHandledErr) }
        Task { @MainActor in GlobalHotKeys.shared.perform(action) }
        return noErr
    }
}
