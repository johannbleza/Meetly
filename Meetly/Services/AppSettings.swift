import Foundation

enum AppSettings {
    private static let defaults = UserDefaults.standard

    /// For settings the app writes itself (hot keys, setup done): in E2E runs their own
    /// `johann.Meetly.e2e` domain, because the Debug app shares the real app's defaults.
    static var testSafeDefaults: UserDefaults {
        #if DEBUG
        if E2EDriver.isActive { return UserDefaults(suiteName: "johann.Meetly.e2e") ?? .standard }
        #endif
        return .standard
    }

    /// Read when a meeting starts; changes apply to the next meeting.
    static var transcriptionEngine: TranscriptionEngine {
        get {
            guard let rawValue = defaults.string(forKey: "transcriptionEngine"),
                  let engine = TranscriptionEngine(rawValue: rawValue) else {
                return .whisper
            }
            return engine
        }
        set { defaults.set(newValue.rawValue, forKey: "transcriptionEngine") }
    }

    static var whisperModel: WhisperModel {
        get {
            guard let rawValue = defaults.string(forKey: "whisperModel"),
                  let model = WhisperModel(rawValue: rawValue) else {
                return .small
            }
            return model
        }
        set { defaults.set(newValue.rawValue, forKey: "whisperModel") }
    }

    static var aiProvider: AIProvider {
        get {
            guard let rawValue = defaults.string(forKey: "aiProvider"),
                  let provider = AIProvider(rawValue: rawValue) else {
                return .claude
            }
            return provider
        }
        set { defaults.set(newValue.rawValue, forKey: "aiProvider") }
    }

    /// A model name or alias passed to Claude Code, for summaries and questions after a meeting.
    static var claudeModel: String {
        get { defaults.string(forKey: "claudeModel") ?? "sonnet" }
        set { defaults.set(newValue, forKey: "claudeModel") }
    }

    /// The Claude model for questions asked during a call. Haiku gets short answers back sooner.
    /// Empty uses `claudeModel`.
    static var claudeLiveModel: String {
        get { defaults.string(forKey: "claudeLiveModel") ?? "haiku" }
        set { defaults.set(newValue, forKey: "claudeLiveModel") }
    }

    /// A model name passed to Codex. Empty uses the tool's default.
    static var codexModel: String {
        get { defaults.string(forKey: "codexModel") ?? "" }
        set { defaults.set(newValue, forKey: "codexModel") }
    }

    /// The Codex model for questions asked during a call. Empty uses `codexModel`: Codex's default
    /// is already its fast everyday model. A name the account doesn't offer falls back to it too.
    static var codexLiveModel: String {
        get { defaults.string(forKey: "codexLiveModel") ?? "" }
        set { defaults.set(newValue, forKey: "codexLiveModel") }
    }

    /// When the selected tool can't answer (not installed, signed out, out of usage), try the other
    /// tool, then Apple Intelligence. Sends the meeting to the other tool's company when it kicks in.
    static var aiFallbackEnabled: Bool {
        get {
            if defaults.object(forKey: "aiFallbackEnabled") == nil { return true }
            return defaults.bool(forKey: "aiFallbackEnabled")
        }
        set { defaults.set(newValue, forKey: "aiFallbackEnabled") }
    }

    /// Answer questions the other side asks during a call without a click (the overlay's Auto chip
    /// changes it for one call). Off by default: every question then uses the AI.
    static var autoAnswerQuestions: Bool {
        get { defaults.bool(forKey: "autoAnswerQuestions") }
        set { defaults.set(newValue, forKey: "autoAnswerQuestions") }
    }

    /// When enabled, Claude and Codex Q&A may search the web for questions that need current or external knowledge.
    static var aiWebSearchEnabled: Bool {
        get {
            if defaults.object(forKey: "aiWebSearchEnabled") == nil { return true }
            return defaults.bool(forKey: "aiWebSearchEnabled")
        }
        set { defaults.set(newValue, forKey: "aiWebSearchEnabled") }
    }

    static var overlayOpacity: Double {
        get {
            let value = defaults.double(forKey: "overlayOpacity")
            return value > 0 ? value : 1.0
        }
        set { defaults.set(newValue, forKey: "overlayOpacity") }
    }

    /// Main window appearance. Follows the system by default; the overlay and notch are always dark.
    static var appTheme: AppTheme.Mode {
        get { AppTheme.Mode(rawValue: defaults.string(forKey: appThemeKey) ?? "") ?? .system }
        set { defaults.set(newValue.rawValue, forKey: appThemeKey) }
    }

    static let appThemeKey = "appTheme"

    static var hideFromScreenShare: Bool {
        get {
            if defaults.object(forKey: "hideFromScreenShare") == nil { return true }
            return defaults.bool(forKey: "hideFromScreenShare")
        }
        set { defaults.set(newValue, forKey: "hideFromScreenShare") }
    }

    /// When enabled, Meetly prompts for meeting audio capture when a meeting starts.
    static var captureMeetingAudioByDefault: Bool {
        get {
            if defaults.object(forKey: "captureMeetingAudioByDefault") == nil { return true }
            return defaults.bool(forKey: "captureMeetingAudioByDefault")
        }
        set { defaults.set(newValue, forKey: "captureMeetingAudioByDefault") }
    }

    /// When enabled, Meetly offers to record when a call starts in any app or browser.
    static var detectMeetings: Bool {
        get {
            if defaults.object(forKey: "detectMeetings") == nil { return true }
            return defaults.bool(forKey: "detectMeetings")
        }
        set { defaults.set(newValue, forKey: "detectMeetings") }
    }

    /// When enabled, a recording stops after the call it overlapped with ends.
    static var autoStopWhenCallEnds: Bool {
        get {
            if defaults.object(forKey: "autoStopWhenCallEnds") == nil { return true }
            return defaults.bool(forKey: "autoStopWhenCallEnds")
        }
        set { defaults.set(newValue, forKey: "autoStopWhenCallEnds") }
    }

    /// The language meetings are transcribed in (`TranscriptionLanguage`). A meeting can
    /// override it (`MeetingSession.transcriptionLanguage`).
    static var transcriptionLanguage: String {
        get { defaults.string(forKey: "transcriptionLanguage") ?? TranscriptionLanguage.system }
        set { defaults.set(newValue, forKey: "transcriptionLanguage") }
    }

    /// Read the Mac's calendars to title meetings, keep attendees and offer upcoming meetings.
    /// Off until the user turns it on (it asks for calendar access).
    static var useCalendar: Bool {
        get { defaults.bool(forKey: "useCalendar") }
        set { defaults.set(newValue, forKey: "useCalendar") }
    }

    /// Notify when a meeting's summary is ready while Meets is in the background. On by default.
    static var notifySummaryReady: Bool {
        get { defaults.object(forKey: "notifySummaryReady") == nil ? true : defaults.bool(forKey: "notifySummaryReady") }
        set { defaults.set(newValue, forKey: "notifySummaryReady") }
    }

    /// Keep meetings in Spotlight's on-device index. On by default.
    static var indexInSpotlight: Bool {
        get { defaults.object(forKey: "indexInSpotlight") == nil ? true : defaults.bool(forKey: "indexInSpotlight") }
        set { defaults.set(newValue, forKey: "indexInSpotlight") }
    }

    /// Notify about a detected call when the overlay was hidden. On by default.
    static var notifyDetectedCalls: Bool {
        get { defaults.object(forKey: "notifyDetectedCalls") == nil ? true : defaults.bool(forKey: "notifyDetectedCalls") }
        set { defaults.set(newValue, forKey: "notifyDetectedCalls") }
    }

    /// The template summaries use unless a meeting picks another.
    static var summaryTemplate: SummaryTemplate {
        get { defaults.string(forKey: "summaryTemplate").flatMap(SummaryTemplate.init(rawValue:)) ?? .general }
        set { defaults.set(newValue.rawValue, forKey: "summaryTemplate") }
    }

    /// The user's own instructions for every summary, e.g. "Write in British English".
    static var summaryInstructions: String {
        get { defaults.string(forKey: "summaryInstructions") ?? "" }
        set { defaults.set(newValue, forKey: "summaryInstructions") }
    }

    /// The user's name, shown for their own lines instead of "You". Empty means "You".
    static var myName: String {
        get { defaults.string(forKey: "myName") ?? "" }
        set { defaults.set(newValue, forKey: "myName") }
    }

    /// Tell remote speakers apart after each meeting, once the models are installed. On by default.
    static var identifySpeakers: Bool {
        get { defaults.object(forKey: "identifySpeakers") == nil ? true : defaults.bool(forKey: "identifySpeakers") }
        set { defaults.set(newValue, forKey: "identifySpeakers") }
    }

    /// Keep each meeting's audio on this Mac, for playing it back from the transcript.
    /// On by default; it never leaves the Mac.
    static var saveMeetingAudio: Bool {
        get { defaults.object(forKey: "saveMeetingAudio") == nil ? true : defaults.bool(forKey: "saveMeetingAudio") }
        set { defaults.set(newValue, forKey: "saveMeetingAudio") }
    }

    /// Minutes without speech before a recording stops itself. Zero turns this off.
    static var idleRecordingStopMinutes: Int {
        get {
            if defaults.object(forKey: "idleRecordingStopMinutes") == nil { return 15 }
            return defaults.integer(forKey: "idleRecordingStopMinutes")
        }
        set { defaults.set(newValue, forKey: "idleRecordingStopMinutes") }
    }

    /// Preferred overlay content-area height (listening / transcript scroll region).
    static var overlayContentHeight: Double {
        get {
            let value = defaults.double(forKey: "overlayContentHeight")
            return value > 0 ? value : 80
        }
        set { defaults.set(newValue, forKey: "overlayContentHeight") }
    }
}
