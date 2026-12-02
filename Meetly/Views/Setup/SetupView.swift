import AppKit
import AVFoundation
import EventKit
import SwiftUI

/// The first-run setup, in its own window: what Meets does, the microphone, an AI to write
/// summaries, and the transcription model. Opens by itself on a first launch with an empty
/// library (`SetupState`), and again from Settings ▸ General or the menu bar.
struct SetupView: View {
    enum Step: Int, CaseIterable {
        case welcome, permissions, ai, transcription, done
    }

    static let windowID = "setup"
    private static let width: CGFloat = 580

    @Environment(\.dismissWindow) private var dismissWindow
    @State private var step: Step = .welcome
    @State private var forward = true
    private var checks: SetupChecks { .shared }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                page(step)
                    .id(step)
                    .transition(.slide(forward: forward, distance: Self.width))
            }
            .frame(width: Self.width, height: 440, alignment: .topLeading)
            .clipped()

            footer
        }
        .frame(width: Self.width)
        .background(AppTheme.bgPrimary)
        .task {
            checks.startObserving()
            await checks.refresh()
        }
        #if DEBUG
        .task { registerTestCommands() }
        #endif
    }

    // MARK: Pages

    @ViewBuilder
    private func page(_ step: Step) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            switch step {
            case .welcome: welcome
            case .permissions: permissions
            case .ai: ai
            case .transcription: transcription
            case .done: done
            }
        }
        .padding(.horizontal, 36)
        .padding(.top, 34)
        .frame(width: Self.width, alignment: .topLeading)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image("MeetsSymbol")
                .resizable()
                .renderingMode(.template)
                .scaledToFit()
                .frame(height: 30)
                .foregroundStyle(AppTheme.ink)
            title("Welcome to Meets", "Live captions during your calls, then a summary, action items and answers about what was said.")
            VStack(alignment: .leading, spacing: 12) {
                point("lock", "Recordings, transcripts and summaries stay on this Mac. Nothing syncs to a cloud.")
                point("waveform", "Speech is transcribed on this Mac, by Whisper or Apple's speech recognizer.")
                point("sparkles", "Summaries come from your own Claude or Codex subscription through their command-line tools, or from Apple Intelligence on this Mac.")
            }
            Text("Setup takes a minute. You can change any of it later in Settings.")
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 18) {
            title("Permissions", "Meets asks for each when it's needed. These are the ones it uses.")
            card {
                row(
                    "mic", "Microphone", "To transcribe what you say.",
                    status: microphoneStatus
                ) {
                    if checks.microphone != .authorized {
                        actionButton(checks.microphone == .notDetermined ? "Allow" : "Open Settings", checks.requestMicrophone)
                    }
                }
                Divider()
                row(
                    "speaker.wave.2", "Meeting audio", "When you start a recording, macOS asks which app or screen to hear the other side from. Nothing is recorded until you pick one.",
                    status: nil
                ) { EmptyView() }
                Divider()
                row(
                    "calendar", "Calendar (optional)", "Names meetings after the event they're in and offers to record when one starts. Read only.",
                    status: calendarStatus
                ) {
                    if checks.calendar != .fullAccess {
                        actionButton(checks.calendar == .notDetermined ? "Turn On" : "Open Settings", checks.turnOnCalendar)
                    }
                }
            }
        }
    }

    private var ai: some View {
        VStack(alignment: .leading, spacing: 18) {
            title("AI for summaries and questions", "Install and sign in to one of these in Terminal. Meets uses your subscription, never an API key.")
            card {
                ForEach(Array(CLIAgent.allCases.enumerated()), id: \.element) { index, agent in
                    if index > 0 { Divider() }
                    toolRow(agent)
                }
                Divider()
                row(
                    "apple.logo", "Apple Intelligence", checks.appleIntelligenceMessage ?? "On this Mac, no sign-in. Shorter summaries, and it can't read images or attached files.",
                    status: checks.appleIntelligenceMessage == nil ? .ready("Available") : .missing("Not available")
                ) { EmptyView() }
            }
            HStack(spacing: 10) {
                Button {
                    Task { await checks.refresh() }
                } label: {
                    Label("Check Again", systemImage: "arrow.clockwise")
                }
                .disabled(checks.isChecking)
                if checks.isChecking {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Text("Selected in Settings: \(AppSettings.aiProvider.label)")
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.textSecondary)
            }
        }
    }

    private var transcription: some View {
        let store = WhisperModelStore.shared
        let speakers = SpeakerModelStore.shared
        let model = AppSettings.whisperModel
        let usesWhisper = AppSettings.transcriptionEngine == .whisper
        return VStack(alignment: .leading, spacing: 18) {
            title("Transcription", "Whisper runs on this Mac and needs its model downloaded once. Apple's recognizer needs nothing.")
            card {
                if usesWhisper {
                    row(
                        "waveform", "Whisper \(model.label.components(separatedBy: ":").first ?? model.rawValue)",
                        store.lastError ?? whisperDetail(store, model),
                        status: store.isInstalled(model) ? .ready("Downloaded") : (store.installingModel == model ? .working : .missing("Not downloaded"))
                    ) {
                        if !store.isInstalled(model), store.installingModel != model {
                            actionButton("Download") { store.install(model) }
                        }
                    }
                } else {
                    row("waveform", "Apple Speech", "Selected in Settings. Nothing to download.", status: .ready("Ready")) { EmptyView() }
                }
                Divider()
                row(
                    "person.2", "Telling speakers apart (optional)",
                    speakers.lastError ?? (speakers.isInstalling ? "Downloading… \(Int(speakers.downloadFraction * 100))%" : "After a call, numbers the other voices: Speaker 1, Speaker 2. About 11 MB."),
                    status: speakers.isInstalled ? .ready("Downloaded") : (speakers.isInstalling ? .working : nil)
                ) {
                    if !speakers.isInstalled, !speakers.isInstalling {
                        actionButton("Download") { speakers.install() }
                    }
                }
            }
        }
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 18) {
            title("You're set", "Here's what's ready.")
            card {
                summaryRow("Microphone", checks.microphone == .authorized ? "Allowed" : "macOS will ask when you record", ok: checks.microphone == .authorized)
                Divider()
                summaryRow("AI", aiSummary, ok: checks.hasAI)
                Divider()
                summaryRow("Transcription", transcriptionSummary, ok: transcriptionReady)
            }
            VStack(alignment: .leading, spacing: 8) {
                point("record.circle", "Click Record, or let Meets offer to when a call starts.")
                if let key = GlobalHotKeys.shared.combo(for: .toggleOverlay) {
                    point("keyboard", "\(key.displayString) shows the overlay from any app. Change keys in Settings ▸ Shortcuts.")
                }
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(Step.allCases, id: \.self) { item in
                    Capsule()
                        .fill(item == step ? AppTheme.ink : AppTheme.border)
                        .frame(width: item == step ? 16 : 6, height: 6)
                }
            }
            .animation(AppMotion.resolved(AppMotion.content), value: step)
            Spacer()
            if step != .welcome {
                Button("Back") { go(to: Step(rawValue: step.rawValue - 1)!) }
                    .controlSize(.large)
            }
            if step == .done {
                Button("Start Using Meets", action: finish)
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            } else {
                Button(step == .welcome ? "Get Started" : "Continue") { go(to: Step(rawValue: step.rawValue + 1)!) }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
        }
        .padding(.horizontal, 24)
        .frame(height: 64)
        .overlay(alignment: .top) { Divider() }
    }

    private func go(to next: Step) {
        let isForward = next.rawValue > step.rawValue
        let changed = isForward != forward
        forward = isForward
        AppMotion.afterDirection(changed: changed, AppMotion.content) { step = next }
    }

    private func finish() {
        SetupState.isComplete = true
        dismissWindow(id: Self.windowID)
    }

    // MARK: Status text

    private var microphoneStatus: RowStatus {
        switch checks.microphone {
        case .authorized: .ready("Allowed")
        case .notDetermined: .missing("Not asked yet")
        default: .blocked("Turned off")
        }
    }

    private var calendarStatus: RowStatus? {
        switch checks.calendar {
        case .fullAccess: .ready("On")
        case .denied, .restricted: .blocked("Turned off")
        default: nil
        }
    }

    private func whisperDetail(_ store: WhisperModelStore, _ model: WhisperModel) -> String {
        guard store.installingModel == model else {
            return store.isInstalled(model) ? "Ready on this Mac." : "Downloaded from Hugging Face once, then used offline."
        }
        switch store.installPhase {
        case .downloading(let fraction): return "Downloading… \(Int(fraction * 100))%"
        case .optimizing: return "Preparing for this Mac…"
        case nil: return "Starting…"
        }
    }

    private var aiSummary: String {
        let provider = AppSettings.aiProvider
        let selectedReady = provider.cliAgent.map { checks.readyTools.contains($0) } ?? (checks.appleIntelligenceMessage == nil)
        if selectedReady { return provider.label }
        if let tool = checks.readyTools.first { return "\(tool.productName) (choose it in Settings ▸ AI)" }
        if checks.appleIntelligenceMessage == nil { return "Apple Intelligence (choose it in Settings ▸ AI)" }
        return "Not set up yet: summaries wait until one is"
    }

    private var transcriptionReady: Bool {
        AppSettings.transcriptionEngine != .whisper || WhisperModelStore.shared.isInstalled(AppSettings.whisperModel)
    }

    private var transcriptionSummary: String {
        guard AppSettings.transcriptionEngine == .whisper else { return "Apple Speech" }
        return transcriptionReady ? "Whisper, downloaded" : "Apple Speech until Whisper is downloaded"
    }

    // MARK: Pieces

    enum RowStatus {
        case ready(String)
        case missing(String)
        case blocked(String)
        case working
    }

    private func toolRow(_ agent: CLIAgent) -> some View {
        let status = checks.tools[agent] ?? .checking
        let detail: String
        let rowStatus: RowStatus
        var command: String?
        switch status {
        case .checking:
            detail = "Checking…"
            rowStatus = .working
        case .notInstalled:
            detail = "Install it in Terminal:"
            rowStatus = .missing("Not installed")
            command = agent.installCommand
        case .signedOut:
            detail = "Sign in, in Terminal:"
            rowStatus = .missing("Not signed in")
            command = agent.signInCommand
        case .ready:
            detail = "Installed and signed in."
            rowStatus = .ready("Ready")
        }
        return VStack(alignment: .leading, spacing: 8) {
            row(agent == .claude ? "asterisk" : "chevron.left.forwardslash.chevron.right", agent.productName, detail, status: rowStatus) { EmptyView() }
            if let command {
                CopyableCommand(command: command)
                    .padding(.leading, 30)
            }
        }
    }

    private func title(_ text: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(AppTheme.accent)
                .frame(width: 18)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(AppTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AppTheme.bgSidebar))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AppTheme.border, lineWidth: 1))
    }

    private func row<Trailing: View>(
        _ symbol: String, _ name: String, _ detail: String, status: RowStatus?,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(AppTheme.textSecondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(AppTheme.textPrimary)
                    if let status { statusBadge(status) }
                }
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            trailing()
        }
    }

    @ViewBuilder
    private func statusBadge(_ status: RowStatus) -> some View {
        switch status {
        case .ready(let text): badge(text, "checkmark.circle.fill", AppTheme.success)
        case .missing(let text): badge(text, "circle.dashed", AppTheme.warning)
        case .blocked(let text): badge(text, "xmark.circle.fill", AppTheme.danger)
        case .working: ProgressView().controlSize(.mini)
        }
    }

    private func badge(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(color)
            .labelStyle(.titleAndIcon)
    }

    private func actionButton(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .controlSize(.regular)
    }

    private func summaryRow(_ name: String, _ value: String, ok: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(ok ? AppTheme.success : AppTheme.warning)
            Text(name)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AppTheme.textPrimary)
            Spacer()
            Text(value)
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    #if DEBUG
    private func registerTestCommands() {
        // setupStep:<welcome|permissions|ai|transcription|done>
        E2EDriver.shared.register("setupStep") { argument in
            guard let target = Step.allCases.first(where: { "\($0)" == argument }) else { throw E2EError("no step \(argument)") }
            go(to: target)
            return nil
        }
        E2EDriver.shared.register("setupFinish") { _ in
            finish()
            return "complete=\(SetupState.isComplete)"
        }
    }
    #endif
}

/// A Terminal command with a button that copies it.
private struct CopyableCommand: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Text(command)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(AppTheme.textPrimary)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            Button(copied ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(AppTheme.bgInput))
    }
}
