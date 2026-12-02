import AppKit
import AVFoundation
import EventKit
import Foundation
import OSLog
import SwiftData

/// What the first-run setup checks: the microphone, the command-line tools (installed and signed
/// in), Apple Intelligence and the transcription model. Only reads state; asking for access
/// happens on a click, and never in E2E runs (the Debug app shares the real app's permissions).
@MainActor
@Observable
final class SetupChecks {
    enum ToolStatus: Equatable {
        case checking
        case notInstalled
        case signedOut
        case ready
    }

    static let shared = SetupChecks()

    private(set) var microphone: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    private(set) var calendar: EKAuthorizationStatus = EKEventStore.authorizationStatus(for: .event)
    private(set) var tools: [CLIAgent: ToolStatus] = Dictionary(uniqueKeysWithValues: CLIAgent.allCases.map { ($0, .checking) })
    private(set) var appleIntelligenceMessage: String? = FoundationModelsClient.availabilityMessage
    private(set) var isChecking = false

    @ObservationIgnored private var activeObserver: NSObjectProtocol?
    @ObservationIgnored private let logger = Logger(subsystem: "johann.Meetly", category: "Setup")

    private init() {}

    /// Checks again whenever Meets comes back to the front, e.g. after signing in in Terminal.
    func startObserving() {
        guard activeObserver == nil else { return }
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Task { await SetupChecks.shared.refresh() } }
        }
    }

    func refresh() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        calendar = EKEventStore.authorizationStatus(for: .event)
        appleIntelligenceMessage = FoundationModelsClient.availabilityMessage
        // Tools installed with nvm and friends are only on the login shell's PATH.
        await CLIEnvironment.loadShellPathIfNeeded()
        await withTaskGroup(of: (CLIAgent, ToolStatus).self) { group in
            for agent in CLIAgent.allCases {
                group.addTask { (agent, await Self.status(of: agent)) }
            }
            for await (agent, status) in group { tools[agent] = status }
        }
    }

    var readyTools: [CLIAgent] { CLIAgent.allCases.filter { tools[$0] == .ready } }
    var hasAI: Bool { !readyTools.isEmpty || appleIntelligenceMessage == nil }

    /// `claude auth status` (JSON with `loggedIn`) and `codex login status` (exit code): both only
    /// read the sign-in, without network or a prompt.
    nonisolated private static func status(of agent: CLIAgent) async -> ToolStatus {
        #if DEBUG
        // -MeetlySetupFakeTools "claude=notInstalled,codex=signedOut": shows those rows in tests.
        if let fake = UserDefaults.standard.string(forKey: "MeetlySetupFakeTools") {
            for pair in fake.split(separator: ",") where pair.hasPrefix(agent.rawValue + "=") {
                switch pair.split(separator: "=").last {
                case "notInstalled": return .notInstalled
                case "signedOut": return .signedOut
                default: return .ready
                }
            }
        }
        #endif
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

extension CLIAgent {
    /// How to install it, for the setup's copy button.
    var installCommand: String {
        switch self {
        case .claude: "curl -fsSL https://claude.ai/install.sh | bash"
        case .codex: "npm install -g @openai/codex"
        }
    }

    var signInCommand: String {
        switch self {
        case .claude: "claude auth login"
        case .codex: "codex login"
        }
    }

    var productName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex CLI"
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
