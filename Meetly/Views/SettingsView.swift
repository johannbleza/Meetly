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
    case general, transcription, ai, meetings, overlay, shortcuts

    var title: String {
        switch self {
        case .general: "General"
        case .transcription: "Transcription"
        case .ai: "AI"
        case .meetings: "Meetings"
        case .overlay: "Overlay"
        case .shortcuts: "Shortcuts"
        }
    }
}

struct SettingsView: View {
    @Environment(\.openWindow) private var openSetupWindow
    @State private var page: SettingsPage = .general
    @State private var transcriptionEngine = AppSettings.transcriptionEngine
    @State private var whisperModel = AppSettings.whisperModel
    @State private var transcriptionLanguage = AppSettings.transcriptionLanguage
    @State private var appleSpeechHasLanguage = true
    @State private var myName = AppSettings.myName
    @State private var summaryTemplate = AppSettings.summaryTemplate
    @State private var summaryInstructions = AppSettings.summaryInstructions
    @State private var notifySummaryReady = AppSettings.notifySummaryReady
    @State private var indexInSpotlight = AppSettings.indexInSpotlight
    @State private var notifyDetectedCalls = AppSettings.notifyDetectedCalls
    @State private var useCalendar = AppSettings.useCalendar
    @State private var identifySpeakers = AppSettings.identifySpeakers
    @State private var aiProvider = AppSettings.aiProvider
    @State private var claudeModel = AppSettings.claudeModel
    @State private var codexModel = AppSettings.codexModel
    @State private var claudeLiveModel = AppSettings.claudeLiveModel
    @State private var codexLiveModel = AppSettings.codexLiveModel
    @State private var aiWebSearchEnabled = AppSettings.aiWebSearchEnabled
    @State private var aiFallbackEnabled = AppSettings.aiFallbackEnabled
    @State private var autoAnswerQuestions = AppSettings.autoAnswerQuestions
    @State private var overlayOpacity = AppSettings.overlayOpacity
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
    @State private var statusMessage: String?
    @State private var isTesting = false
    @AppStorage(AppSettings.appThemeKey) private var appTheme: AppTheme.Mode = .system

    var body: some View {
        HStack(spacing: 0) {
            navigation
            AppDivider()
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    Text(page.title)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(AppTheme.textPrimary)
                    pageContent
                }
                .padding(.horizontal, 40)
                .padding(.top, 30)
                .padding(.bottom, 40)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(AppTheme.bgSidebar)
        }
        .onChange(of: transcriptionEngine) { _, newValue in AppSettings.transcriptionEngine = newValue }
        .onChange(of: whisperModel) { _, newValue in AppSettings.whisperModel = newValue }
        .onChange(of: transcriptionLanguage) { _, newValue in AppSettings.transcriptionLanguage = newValue }
        .onChange(of: myName) { _, newValue in AppSettings.myName = newValue }
        .onChange(of: summaryTemplate) { _, newValue in AppSettings.summaryTemplate = newValue }
        .onChange(of: summaryInstructions) { _, newValue in AppSettings.summaryInstructions = newValue }
        .onChange(of: notifySummaryReady) { _, newValue in AppSettings.notifySummaryReady = newValue }
        .onChange(of: indexInSpotlight) { _, newValue in
            AppSettings.indexInSpotlight = newValue
            MeetingSpotlightIndex.shared.settingChanged()
        }
        .onChange(of: notifyDetectedCalls) { _, newValue in AppSettings.notifyDetectedCalls = newValue }
        .onChange(of: identifySpeakers) { _, newValue in AppSettings.identifySpeakers = newValue }
        .onChange(of: aiProvider) { _, newValue in
            AppSettings.aiProvider = newValue
            statusMessage = nil
        }
        .onChange(of: claudeModel) { _, newValue in
            AppSettings.claudeModel = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        .onChange(of: codexModel) { _, newValue in
            AppSettings.codexModel = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        .onChange(of: claudeLiveModel) { _, newValue in
            AppSettings.claudeLiveModel = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        .onChange(of: codexLiveModel) { _, newValue in
            AppSettings.codexLiveModel = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        .onChange(of: aiWebSearchEnabled) { _, newValue in AppSettings.aiWebSearchEnabled = newValue }
        .onChange(of: aiFallbackEnabled) { _, newValue in AppSettings.aiFallbackEnabled = newValue }
        .onChange(of: autoAnswerQuestions) { _, newValue in AppSettings.autoAnswerQuestions = newValue }
        .onChange(of: overlayOpacity) { _, newValue in AppSettings.overlayOpacity = newValue }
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

            VStack(alignment: .leading, spacing: 8) {
                Text("Meets \(appVersion)")
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.textSecondary)
                SettingsTextButton(title: "Quit Meets") {
                    NSApplication.shared.terminate(nil)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 4)
        }
        .padding(12)
        .padding(.top, 8)
        .frame(width: 190, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(AppTheme.bgPrimary)
    }

    @ViewBuilder
    private var pageContent: some View {
        switch page {
        case .general: generalPage
        case .transcription: transcriptionPage
        case .ai: aiPage
        case .meetings: meetingsPage
        case .overlay: overlayPage
        case .shortcuts: shortcutsPage
        }
    }

    // MARK: General

    @ViewBuilder
    private var generalPage: some View {
        SettingsSection("Privacy") {
            SettingsRow(
                title: "Hide from screen share",
                subtitle: hideFromScreenShare
                    ? "Meets's windows don't show up when you share your screen in Zoom, Google Meet and other apps."
                    : "Other people can see Meets's windows when you share your screen."
            ) {
                settingsSwitch("Hide from screen share", isOn: $hideFromScreenShare)
            }
        }

        SettingsSection("You") {
            SettingsRow(
                title: "Your name",
                subtitle: "Shown for your own lines in transcripts, summaries and exports instead of \"You\". A meeting can use another name: click a name in its transcript."
            ) {
                TextField("You", text: $myName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
            }
        }

        SettingsSection("Notifications", footer: "Posted by Meets on this Mac. macOS asks for permission the first time.") {
            SettingsRow(title: "Summary ready", subtitle: "When a meeting's summary is written while you're in another app. Click it to open the meeting.") {
                settingsSwitch("Summary ready", isOn: $notifySummaryReady)
            }
            SettingsRow(title: "Call detected", subtitle: "When a call starts while the overlay is hidden, with a Record button.") {
                settingsSwitch("Call detected", isOn: $notifyDetectedCalls)
            }
        }

        SettingsSection("Spotlight and Shortcuts", footer: "Spotlight's index stays on this Mac. In Shortcuts, Meets can start and stop a recording and answer a question about your last meeting.") {
            SettingsRow(title: "Show meetings in Spotlight", subtitle: "Titles, summaries, tags and transcripts, searchable from Spotlight. Click a result to open the meeting.") {
                settingsSwitch("Show meetings in Spotlight", isOn: $indexInSpotlight)
            }
        }

        SettingsSection("Setup") {
            SettingsRow(title: "Set up Meets", subtitle: "Check the microphone, the AI tools' sign-in and the transcription model, as on first launch.") {
                Button("Open Setup…") {
                    openSetupWindow(id: SetupView.windowID)
                    NSApplication.shared.activate(ignoringOtherApps: true)
                }
            }
        }

        SettingsSection("Startup and appearance") {
            SettingsRow(
                title: "Open at login",
                subtitle: openAtLoginError ?? "Meets starts in the menu bar when you log in, so it can notice calls. Open the window from the menu bar or the Dock.",
                subtitleColor: openAtLoginError == nil ? AppTheme.textSecondary : AppTheme.danger
            ) {
                settingsSwitch("Open Meets at login", isOn: Binding(get: { openAtLogin }, set: { setOpenAtLogin($0) }))
            }

            SettingsRow(
                title: "Theme",
                subtitle: "How the main window looks. The overlay and notch always stay dark."
            ) {
                settingsMenu("Theme", selection: $appTheme) {
                    ForEach(AppTheme.Mode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
            }
        }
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

    // MARK: Transcription

    @ViewBuilder
    private var transcriptionPage: some View {
        SettingsSection("Speech to text", footer: "Changes apply to your next meeting.") {
            SettingsRow(title: "Engine", subtitle: transcriptionEngine.settingsDescription) {
                settingsMenu("Engine", selection: $transcriptionEngine) {
                    ForEach(TranscriptionEngine.allCases) { engine in
                        Text(engine.label).tag(engine)
                    }
                }
            }

            SettingsRow(title: "Language", subtitle: languageSubtitle) {
                settingsMenu("Language", selection: $transcriptionLanguage) {
                    Text(TranscriptionLanguage.displayName(for: TranscriptionLanguage.system)).tag(TranscriptionLanguage.system)
                    Text(TranscriptionLanguage.displayName(for: TranscriptionLanguage.detect)).tag(TranscriptionLanguage.detect)
                    Divider()
                    ForEach(TranscriptionLanguage.choices, id: \.code) { choice in
                        Text(choice.name).tag(choice.code)
                    }
                }
            }
            .task(id: "\(transcriptionEngine)-\(transcriptionLanguage)") {
                if transcriptionEngine == .appleSpeech {
                    appleSpeechHasLanguage = await TranscriptionLanguage.appleSpeechSupports(transcriptionLanguage)
                } else {
                    appleSpeechHasLanguage = true
                }
            }

            if transcriptionEngine == .whisper {
                SettingsRow(title: "Whisper model", subtitle: "Larger models are more accurate but slower.") {
                    settingsMenu("Model", selection: $whisperModel) {
                        ForEach(WhisperModel.allCases) { model in
                            Text(model.label).tag(model)
                        }
                    }
                }

                whisperModelStatus
            }
        }

        if transcriptionEngine == .whisper, let error = WhisperModelStore.shared.lastError {
            SettingsFootnote(text: error, color: AppTheme.danger)
        }

        speakersSection
    }

    @ViewBuilder
    private var speakersSection: some View {
        let store = SpeakerModelStore.shared
        SettingsSection(
            "Speakers",
            footer: "Your lines come from your microphone. The people on the call share the meeting audio, so they're told apart after the meeting from its saved audio, on this Mac. Click a name in a transcript to rename that speaker."
        ) {
            if store.isInstalling {
                SettingsRow(title: "Downloading speaker models", subtitle: "\(Int(store.downloadFraction * 100))% of about 11 MB.") {
                    HStack(spacing: 12) {
                        ProgressView(value: store.downloadFraction).frame(width: 120)
                        Button("Cancel") { store.cancelInstall() }
                    }
                }
            } else if store.isInstalled {
                SettingsRow(
                    title: "Tell speakers apart",
                    subtitle: identifySpeakers
                        ? "After each meeting, lines from the meeting audio are labeled Speaker 1, Speaker 2, … Needs saved meeting audio."
                        : "Off. You can still run it from a meeting's menu ▸ Identify Speakers."
                ) {
                    settingsSwitch("Tell speakers apart", isOn: $identifySpeakers)
                }
                SettingsRow(title: "Speaker models downloaded", subtitle: "About 11 MB. Everything runs on this Mac.") {
                    Button("Remove") { store.remove() }
                }
            } else {
                SettingsRow(
                    title: "Tell speakers apart",
                    subtitle: "Downloads about 11 MB of speaker models once, from the same place as the Whisper models. After that, nothing leaves this Mac."
                ) {
                    Button("Download") { store.install() }
                }
            }
        }
        if let error = store.lastError {
            SettingsFootnote(text: error, color: AppTheme.danger)
        }
    }

    @ViewBuilder
    private var whisperModelStatus: some View {
        let store = WhisperModelStore.shared

        if store.installingModel == whisperModel, let phase = store.installPhase {
            switch phase {
            case .downloading(let fraction):
                SettingsRow(title: "Downloading model", subtitle: "\(Int(fraction * 100))% downloaded.") {
                    HStack(spacing: 12) {
                        ProgressView(value: fraction)
                            .frame(width: 120)
                        Button("Cancel") { store.cancelInstall() }
                    }
                }
            case .optimizing:
                SettingsRow(title: "Optimizing for this Mac", subtitle: "This can take a few minutes.") {
                    ProgressView().controlSize(.small)
                }
            }
        } else if store.isInstalled(whisperModel) {
            SettingsRow(
                title: "Model downloaded",
                subtitle: "Ready for your next meeting.",
                status: .init(text: "Ready", color: AppTheme.success)
            ) {
                Button("Remove") { store.remove(whisperModel) }
            }
        } else {
            SettingsRow(
                title: "Model not downloaded",
                subtitle: "Until it's downloaded, meetings use Apple Speech.",
                status: .init(text: "Not installed", color: AppTheme.warning)
            ) {
                Button("Download") { store.install(whisperModel) }
                    .disabled(store.installingModel != nil)
            }
        }
    }

    // MARK: AI

    @ViewBuilder
    private var aiPage: some View {
        SettingsSection("Provider", footer: "Used for live answers, summaries and action items.") {
            SettingsRow(title: "Provider", subtitle: aiProvider.settingsDescription) {
                settingsMenu("Provider", selection: $aiProvider) {
                    ForEach(AIProvider.allCases) { provider in
                        Text(provider.label).tag(provider)
                    }
                }
            }

            if let agent = aiProvider.cliAgent {
                SettingsRow(
                    title: "\(agent.label) command-line tool",
                    subtitle: agent.isInstalled ? "Found the `\(agent.command)` command-line tool." : agent.setupMessage,
                    status: agent.isInstalled
                        ? .init(text: "Installed", color: AppTheme.success)
                        : .init(text: "Not found", color: AppTheme.warning)
                ) {
                    EmptyView()
                }
            } else {
                SettingsRow(
                    title: "Apple Intelligence",
                    subtitle: FoundationModelsClient.isAvailable
                        ? "AI answers and post-meeting summaries run on-device."
                        : (FoundationModelsClient.availabilityMessage ?? "Apple Intelligence is unavailable."),
                    status: FoundationModelsClient.isAvailable
                        ? .init(text: "Ready", color: AppTheme.success)
                        : .init(text: "Unavailable", color: AppTheme.warning)
                ) {
                    EmptyView()
                }
            }

            testConnectionRow(isEnabled: aiProvider.cliAgent?.isInstalled ?? FoundationModelsClient.isAvailable)
        }

        if let agent = aiProvider.cliAgent {
            SettingsSection("Options") {
                SettingsRow(
                    title: "Model",
                    subtitle: agent == .claude
                        ? "For summaries and questions after a meeting. A model name or alias such as sonnet, opus, or haiku."
                        : "For summaries and questions after a meeting. Leave empty to use the default model for your Codex plan."
                ) {
                    Group {
                        switch agent {
                        case .claude:
                            TextField("Model", text: $claudeModel)
                        case .codex:
                            TextField("Model", text: $codexModel, prompt: Text("Codex default"))
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .frame(width: 160)
                }

                SettingsRow(
                    title: "Model during calls",
                    subtitle: "For questions in the overlay while recording, where a quick answer matters most. Leave empty to use the model above."
                ) {
                    Group {
                        switch agent {
                        case .claude:
                            TextField("Model during calls", text: $claudeLiveModel, prompt: Text("Same as above"))
                        case .codex:
                            TextField("Model during calls", text: $codexLiveModel, prompt: Text("Same as above"))
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .frame(width: 160)
                }

                SettingsRow(
                    title: "Allow web search for questions",
                    subtitle: "Lets \(agent.label) search the web when a question needs current facts or knowledge outside the meeting transcript. Summaries stay transcript-only."
                ) {
                    settingsSwitch("Allow web search for questions", isOn: $aiWebSearchEnabled)
                }

                SettingsRow(
                    title: "Use another AI when \(agent.label) can't answer",
                    subtitle: "If \(agent.label) isn't installed, is signed out or has reached its usage limit, Meets asks \(agent == .claude ? "Codex" : "Claude"), then Apple Intelligence. The meeting is then sent to \(agent == .claude ? "OpenAI" : "Anthropic") instead."
                ) {
                    settingsSwitch("Use another AI when \(agent.label) can't answer", isOn: $aiFallbackEnabled)
                }
            }
        }

        SettingsSection("During calls", footer: "When someone asks you something, the overlay and the notch offer to answer it. The Auto chip there turns this on or off for one call.") {
            SettingsRow(
                title: "Answer questions automatically",
                subtitle: "Writes an answer you can read out as soon as the other side asks you a question, without a click. Each question uses \(aiProvider.label)."
            ) {
                settingsSwitch("Answer questions automatically", isOn: $autoAnswerQuestions)
            }
        }

        summariesSection
    }

    private func testConnectionRow(isEnabled: Bool) -> some View {
        SettingsRow(
            title: "Test connection",
            subtitle: statusMessage ?? "Checks that Meets can reach the selected AI."
        ) {
            HStack(spacing: 8) {
                if isTesting {
                    ProgressView().controlSize(.small)
                }
                Button("Test") {
                    Task { await testConnection() }
                }
                .disabled(isTesting || !isEnabled)
            }
        }
    }

    private func testConnection() async {
        isTesting = true
        defer { isTesting = false }

        do {
            try await AIService().testConnection()
            statusMessage = "Connection successful."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func measureSavedAudio() async {
        savedAudioBytes = await Task.detached(priority: .utility) { MeetingAudioLibrary.totalSize() }.value
    }

    private var calendarDenied: Bool {
        useCalendar && !CalendarService.shared.hasAccess && CalendarService.shared.status != .notDetermined
    }

    private var calendarSubtitle: String {
        calendarDenied
            ? "Meets isn't allowed to read your calendar."
            : "Names a meeting after the event it's recorded during, lists who was invited, and offers to record when an event is about to start."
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

    private var languageSubtitle: String {
        if transcriptionLanguage == TranscriptionLanguage.detect {
            return transcriptionEngine == .whisper
                ? "Whisper works out the language as people speak. Short phrases can be misheard as another language; pick one if you know it."
                : "Apple Speech can't detect the language, so it uses this Mac's language. Choose Whisper to detect it."
        }
        if !appleSpeechHasLanguage {
            return "Apple Speech can't transcribe \(TranscriptionLanguage.displayName(for: transcriptionLanguage)) and will use another language instead. Choose Whisper for this language."
        }
        return "The language people speak in your meetings. A meeting can use another one: choose it from the meeting's menu."
    }

    private var summariesSection: some View {
        SettingsSection("Summaries", footer: "A meeting can use another template: choose it from the meeting's menu ▸ Summary Template.") {
            SettingsRow(title: "Template", subtitle: summaryTemplate.guidance) {
                settingsMenu("Template", selection: $summaryTemplate) {
                    ForEach(SummaryTemplate.allCases) { template in
                        Text(template.label).tag(template)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Your instructions")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(AppTheme.textPrimary)
                Text("Added to every summary, for example \"Write in British English\" or \"Name who owns each decision\".")
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.textSecondary)
                TextEditor(text: $summaryInstructions)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(height: 70)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(AppTheme.bgInput))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }

    // MARK: Meetings

    @ViewBuilder
    private var meetingsPage: some View {
        SettingsSection("Meeting audio", footer: "Microphone transcription is always on.") {
            SettingsRow(
                title: "Capture meeting audio by default",
                subtitle: "Meets asks you to pick a display at meeting start so other participants are labeled separately from you. This uses the macOS share picker, not the Screen Recording permission dialog."
            ) {
                settingsSwitch("Capture meeting audio by default", isOn: $captureMeetingAudioByDefault)
            }

            SettingsRow(
                title: "Screen & System Audio permission",
                subtitle: ScreenCapturePermission.troubleshootingMessage
            ) {
                Button("Open Settings") {
                    ScreenCapturePermission.openSystemSettings()
                }
            }
        }

        SettingsSection("Calendar", footer: "Read on this Mac through Calendar's accounts. Meets never changes your calendar or sends it anywhere.") {
            SettingsRow(title: "Use my calendar", subtitle: calendarSubtitle, subtitleColor: calendarDenied ? AppTheme.danger : AppTheme.textSecondary) {
                settingsSwitch("Use my calendar", isOn: Binding(get: { useCalendar }, set: { setUseCalendar($0) }))
            }
            if calendarDenied {
                SettingsRow(title: "Calendar access", subtitle: "Turn on Meets in Privacy & Security ▸ Calendars.") {
                    Button("Open Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
                    }
                }
            }
        }

        SettingsSection("Recordings", footer: "Audio is saved on this Mac only and deleted with its meeting.") {
            SettingsRow(
                title: "Save meeting audio",
                subtitle: "Keeps each meeting's audio so you can play it back from the transcript. Applies from your next recording."
            ) {
                settingsSwitch("Save meeting audio", isOn: $saveMeetingAudio)
            }

            SettingsRow(
                title: "Saved audio",
                subtitle: savedAudioBytes.map { $0 == 0 ? "No audio saved." : "\(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)) on this Mac." } ?? "Measuring…"
            ) {
                Button("Delete All Audio…") { isConfirmingDeleteAudio = true }
                    .disabled((savedAudioBytes ?? 0) == 0)
            }
        }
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

        LibrarySettings()

        SettingsSection(
            "Call detection",
            footer: "Meets notices calls by which app is using your microphone, with no calendar access."
        ) {
            SettingsRow(
                title: "Detect calls in any app or browser",
                subtitle: "While a browser is using the mic, Meets checks its open tabs for a meeting link, which macOS asks you to allow once per browser. Tab addresses are never saved. Detection only works while Meets is open."
            ) {
                settingsSwitch("Detect calls in any app or browser", isOn: $detectMeetings)
            }

            SettingsRow(
                title: "Stop recording when the call ends",
                subtitle: "Shows a countdown you can cancel before it stops."
            ) {
                settingsSwitch("Stop recording when the call ends", isOn: $autoStopWhenCallEnds)
            }

            SettingsRow(
                title: "Stop recording after no speech",
                subtitle: "A silent recording shows a one-minute countdown before it stops and is summarized. This doesn't apply while a recording is paused or during a detected call."
            ) {
                settingsMenu("Stop recording after no speech for", selection: $idleRecordingStopMinutes) {
                    Text("15 minutes").tag(15)
                    Text("30 minutes").tag(30)
                    Text("1 hour").tag(60)
                    Text("Never").tag(0)
                }
            }
        }
    }

    // MARK: Overlay

    @ViewBuilder
    private var overlayPage: some View {
        SettingsSection("Floating overlay", footer: "The floating window and notch you see during a call.") {
            SettingsRow(title: "Opacity", subtitle: "How see-through the floating overlay is.") {
                Slider(value: $overlayOpacity, in: 0.6...1.0)
                    .labelsHidden()
                    .frame(width: 160)
            }
        }
    }

    // MARK: Shortcuts

    @ViewBuilder
    private var shortcutsPage: some View {
        SettingsSection("Global", footer: "These work in any app. Click a shortcut to record a new one; press Delete to clear it, Esc to keep the old one.") {
            ForEach(HotKeyAction.allCases) { action in
                HotKeyRecorderRow(action: action)
            }
        }
        shortcutSection("During a call", [
            ("Paste an image into a question", ["⌘", "V"]),
        ])
        shortcutSection("Main window", [
            ("Search meetings", ["⌘", "K"]),
            ("Back", ["⌘", "["]),
            ("Forward", ["⌘", "]"]),
            ("Open Settings", ["⌘", ","]),
        ])
        shortcutSection("Meeting page", [
            ("Find in meeting", ["⌘", "F"]),
            ("Show Summary", ["⌘", "1"]),
            ("Show Transcript", ["⌘", "2"]),
            ("Show Ask AI", ["⌘", "3"]),
        ])
    }

    private func shortcutSection(_ title: String, _ items: [(String, [String])]) -> some View {
        SettingsSection(title) {
            ForEach(items, id: \.0) { label, keys in
                ShortcutRow(title: label, keys: keys)
            }
        }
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

/// Plain secondary text that turns primary on hover, for the sidebar's Quit.
private struct SettingsTextButton: View {
    let title: String
    let action: () -> Void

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

/// A titled group of rows in one bordered card, with hairlines between rows.
private struct SettingsSection<Content: View>: View {
    let title: String
    var footer: String?
    @ViewBuilder var content: Content

    init(_ title: String, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AppTheme.textPrimary)
                .padding(.leading, 2)

            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 {
                            Rectangle()
                                .fill(AppTheme.border)
                                .frame(height: 1)
                                .padding(.horizontal, 16)
                        }
                        row
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AppTheme.bgPrimary))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AppTheme.border, lineWidth: 1))

            if let footer {
                Text(footer)
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 2)
            }
        }
    }
}

/// A short colored word next to a row's title, such as "Ready" or "Not found".
private struct SettingsStatus {
    let text: String
    let color: Color
}

/// A title and subtitle, with a control on the trailing edge.
private struct SettingsRow<Control: View>: View {
    let title: String
    let subtitle: String?
    var subtitleColor: Color = AppTheme.textSecondary
    var status: SettingsStatus?
    @ViewBuilder var control: Control

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(AppTheme.textPrimary)
                    if let status {
                        Text(status.text)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(status.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(status.color.opacity(0.12)))
                    }
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(subtitleColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            control
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private struct SettingsFootnote: View {
    let text: String
    var color: Color = AppTheme.textSecondary

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 2)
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
        .padding(.horizontal, 16)
        .frame(minHeight: 42)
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

private struct ShortcutRow: View {
    let title: String
    let keys: [String]

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(AppTheme.textPrimary)
            Spacer(minLength: 12)
            HStack(spacing: 4) {
                ForEach(keys, id: \.self) { key in
                    Text(key)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(AppTheme.textSecondary)
                        .frame(minWidth: 22, minHeight: 22)
                        .padding(.horizontal, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .stroke(AppTheme.border, lineWidth: 1)
                        )
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 42)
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
        SettingsSection("Library", footer: "Backups and exports are written only to the folder you choose. Pinned meetings, and the one being recorded, are never deleted for age.") {
            SettingsRow(
                title: "Back up all meetings",
                subtitle: failure ?? status ?? "A copy of the meetings database, a Markdown file per meeting and a README on restoring, in a new folder."
            ) {
                HStack(spacing: 8) {
                    if isWorking { ProgressView().controlSize(.small) }
                    if let lastFolder, !isWorking {
                        Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([lastFolder]) }
                    }
                    Button("Back Up…") { choose(.backup(includeAudio: includeAudio)) }
                        .disabled(isWorking)
                }
            }
            SettingsRow(title: "Include saved audio in backups", subtitle: "Recordings can take a lot of space.") {
                Toggle("Include saved audio in backups", isOn: $includeAudio)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
            SettingsRow(title: "Export all as Markdown", subtitle: "One file per meeting, readable in any app. Archived meetings go in a subfolder.") {
                Button("Export…") { choose(.markdown) }
                    .disabled(isWorking)
            }
            SettingsRow(title: "Delete old meetings", subtitle: retentionStatus ?? "Deletes meetings, with their audio, once they're older than this. Checked at launch and every few hours.") {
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
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await write(kind, to: url) }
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
