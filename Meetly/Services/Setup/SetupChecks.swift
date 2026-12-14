import AppKit
import AVFoundation
import EventKit
import Foundation
import Speech
import SwiftData

/// What the first-run setup checks: the microphone, speech recognition, the speech model for the
/// transcription language, and Apple Intelligence. Only reads state; asking for access and
/// downloading happen on a click, and never in E2E runs (the Debug app shares the real app's
/// permissions).
@MainActor
@Observable
final class SetupChecks {
    enum SpeechModelStatus: Equatable {
        case checking
        case notDownloaded
        case downloading
        case ready
        case failed(String)
    }

    /// Claude Code or Codex: installed, and signed in to the user's subscription.
    enum ToolStatus: Equatable {
        case checking
        case notInstalled
        case signedOut
        case ready
    }

    static let shared = SetupChecks()

    private(set) var microphone: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    private(set) var speech: SFSpeechRecognizerAuthorizationStatus = SFSpeechRecognizer.authorizationStatus()
    private(set) var calendar: EKAuthorizationStatus = EKEventStore.authorizationStatus(for: .event)
    private(set) var speechModel: SpeechModelStatus = .checking
    /// The language the speech model is for, by name.
    private(set) var speechLanguage: String?
    private(set) var appleIntelligenceMessage: String? = FoundationModelsClient.availabilityMessage
    private(set) var tools: [CLIAgent: ToolStatus] = Dictionary(uniqueKeysWithValues: CLIAgent.allCases.map { ($0, .checking) })
    private(set) var isChecking = false

    @ObservationIgnored private var activeObserver: NSObjectProtocol?

    private init() {}

    /// Checks again whenever Meets comes back to the front, e.g. after turning on Apple Intelligence.
    func startObserving() {
        guard activeObserver == nil else { return }
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            _ = MainActor.assumeIsolated { Task { await SetupChecks.shared.refresh() } }
        }
    }

    func refresh() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        speech = SFSpeechRecognizer.authorizationStatus()
        calendar = EKEventStore.authorizationStatus(for: .event)
        appleIntelligenceMessage = FoundationModelsClient.availabilityMessage
        let toolCheck = Task.detached { await Self.toolStatuses() }
        if speechModel != .downloading {
            do {
                let locale = try await speechLocale()
                speechLanguage = TranscriptionLanguage.name(of: locale.identifier(.bcp47))
                let status = await AssetInventory.status(forModules: [AppleSpeechChannel.makeLiveTranscriber(locale: locale)])
                speechModel = status == .installed ? .ready : .notDownloaded
            } catch {
                speechModel = .failed(error.localizedDescription)
            }
        }
        tools = await toolCheck.value
    }

    var hasAI: Bool { appleIntelligenceMessage == nil }

    /// Tools installed with nvm and friends are only on the login shell's PATH.
    nonisolated private static func toolStatuses() async -> [CLIAgent: ToolStatus] {
        await CLIEnvironment.loadShellPathIfNeeded()
        return await withTaskGroup(of: (CLIAgent, ToolStatus).self) { group in
            for agent in CLIAgent.allCases {
                group.addTask { (agent, await status(of: agent)) }
            }
            var statuses: [CLIAgent: ToolStatus] = [:]
            for await (agent, status) in group { statuses[agent] = status }
            return statuses
        }
    }

    /// `claude auth status` (JSON with `loggedIn`) and `codex login status` (exit code): both only
    /// read the sign-in, without network or a prompt.
    nonisolated private static func status(of agent: CLIAgent) async -> ToolStatus {
        guard let executable = CLIEnvironment.locate(agent.command) else { return .notInstalled }
        let arguments = switch agent {
        case .claude: ["auth", "status", "--json"]
        case .codex: ["login", "status"]
        }
        guard let result = try? await CLIProcessRunner.run(
            executable: executable,
            arguments: arguments,
            environment: CLIEnvironment.processEnvironment(),
            workingDirectory: FileManager.default.temporaryDirectory,
            timeout: 15
        ) else { return .signedOut }
        switch agent {
        case .claude:
            let json = (try? JSONSerialization.jsonObject(with: result.stdout)) as? [String: Any]
            return json?["loggedIn"] as? Bool == true ? .ready : .signedOut
        case .codex:
            return result.exitCode == 0 ? .ready : .signedOut
        }
    }

    private func speechLocale() async throws -> Locale {
        try await AppleSpeechChannel.resolveLocale(preferred: TranscriptionLanguage.locale(for: AppSettings.transcriptionLanguage))
    }

    // MARK: Asking for access

    func requestMicrophone() {
        #if DEBUG
        if E2EDriver.isActive { E2EDriver.shared.log("setup: microphone request skipped (E2E)"); return }
        #endif
        if microphone == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                Task { @MainActor in SetupChecks.shared.microphone = AVCaptureDevice.authorizationStatus(for: .audio) }
            }
        } else {
            Self.openPrivacySettings("Privacy_Microphone")
        }
    }

    func requestSpeech() {
        #if DEBUG
        if E2EDriver.isActive { E2EDriver.shared.log("setup: speech request skipped (E2E)"); return }
        #endif
        if speech == .notDetermined {
            Task {
                _ = await AppleSpeechChannel.requestAuthorization()
                speech = SFSpeechRecognizer.authorizationStatus()
            }
        } else {
            Self.openPrivacySettings("Privacy_SpeechRecognition")
        }
    }

    /// Downloads Apple's speech model for the transcription language, once.
    func downloadSpeechModel() {
        #if DEBUG
        if E2EDriver.isActive { E2EDriver.shared.log("setup: speech model download skipped (E2E)"); return }
        #endif
        speechModel = .downloading
        Task {
            do {
                try await AppleSpeechChannel.prepareAssets(for: try await speechLocale())
                speechModel = .ready
            } catch {
                speechModel = .failed(error.localizedDescription)
            }
        }
    }

    func turnOnCalendar() {
        #if DEBUG
        if E2EDriver.isActive { E2EDriver.shared.log("setup: calendar request skipped (E2E)"); return }
        #endif
        if calendar == .denied || calendar == .restricted {
            Self.openPrivacySettings("Privacy_Calendars")
            return
        }
        AppSettings.useCalendar = true
        Task {
            _ = await CalendarService.shared.requestAccess()
            calendar = EKEventStore.authorizationStatus(for: .event)
        }
    }

    private static func openPrivacySettings(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Whether the setup has been finished, and when it opens on its own: on a first launch with an
/// empty library. Someone updating with meetings already recorded never sees it uninvited.
enum SetupState {
    private static let key = "hasCompletedSetup"

    static var isComplete: Bool {
        get { AppSettings.testSafeDefaults.bool(forKey: key) }
        set { AppSettings.testSafeDefaults.set(newValue, forKey: key) }
    }

    @MainActor
    static func shouldOpenOnLaunch(context: ModelContext) -> Bool {
        #if DEBUG
        if E2EDriver.isActive { return UserDefaults.standard.bool(forKey: "MeetlyShowSetup") && !isComplete }
        #endif
        guard !isComplete else { return false }
        if ((try? context.fetchCount(FetchDescriptor<MeetingSession>())) ?? 0) > 0 {
            isComplete = true
            return false
        }
        return true
    }
}
