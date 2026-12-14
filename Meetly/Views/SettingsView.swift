import AppKit
import Carbon.HIToolbox
import EventKit
import ServiceManagement
import SwiftData
import SwiftUI

/// Opens the Settings window (⌘, the title-bar gear, or the menu bar).
enum SettingsWindow {
    static let id = "settings"

    @MainActor
    static func open(with openWindow: OpenWindowAction) {
        openWindow(id: id)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

/// "Settings…" (⌘,) in the app menu.
struct SettingsMenuCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Settings…") {
            SettingsWindow.open(with: openWindow)
        }
        .keyboardShortcut(",", modifiers: .command)
    }
}

/// Keeps the Settings window out of screen shares, like Meets's other windows.
struct SettingsWindowReader: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                ScreenShareExclusion.apply(to: window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private enum SettingsPage: CaseIterable, Hashable {
    case general, recording, ai, library, shortcuts

    var title: String {
        switch self {
        case .general: "General"
        case .recording: "Recording"
        case .ai: "AI"
        case .library: "Library"
        case .shortcuts: "Shortcuts"
        }
    }
}

/// Settings, kept minimal: five short pages of one-line rows, a few with a short gray hint.
/// Longer explanations live in tooltips.
struct SettingsView: View {
    @Environment(\.openWindow) private var openSetupWindow
    @State private var page: SettingsPage = .general
    @State private var transcriptionEngine = AppSettings.transcriptionEngine
    @State private var whisperModel = AppSettings.whisperModel
    @State private var identifySpeakers = AppSettings.identifySpeakers
    @State private var transcriptionLanguage = AppSettings.transcriptionLanguage
    @State private var aiProvider = AppSettings.aiProvider
    @State private var claudeModel = AppSettings.claudeModel
    @State private var claudeLiveModel = AppSettings.claudeLiveModel
    @State private var codexModel = AppSettings.codexModel
    @State private var codexLiveModel = AppSettings.codexLiveModel
    @State private var aiWebSearchEnabled = AppSettings.aiWebSearchEnabled
    @State private var aiFallbackEnabled = AppSettings.aiFallbackEnabled
    @State private var connectionTest: ConnectionTest = .idle
    @State private var languageChoices: [(code: String, name: String)] = []
    /// Apple Speech is the engine but has no model for the chosen language (Filipino, say).
    @State private var appleSpeechLacksLanguage = false
    @State private var myName = AppSettings.myName
    @State private var summaryTemplate = AppSettings.summaryTemplate
    @State private var summaryInstructions = AppSettings.summaryInstructions
    @State private var notifySummaryReady = AppSettings.notifySummaryReady
    @State private var indexInSpotlight = AppSettings.indexInSpotlight
    @State private var notifyDetectedCalls = AppSettings.notifyDetectedCalls
    @State private var useCalendar = AppSettings.useCalendar
    @State private var hideFromScreenShare = AppSettings.hideFromScreenShare
    @State private var captureMeetingAudioByDefault = AppSettings.captureMeetingAudioByDefault
    @State private var saveMeetingAudio = AppSettings.saveMeetingAudio
    @State private var savedAudioBytes: Int64?
    @State private var isConfirmingDeleteAudio = false
    @State private var detectMeetings = AppSettings.detectMeetings
    @State private var autoStopWhenCallEnds = AppSettings.autoStopWhenCallEnds
    @State private var idleRecordingStopMinutes = AppSettings.idleRecordingStopMinutes
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var openAtLoginError: String?
    @AppStorage(AppSettings.appThemeKey) private var appTheme: AppTheme.Mode = .system

    var body: some View {
        HStack(spacing: 0) {
            navigation
            AppDivider()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(page.title)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(AppTheme.textPrimary)
                    pageContent
                }
                .padding(.horizontal, 36)
                .padding(.top, 26)
                .padding(.bottom, 36)
                .frame(maxWidth: 600, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(AppTheme.bgSidebar)
        }
        .onChange(of: transcriptionLanguage) { _, newValue in
            AppSettings.transcriptionLanguage = newValue
            Task { await SetupChecks.shared.refresh() }
        }
        #if DEBUG
        .onAppear {
            // settingsPage:<general|recording|ai|library|shortcuts>
            E2EDriver.shared.register("settingsPage") { [$page] argument in
                guard let target = SettingsPage.allCases.first(where: { $0.title.lowercased() == argument }) else {
                    throw E2EError("unknown page")
                }
                $page.wrappedValue = target
                return nil
            }
        }
        #endif
        .onChange(of: transcriptionEngine) { _, newValue in AppSettings.transcriptionEngine = newValue }
        .onChange(of: whisperModel) { _, newValue in AppSettings.whisperModel = newValue }
        .onChange(of: identifySpeakers) { _, newValue in AppSettings.identifySpeakers = newValue }
        .onChange(of: aiProvider) { _, newValue in
            AppSettings.aiProvider = newValue
            connectionTest = .idle
        }
        .onChange(of: claudeModel) { _, newValue in AppSettings.claudeModel = newValue.trimmingCharacters(in: .whitespacesAndNewlines) }
        .onChange(of: claudeLiveModel) { _, newValue in AppSettings.claudeLiveModel = newValue.trimmingCharacters(in: .whitespacesAndNewlines) }
        .onChange(of: codexModel) { _, newValue in AppSettings.codexModel = newValue.trimmingCharacters(in: .whitespacesAndNewlines) }
        .onChange(of: codexLiveModel) { _, newValue in AppSettings.codexLiveModel = newValue.trimmingCharacters(in: .whitespacesAndNewlines) }
        .onChange(of: aiWebSearchEnabled) { _, newValue in AppSettings.aiWebSearchEnabled = newValue }
        .onChange(of: aiFallbackEnabled) { _, newValue in AppSettings.aiFallbackEnabled = newValue }
        .onChange(of: myName) { _, newValue in AppSettings.myName = newValue }
        .onChange(of: summaryTemplate) { _, newValue in AppSettings.summaryTemplate = newValue }
        .onChange(of: summaryInstructions) { _, newValue in AppSettings.summaryInstructions = newValue }
        .onChange(of: notifySummaryReady) { _, newValue in AppSettings.notifySummaryReady = newValue }
        .onChange(of: indexInSpotlight) { _, newValue in
            AppSettings.indexInSpotlight = newValue
            MeetingSpotlightIndex.shared.settingChanged()
        }
        .onChange(of: notifyDetectedCalls) { _, newValue in AppSettings.notifyDetectedCalls = newValue }
        .onChange(of: hideFromScreenShare) { _, newValue in
            AppSettings.hideFromScreenShare = newValue
            ScreenShareExclusion.applyToAllWindows()
        }
        .onChange(of: captureMeetingAudioByDefault) { _, newValue in
            AppSettings.captureMeetingAudioByDefault = newValue
        }
        .onChange(of: detectMeetings) { _, newValue in AppSettings.detectMeetings = newValue }
        .onChange(of: saveMeetingAudio) { _, newValue in AppSettings.saveMeetingAudio = newValue }
        .onChange(of: autoStopWhenCallEnds) { _, newValue in AppSettings.autoStopWhenCallEnds = newValue }
        .onChange(of: idleRecordingStopMinutes) { _, newValue in AppSettings.idleRecordingStopMinutes = newValue }
    }

    // MARK: Navigation

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(SettingsPage.allCases, id: \.self) { item in
                SettingsNavItem(title: item.title, isSelected: page == item) {
                    page = item
                }
            }

            Spacer()

            Text("Meets \(appVersion)")
                .font(.system(size: 11.5))
                .foregroundStyle(AppTheme.textSecondary)
                .padding(.horizontal, 10)
                .padding(.bottom, 4)
        }
        .padding(12)
        .padding(.top, 8)
        .frame(width: 170, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(AppTheme.bgPrimary)
    }

    @ViewBuilder
    private var pageContent: some View {
        switch page {
        case .general: generalPage
        case .recording: recordingPage
        case .ai: aiPage
        case .library: LibrarySettings()
        case .shortcuts: shortcutsPage
        }
    }

    // MARK: General

    @ViewBuilder
    private var generalPage: some View {
        SettingsGroup {
            SettingsRow("Your name", help: "Shown for your own lines in transcripts, summaries and exports instead of \"You\".") {
                TextField("You", text: $myName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 170)
            }
            SettingsRow("Appearance", help: "How the main window looks. The overlay always stays dark.") {
                settingsMenu("Appearance", selection: $appTheme) {
                    ForEach(AppTheme.Mode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
            }
            SettingsRow(
                "Open at login",
                hint: openAtLoginError,
                hintColor: AppTheme.danger,
                help: "Meets starts in the menu bar when you log in, so it can notice calls."
            ) {
                settingsSwitch("Open at login", isOn: Binding(get: { openAtLogin }, set: { setOpenAtLogin($0) }))
            }
            SettingsRow("Hide from screen share", help: "Meets's windows don't show up when you share your screen in Zoom, Google Meet and other apps.") {
                settingsSwitch("Hide from screen share", isOn: $hideFromScreenShare)
            }
            SettingsRow("Show meetings in Spotlight", help: "Titles, summaries, tags and transcripts, indexed on this Mac.") {
                settingsSwitch("Show meetings in Spotlight", isOn: $indexInSpotlight)
            }
        }

        SettingsGroup("Notify me") {
            SettingsRow("When a summary is ready", help: "While you're in another app. Click it to open the meeting.") {
                settingsSwitch("When a summary is ready", isOn: $notifySummaryReady)
            }
            SettingsRow("When a call is detected", help: "While the overlay is hidden, with a Record button.") {
                settingsSwitch("When a call is detected", isOn: $notifyDetectedCalls)
            }
        }

        SettingsLink("Run setup again…") {
            openSetupWindow(id: SetupView.windowID)
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        .help("Check the microphone, permissions, Apple Intelligence and the speech model, as on first launch")
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    private func setOpenAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            openAtLoginError = nil
        } catch {
            openAtLoginError = error.localizedDescription
        }
        openAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: Recording

    @ViewBuilder
    private var recordingPage: some View {
        let checks = SetupChecks.shared
        SettingsGroup {
            SettingsRow("Speech engine", help: transcriptionEngine.settingsDescription + " Applies from the next recording.") {
                settingsMenu("Speech engine", selection: $transcriptionEngine) {
                    ForEach(TranscriptionEngine.allCases) { engine in
                        Text(engine.label).tag(engine)
                    }
                }
            }
            if transcriptionEngine == .whisper {
                SettingsRow(
                    "Whisper model",
                    hint: whisperModelHint,
                    hintColor: WhisperModelStore.shared.lastError == nil ? AppTheme.textSecondary : AppTheme.danger,
                    help: "Downloaded once and run on this Mac; audio is never uploaded. Base is fastest, Small is balanced, Large v3 is the most accurate but slowest and uses the most power."
                ) {
                    HStack(spacing: 10) {
                        whisperModelStatus
                        settingsMenu("Whisper model", selection: $whisperModel) {
                            ForEach(WhisperModel.allCases) { model in
                                Text(model.label).tag(model)
                            }
                        }
                    }
                } accessory: {
                    if WhisperModelStore.shared.isInstalled(whisperModel), WhisperModelStore.shared.installingModel == nil {
                        SettingsLink("Remove") { WhisperModelStore.shared.remove(whisperModel) }
                    }
                }
            }
            SettingsRow(
                "Language",
                hint: appleSpeechLacksLanguage
                    ? "Apple Speech can't transcribe \(TranscriptionLanguage.displayName(for: transcriptionLanguage)). Choose Whisper."
                    : transcriptionEngine == .appleSpeech ? speechModelHint(checks) : nil,
                hintColor: appleSpeechLacksLanguage ? AppTheme.warning : speechModelHintColor(checks),
                help: "The language people speak in your meetings. A meeting can use another one from its menu."
                    + (transcriptionEngine == .appleSpeech ? " Whisper knows more languages, Filipino among them." : "")
            ) {
                HStack(spacing: 10) {
                    if transcriptionEngine == .appleSpeech, !appleSpeechLacksLanguage {
                        speechModelStatus(checks)
                            .fixedSize()
                    }
                    settingsMenu("Language", selection: $transcriptionLanguage) {
                        Text(TranscriptionLanguage.displayName(for: TranscriptionLanguage.system)).tag(TranscriptionLanguage.system)
                        if transcriptionEngine == .whisper {
                            Text(TranscriptionLanguage.displayName(for: TranscriptionLanguage.detect)).tag(TranscriptionLanguage.detect)
                        }
                        Divider()
                        ForEach(languageChoices, id: \.code) { choice in
                            Text(choice.name).tag(choice.code)
                        }
                        // A language from the other engine's list, or an earlier version, keeps its row.
                        if transcriptionLanguage != TranscriptionLanguage.system,
                           transcriptionEngine == .appleSpeech || transcriptionLanguage != TranscriptionLanguage.detect,
                           !languageChoices.contains(where: { $0.code == transcriptionLanguage }) {
                            Text(TranscriptionLanguage.displayName(for: transcriptionLanguage)).tag(transcriptionLanguage)
                        }
                    }
                }
            }
            .task(id: transcriptionEngine) { languageChoices = await TranscriptionLanguage.choices(for: transcriptionEngine) }
            .task(id: "\(transcriptionEngine)|\(transcriptionLanguage)") {
                appleSpeechLacksLanguage = transcriptionEngine == .appleSpeech
                    ? await !TranscriptionLanguage.appleSpeechSupports(transcriptionLanguage) : false
            }
            SettingsRow(
                "Tell speakers apart",
                hint: speakerModelHint,
                hintColor: SpeakerModelStore.shared.lastError == nil ? AppTheme.textSecondary : AppTheme.danger,
                help: "After each meeting, numbers the other people on the call (Speaker 1, Speaker 2…) from its saved meeting audio, on this Mac. Needs Record meeting audio and Keep audio for playback. Click a name in the transcript to rename it."
            ) {
                HStack(spacing: 10) {
                    speakerModelStatus
                    settingsSwitch("Tell speakers apart", isOn: $identifySpeakers)
                }
            } accessory: {
                if SpeakerModelStore.shared.isInstalled {
                    SettingsLink("Remove") { SpeakerModelStore.shared.remove() }
                }
            }

            SettingsRow(
                "Record meeting audio",
                hint: "Other people's voices, through the share picker",
                help: "At the start of a meeting, macOS asks you to pick what to share, so other people are labeled apart from you. Your microphone is always transcribed."
            ) {
                settingsSwitch("Record meeting audio", isOn: $captureMeetingAudioByDefault)
            }
            SettingsRow("Keep audio for playback", hint: savedAudioHint, help: "Keeps each meeting's audio on this Mac so you can play it from the transcript. Deleted with its meeting.") {
                settingsSwitch("Keep audio for playback", isOn: $saveMeetingAudio)
            } accessory: {
                if (savedAudioBytes ?? 0) > 0 {
                    SettingsLink("Delete all…") { isConfirmingDeleteAudio = true }
                }
            }
            SettingsRow(
                "Use my calendar",
                hint: calendarDenied ? "Meets isn't allowed to read your calendar." : "Names meetings after the event",
                hintColor: calendarDenied ? AppTheme.danger : AppTheme.textSecondary,
                help: "Names a meeting after the event it's recorded during, lists who was invited, and offers to record when an event is about to start. Read only, on this Mac."
            ) {
                settingsSwitch("Use my calendar", isOn: Binding(get: { useCalendar }, set: { setUseCalendar($0) }))
            } accessory: {
                if calendarDenied {
                    SettingsLink("Open Privacy Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
                    }
                }
            }
        }
        .task { await checks.refresh() }
        .task { await measureSavedAudio() }
        .alert("Delete all saved audio?", isPresented: $isConfirmingDeleteAudio) {
            Button("Delete All Audio", role: .destructive) {
                Task {
                    await Task.detached { MeetingAudioLibrary.deleteAll() }.value
                    await measureSavedAudio()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Transcripts and summaries are kept; only the recordings are removed. This cannot be undone.")
        }

        SettingsGroup("Automatic") {
            SettingsRow("Detect calls in any app or browser", help: "Notices calls by which app is using your microphone. For browsers it checks open tabs for a meeting link, which macOS asks you to allow once per browser.") {
                settingsSwitch("Detect calls in any app or browser", isOn: $detectMeetings)
            }
            SettingsRow("Stop when the call ends", help: "Shows a countdown you can cancel before it stops.") {
                settingsSwitch("Stop when the call ends", isOn: $autoStopWhenCallEnds)
            }
            SettingsRow("Stop after silence", help: "A silent recording shows a one-minute countdown, then stops and is summarized. Not while paused or during a detected call.") {
                settingsMenu("Stop after silence", selection: $idleRecordingStopMinutes) {
                    Text("15 minutes").tag(15)
                    Text("30 minutes").tag(30)
                    Text("1 hour").tag(60)
                    Text("Never").tag(0)
                }
            }
        }
    }

    /// "● Ready" next to the language once its speech model is installed, a spinner while it
    /// downloads, and Download when it isn't.
    @ViewBuilder
    private func speechModelStatus(_ checks: SetupChecks) -> some View {
        switch checks.speechModel {
        case .checking, .downloading:
            ProgressView().controlSize(.small)
        case .ready:
            SettingsStatusDot(text: "Ready", color: AppTheme.success)
                .help("The speech model for \(checks.speechLanguage ?? "this language") is downloaded")
        case .notDownloaded:
            Button("Download") { checks.downloadSpeechModel() }
                .help("Downloads the speech model from Apple once. Otherwise it downloads when your next meeting starts.")
        case .failed:
            SettingsStatusDot(text: "Unavailable", color: AppTheme.danger)
        }
    }

    private func speechModelHint(_ checks: SetupChecks) -> String? {
        switch checks.speechModel {
        case .downloading: "Downloading the speech model…"
        case .failed(let message): message
        default: nil
        }
    }

    private func speechModelHintColor(_ checks: SetupChecks) -> Color {
        if case .failed = checks.speechModel { return AppTheme.danger }
        return AppTheme.textSecondary
    }

    @ViewBuilder
    private var whisperModelStatus: some View {
        let store = WhisperModelStore.shared
        if store.installingModel == whisperModel {
            Button("Cancel") { store.cancelInstall() }
        } else if store.isInstalled(whisperModel) {
            SettingsStatusDot(text: "Ready", color: AppTheme.success)
        } else {
            Button("Download") { store.install(whisperModel) }
                .disabled(store.installingModel != nil)
        }
    }

    private var whisperModelHint: String? {
        let store = WhisperModelStore.shared
        if store.installingModel == whisperModel, let phase = store.installPhase {
            switch phase {
            case .downloading(let fraction): return "Downloading… \(Int(fraction * 100))%"
            case .optimizing: return "Optimizing for this Mac…"
            }
        }
        if let error = store.lastError { return error }
        if !store.isInstalled(whisperModel) { return "Meetings use Apple Speech until it's downloaded" }
        return nil
    }

    @ViewBuilder
    private var speakerModelStatus: some View {
        let store = SpeakerModelStore.shared
        if store.isInstalling {
            Button("Cancel") { store.cancelInstall() }
        } else if !store.isInstalled {
            Button("Download") { store.install() }
        }
    }

    private var speakerModelHint: String? {
        let store = SpeakerModelStore.shared
        if store.isInstalling { return "Downloading… \(Int(store.downloadFraction * 100))%" }
        if let error = store.lastError { return error }
        if !store.isInstalled { return "Needs a one-time model download" }
        return nil
    }

    private var savedAudioHint: String? {
        guard let bytes = savedAudioBytes, bytes > 0 else { return nil }
        return "\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) on this Mac"
    }

    private func measureSavedAudio() async {
        savedAudioBytes = await Task.detached(priority: .utility) { MeetingAudioLibrary.totalSize() }.value
    }

    private var calendarDenied: Bool {
        useCalendar && !CalendarService.shared.hasAccess && CalendarService.shared.status != .notDetermined
    }

    private func setUseCalendar(_ enabled: Bool) {
        useCalendar = enabled
        AppSettings.useCalendar = enabled
        let calendar = CalendarService.shared
        if enabled {
            Task {
                if await calendar.requestAccess() { calendar.start() }
            }
        } else {
            calendar.stop()
        }
    }

    // MARK: AI

    @ViewBuilder
    private var aiPage: some View {
        let checks = SetupChecks.shared
        SettingsGroup {
            SettingsRow(
                "Provider",
                hint: providerHint(checks),
                hintColor: providerIsReady(checks) ? AppTheme.textSecondary : AppTheme.warning,
                help: aiProvider.settingsDescription + " Writes live answers, summaries and action items."
            ) {
                HStack(spacing: 10) {
                    providerStatus(checks)
                    settingsMenu("Provider", selection: $aiProvider) {
                        ForEach(AIProvider.allCases) { provider in
                            Text(provider.label).tag(provider)
                        }
                    }
                }
            } accessory: {
                SettingsLink(connectionTest == .testing ? "Testing…" : "Test") {
                    Task { await testConnection() }
                }
                .disabled(connectionTest == .testing)
            }
            if let agent = aiProvider.cliAgent {
                SettingsRow("Model", help: "For summaries and questions after a meeting. Custom… takes any model name the tool accepts.") {
                    ModelPicker(
                        title: "Model",
                        value: agent == .claude ? $claudeModel : $codexModel,
                        choices: agent.modelChoices,
                        emptyLabel: agent == .claude ? nil : "Codex default"
                    )
                }
                SettingsRow("Model during calls", help: "For questions asked during a call, where a quick answer matters most. Same as above uses the model above.") {
                    ModelPicker(
                        title: "Model during calls",
                        value: agent == .claude ? $claudeLiveModel : $codexLiveModel,
                        choices: agent.modelChoices,
                        emptyLabel: "Same as above"
                    )
                }
                SettingsRow("Search the web", help: "Lets \(agent.label) look things up for questions that need current or outside knowledge. Search queries leave your Mac and may carry words from the meeting.") {
                    settingsSwitch("Search the web", isOn: $aiWebSearchEnabled)
                }
                SettingsRow("Fall back when unavailable", help: "If \(agent.label) isn't signed in or is out of usage, use \(agent == .claude ? "Codex" : "Claude"), then Apple Intelligence. The meeting then goes to that tool's company instead.") {
                    settingsSwitch("Fall back when unavailable", isOn: $aiFallbackEnabled)
                }
            }
            SettingsRow("Summary template", help: summaryTemplate.guidance + " A meeting can use another template from its menu.") {
                settingsMenu("Summary template", selection: $summaryTemplate) {
                    ForEach(SummaryTemplate.allCases) { template in
                        Text(template.label).tag(template)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Your instructions")
                    .font(.system(size: 13))
                    .foregroundStyle(AppTheme.textPrimary)
                    .help("Added to every summary")
                ZStack(alignment: .topLeading) {
                    if summaryInstructions.isEmpty {
                        Text("For example: Write in British English")
                            .font(.system(size: 13))
                            .foregroundStyle(AppTheme.textSecondary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $summaryInstructions)
                        .font(.system(size: 13))
                        .scrollContentBackground(.hidden)
                        .padding(6)
                }
                .frame(height: 64)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(AppTheme.bgInput))
            }
            .padding(.vertical, 10)
        }
    }

    enum ConnectionTest: Equatable {
        case idle, testing, passed
        case failed(String)
    }

    private func providerIsReady(_ checks: SetupChecks) -> Bool {
        if let agent = aiProvider.cliAgent { return checks.tools[agent] == .ready || checks.tools[agent] == .checking }
        return FoundationModelsClient.isAvailable
    }

    private func providerHint(_ checks: SetupChecks) -> String? {
        switch connectionTest {
        case .passed: return "\(aiProvider.label) answered"
        case .failed(let message): return message
        case .idle, .testing: break
        }
        guard let agent = aiProvider.cliAgent else {
            return FoundationModelsClient.isAvailable ? "On this Mac" : FoundationModelsClient.availabilityMessage
        }
        switch checks.tools[agent] {
        case .notInstalled: return "Install \(agent == .claude ? "Claude Code" : "the Codex CLI") first"
        case .signedOut: return "Run `\(agent == .claude ? "claude" : "codex login")` in Terminal to sign in"
        default: return "Uses your \(agent == .claude ? "Claude" : "ChatGPT") subscription"
        }
    }

    @ViewBuilder
    private func providerStatus(_ checks: SetupChecks) -> some View {
        if let agent = aiProvider.cliAgent {
            switch checks.tools[agent] ?? .checking {
            case .checking: ProgressView().controlSize(.small)
            case .ready: SettingsStatusDot(text: "Ready", color: AppTheme.success)
            case .signedOut: SettingsStatusDot(text: "Signed out", color: AppTheme.warning)
            case .notInstalled: SettingsStatusDot(text: "Not installed", color: AppTheme.warning)
            }
        } else if FoundationModelsClient.isAvailable {
            SettingsStatusDot(text: "Ready", color: AppTheme.success)
        } else {
            SettingsStatusDot(text: "Unavailable", color: AppTheme.warning)
        }
    }

    private func testConnection() async {
        connectionTest = .testing
        do {
            try await AIService().testConnection()
            connectionTest = .passed
        } catch {
            connectionTest = .failed(error.localizedDescription)
        }
    }

    // MARK: Shortcuts

    @ViewBuilder
    private var shortcutsPage: some View {
        SettingsGroup("Work in any app") {
            ForEach(HotKeyAction.allCases) { action in
                HotKeyRecorderRow(action: action)
            }
        }
        Text("Click a shortcut to record a new one. Delete clears it, Esc keeps the old one.")
            .font(.system(size: 12))
            .foregroundStyle(AppTheme.textSecondary)
    }

    // MARK: Controls

    private func settingsSwitch(_ label: String, isOn: Binding<Bool>) -> some View {
        Toggle(label, isOn: isOn)
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
    }

    private func settingsMenu<Value: Hashable, Content: View>(
        _ label: String,
        selection: Binding<Value>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Picker(label, selection: selection, content: content)
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
    }
}

// MARK: - Building blocks

private struct SettingsNavItem: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                .foregroundStyle(isSelected ? AppTheme.textPrimary : AppTheme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isSelected ? AppTheme.bgInput : (isHovered ? AppTheme.bgHover : .clear))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .clickableCursor()
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Rows under an optional small gray heading, with hairlines between them and no card.
private struct SettingsGroup<Content: View>: View {
    let title: String?
    @ViewBuilder var content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                Text(title.uppercased())
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.4)
                    .foregroundStyle(AppTheme.textSecondary)
                    .padding(.bottom, 2)
            }
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 {
                            Rectangle()
                                .fill(AppTheme.border)
                                .frame(height: 1)
                        }
                        row
                    }
                }
            }
        }
    }
}

/// One line: a title (with a short gray hint under it when there's one), the control on the
/// trailing edge, and an optional link after the hint. Longer explanations go in `help`.
private struct SettingsRow<Control: View, Accessory: View>: View {
    let title: String
    var hint: String?
    var hintColor: Color = AppTheme.textSecondary
    var help: String?
    @ViewBuilder var control: Control
    @ViewBuilder var accessory: Accessory

    init(
        _ title: String,
        hint: String? = nil,
        hintColor: Color = AppTheme.textSecondary,
        help: String? = nil,
        @ViewBuilder control: () -> Control,
        @ViewBuilder accessory: () -> Accessory = { EmptyView() }
    ) {
        self.title = title
        self.hint = hint
        self.hintColor = hintColor
        self.help = help
        self.control = control()
        self.accessory = accessory()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(AppTheme.textPrimary)
                HStack(spacing: 6) {
                    if let hint {
                        Text(hint)
                            .font(.system(size: 11.5))
                            .foregroundStyle(hintColor)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    accessory
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(help ?? "")

            // Controls keep their natural size: the title and hint wrap instead, so a status
            // word or menu can never be squeezed into a letter-per-line column.
            control
                .fixedSize()
                .layoutPriority(1)
        }
        .padding(.vertical, 7)
        .frame(minHeight: 40)
    }
}

/// A menu of a tool's models, each with what it's good for under its name, plus Custom… for
/// typing a name that isn't listed. A saved name that isn't in the list (typed earlier, or
/// retired) shows as custom, so it's never lost.
private struct ModelPicker: View {
    let title: String
    @Binding var value: String
    let choices: [CLIAgent.ModelChoice]
    /// The label for an empty value (the tool's default), or nil if empty isn't offered.
    let emptyLabel: String?

    @State private var isCustom = false

    var body: some View {
        HStack(spacing: 8) {
            if isCustom {
                TextField("Model name", text: $value)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 140)
            }
            Menu {
                if let emptyLabel {
                    item(emptyLabel, detail: nil, isOn: !isCustom && value.isEmpty) { select("") }
                }
                ForEach(choices) { choice in
                    item(choice.label, detail: choice.detail, isOn: !isCustom && value == choice.id) { select(choice.id) }
                }
                Divider()
                item("Custom…", detail: "Type any model name the tool accepts", isOn: isCustom) { isCustom = true }
            } label: {
                Text(currentLabel)
            }
            .menuStyle(.button)
            .fixedSize()
            .accessibilityLabel(title)
        }
        .onAppear { isCustom = Self.isCustom(value, choices: choices, allowsEmpty: emptyLabel != nil) }
        .onChange(of: choices) { _, newChoices in
            isCustom = Self.isCustom(value, choices: newChoices, allowsEmpty: emptyLabel != nil)
        }
    }

    private var currentLabel: String {
        if isCustom { return "Custom" }
        if value.isEmpty, let emptyLabel { return emptyLabel }
        return choices.first { $0.id == value }?.label ?? value
    }

    private func select(_ id: String) {
        isCustom = false
        value = id
    }

    /// A checkable menu item; the second text is the item's subtitle.
    private func item(_ label: String, detail: String?, isOn: Bool, action: @escaping () -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { _ in action() })) {
            Text(label)
            if let detail {
                Text(detail)
            }
        }
    }

    private static func isCustom(_ value: String, choices: [CLIAgent.ModelChoice], allowsEmpty: Bool) -> Bool {
        if value.isEmpty { return !allowsEmpty }
        return !choices.contains { $0.id == value }
    }
}

/// "● Ready": a colored dot and word for a status.
private struct SettingsStatusDot: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text)
                .lineLimit(1)
        }
        .font(.system(size: 12))
        .foregroundStyle(color)
        // Never squeezed by a wide menu beside it.
        .fixedSize()
    }
}

/// Gray text that turns primary on hover, for small actions (Run setup again…, Delete all…).
private struct SettingsLink: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(isHovered ? AppTheme.textPrimary : AppTheme.textSecondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .clickableCursor()
        .onHover { isHovered = $0 }
    }
}

/// A global hot key: shows its keys, and records new ones when clicked.
private struct HotKeyRecorderRow: View {
    let action: HotKeyAction
    @State private var isRecording = false
    @State private var monitor: Any?
    private var hotKeys: GlobalHotKeys { .shared }

    var body: some View {
        let _ = hotKeys.revision
        let combo = hotKeys.combo(for: action)
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(action.title)
                    .font(.system(size: 13))
                    .foregroundStyle(AppTheme.textPrimary)
                if hotKeys.conflicts.contains(action), combo != nil {
                    Text("macOS wouldn't register this shortcut. Record a different one.")
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.danger)
                }
            }
            Spacer(minLength: 12)
            if combo != nil, !isRecording, combo != action.defaultCombo || action.defaultCombo == nil {
                Button {
                    hotKeys.set(action.defaultCombo, for: action)
                } label: {
                    Image(systemName: action.defaultCombo == nil ? "xmark.circle.fill" : "arrow.uturn.backward.circle.fill")
                        .foregroundStyle(AppTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .clickableCursor()
                .help(action.defaultCombo == nil ? "Clear" : "Back to \(action.defaultCombo!.displayString)")
            }
            Button(action: toggleRecording) {
                Group {
                    if isRecording {
                        Text("Type a shortcut…")
                            .foregroundStyle(AppTheme.accent)
                    } else if let combo {
                        Text(combo.symbols.joined(separator: " "))
                            .foregroundStyle(AppTheme.textPrimary)
                    } else {
                        Text("Record Shortcut")
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .frame(minWidth: 120, minHeight: 24)
                .padding(.horizontal, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(isRecording ? AppTheme.accent : AppTheme.border, lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .clickableCursor()
            .accessibilityLabel("\(action.title) shortcut")
            .accessibilityValue(combo?.displayString ?? "None")
        }
        .frame(minHeight: 40)
        .onDisappear { stopRecording() }
    }

    private func toggleRecording() {
        isRecording ? stopRecording() : startRecording()
    }

    private func startRecording() {
        isRecording = true
        hotKeys.suspend(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch Int(event.keyCode) {
            case kVK_Escape where event.modifierFlags.intersection([.command, .option, .control]).isEmpty:
                stopRecording()
            case kVK_Delete where event.modifierFlags.intersection([.command, .option, .control]).isEmpty:
                stopRecording()
                hotKeys.set(nil, for: action)
            default:
                guard let combo = HotKeyCombo(event: event) else { NSSound.beep(); return nil }
                stopRecording()
                hotKeys.set(combo, for: action)
            }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard isRecording else { return }
        isRecording = false
        hotKeys.suspend(false)
    }
}

#Preview {
    SettingsView()
        .frame(width: 900, height: 640)
}

/// Back up or export the whole library to a folder, and delete old meetings.
private struct LibrarySettings: View {
    @Environment(\.modelContext) private var modelContext
    @State private var includeAudio = AppSettings.testSafeDefaults.object(forKey: "backupIncludesAudio") as? Bool ?? true
    @State private var isWorking = false
    @State private var status: String?
    @State private var lastFolder: URL?
    @State private var failure: String?
    @State private var retentionDays = MeetingRetention.days
    /// A new setting that would delete meetings right away, waiting for the user to confirm.
    @State private var pendingDays: Int?
    @State private var pendingCount = 0
    @State private var retentionStatus: String?

    var body: some View {
        SettingsGroup {
            SettingsRow(
                "Back up all meetings",
                hint: failure ?? status,
                hintColor: failure == nil ? AppTheme.textSecondary : AppTheme.danger,
                help: "A copy of the meetings database, a Markdown file per meeting and a README on restoring, in a new folder you choose."
            ) {
                HStack(spacing: 8) {
                    if isWorking { ProgressView().controlSize(.small) }
                    Button("Back Up…") { choose(.backup(includeAudio: includeAudio)) }
                        .disabled(isWorking)
                }
            } accessory: {
                if let lastFolder, !isWorking {
                    SettingsLink("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([lastFolder]) }
                }
            }
            SettingsRow("Export as Markdown", help: "One file per meeting, readable in any app. Archived meetings go in a subfolder.") {
                Button("Export…") { choose(.markdown) }
                    .disabled(isWorking)
            }
            SettingsRow(
                "Delete meetings older than",
                hint: retentionStatus ?? "Pinned meetings are kept",
                help: "Deletes meetings, with their audio, once they're older than this. Checked at launch and every few hours. The meeting being recorded is never deleted."
            ) {
                Picker("Delete meetings older than", selection: Binding(get: { retentionDays }, set: changeRetention)) {
                    Text("Never").tag(0)
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                    Text("6 months").tag(182)
                    Text("1 year").tag(365)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }
        }
        .onChange(of: includeAudio) { _, value in AppSettings.testSafeDefaults.set(value, forKey: "backupIncludesAudio") }
        .alert(
            "Delete \(pendingCount) \(pendingCount == 1 ? "meeting" : "meetings") now?",
            isPresented: Binding(get: { pendingDays != nil }, set: { if !$0 { pendingDays = nil } })
        ) {
            Button("Delete Meetings", role: .destructive) {
                guard let days = pendingDays else { return }
                retentionDays = days
                MeetingRetention.days = days
                let deleted = MeetingRetention.apply(context: modelContext)
                retentionStatus = "Deleted \(deleted) old \(deleted == 1 ? "meeting" : "meetings"). Others are deleted as they pass \(Self.label(for: days))."
                pendingDays = nil
            }
            Button("Cancel", role: .cancel) { pendingDays = nil }
        } message: {
            Text("They're older than \(Self.label(for: pendingDays ?? 0)), along with their audio. Pinned meetings are kept. This cannot be undone. Back up first if you might want them.")
        }
        #if DEBUG
        .task { registerTestCommands() }
        #endif
    }

    private static func label(for days: Int) -> String {
        switch days {
        case 182: "6 months"
        case 365: "1 year"
        default: "\(days) days"
        }
    }

    /// Turning it on (or shortening it) asks first when it would delete meetings now.
    private func changeRetention(_ days: Int) {
        let count = MeetingRetention.expired(olderThan: days, in: modelContext, keeping: MeetingRetention.inUse).count
        if days > 0, count > 0 {
            pendingCount = count
            pendingDays = days
        } else {
            retentionDays = days
            MeetingRetention.days = days
        }
    }

    private func choose(_ kind: LibraryBackup.Kind) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose where to put the new folder."
        // Backing up offers to include the saved audio, in the panel itself.
        var audioBox: NSButton?
        if case .backup = kind {
            let box = NSButton(checkboxWithTitle: "Include saved audio (can take a lot of space)", target: nil, action: nil)
            box.state = includeAudio ? .on : .off
            let container = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 36))
            box.frame.origin = NSPoint(x: 12, y: 9)
            box.sizeToFit()
            container.addSubview(box)
            panel.accessoryView = container
            panel.isAccessoryViewDisclosed = true
            audioBox = box
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var chosen = kind
        if let audioBox {
            includeAudio = audioBox.state == .on
            chosen = .backup(includeAudio: includeAudio)
        }
        Task { await write(chosen, to: url) }
    }

    @discardableResult
    private func write(_ kind: LibraryBackup.Kind, to url: URL) async -> String {
        isWorking = true
        failure = nil
        defer { isWorking = false }
        do {
            let result = try await LibraryBackup.run(kind, to: url, context: modelContext)
            lastFolder = result.folder
            status = "\(result.meetingCount) meetings saved to \u{201C}\(result.folder.lastPathComponent)\u{201D}."
            return result.folder.path
        } catch {
            failure = error.localizedDescription
            return "failed: \(error.localizedDescription)"
        }
    }

    #if DEBUG
    private func registerTestCommands() {
        // libraryBackup:<folder>,<audio|noaudio|markdown>: the Back Up / Export buttons, without the panel.
        E2EDriver.shared.register("libraryBackup") { argument in
            let parts = argument.split(separator: ",").map(String.init)
            guard parts.count == 2 else { throw E2EError("libraryBackup:<folder>,<audio|noaudio|markdown>") }
            let kind: LibraryBackup.Kind = parts[1] == "markdown" ? .markdown : .backup(includeAudio: parts[1] == "audio")
            return await write(kind, to: URL(filePath: parts[0]))
        }
        // retention:<days>: the Delete old meetings menu (asks first if it would delete now).
        E2EDriver.shared.register("retention") { argument in
            changeRetention(Int(argument) ?? 0)
            return pendingDays != nil ? "asking to delete \(pendingCount)" : "set \(MeetingRetention.days)"
        }
    }
    #endif
}
