import AppKit
import AVFoundation
import EventKit
import Speech
import SwiftUI

/// The first-run setup, in its own window: what Meets does, permissions, Apple Intelligence,
/// and the speech model. Opens by itself on a first launch with an empty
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
                point("waveform", "Speech is transcribed on this Mac by Apple's speech recognizer.")
                point("sparkles", "Summaries and answers come from Apple Intelligence, also on this Mac.")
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
                    "waveform", "Speech recognition", "To turn what's said into text, on this Mac.",
                    status: speechStatus
                ) {
                    if checks.speech != .authorized {
                        actionButton(checks.speech == .notDetermined ? "Allow" : "Open Settings", checks.requestSpeech)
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
            title("Apple Intelligence", "Writes summaries and action items, and answers questions about your meetings. It runs on this Mac, so nothing is sent anywhere.")
            card {
                row(
                    "apple.intelligence", "Apple Intelligence",
                    checks.appleIntelligenceMessage ?? "Ready on this Mac.",
                    status: checks.hasAI ? .ready("Available") : .missing("Not available")
                ) { EmptyView() }
            }
            if !checks.hasAI {
                Text("Meets still records and transcribes without it. Summaries can be written later, from a meeting's page.")
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            checkAgainButton
        }
    }

    private var transcription: some View {
        VStack(alignment: .leading, spacing: 18) {
            title("Transcription", "Apple's speech recognizer runs on this Mac. It needs the model for your language once.")
            card {
                row(
                    "waveform", checks.speechLanguage.map { "Speech model: \($0)" } ?? "Speech model",
                    speechModelDetail,
                    status: speechModelStatus
                ) {
                    if checks.speechModel == .notDownloaded {
                        actionButton("Download") { checks.downloadSpeechModel() }
                    }
                }
            }
            Text("Change the language in Settings ▸ Transcription.")
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    private var checkAgainButton: some View {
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
        }
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 18) {
            title("You're set", "Here's what's ready.")
            card {
                summaryRow("Microphone", checks.microphone == .authorized ? "Allowed" : "macOS will ask when you record", ok: checks.microphone == .authorized)
                Divider()
                summaryRow("Speech recognition", checks.speech == .authorized ? "Allowed" : "macOS will ask when you record", ok: checks.speech == .authorized)
                Divider()
                summaryRow("Apple Intelligence", checks.hasAI ? "Available" : "Not available: summaries wait until it is", ok: checks.hasAI)
                Divider()
                summaryRow("Speech model", checks.speechModel == .ready ? "Downloaded" : "Downloads when you first record", ok: checks.speechModel == .ready)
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

    private var speechStatus: RowStatus {
        switch checks.speech {
        case .authorized: .ready("Allowed")
        case .notDetermined: .missing("Not asked yet")
        default: .blocked("Turned off")
        }
    }

    private var speechModelStatus: RowStatus {
        switch checks.speechModel {
        case .checking, .downloading: .working
        case .notDownloaded: .missing("Not downloaded")
        case .ready: .ready("Downloaded")
        case .failed: .blocked("Unavailable")
        }
    }

    private var speechModelDetail: String {
        switch checks.speechModel {
        case .checking: "Checking…"
        case .notDownloaded: "Downloaded from Apple once, then used offline."
        case .downloading: "Downloading…"
        case .ready: "Ready on this Mac."
        case .failed(let message): message
        }
    }

    // MARK: Pieces

    enum RowStatus {
        case ready(String)
        case missing(String)
        case blocked(String)
        case working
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
