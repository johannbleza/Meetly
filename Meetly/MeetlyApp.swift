//
//  MeetlyApp.swift
//  Meetly
//

import AppIntents
import AppKit
import CoreSpotlight
import SwiftData
import SwiftUI

@main
struct MeetlyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var sessionManager: SessionManager
    @AppStorage(AppSettings.appThemeKey) private var appTheme: AppTheme.Mode = .system
    private let sharedModelContainer: ModelContainer

    init() {
        LegacyContainerMigration.runIfNeeded()
        let sessionManager = SessionManager()
        let container = Self.makeModelContainer()
        _sessionManager = State(initialValue: sessionManager)
        sharedModelContainer = container
        // For App Intents (Shortcuts, Siri), which run inside this process.
        AppDependencyManager.shared.add(dependency: sessionManager)
        AppDependencyManager.shared.add(dependency: container)
        AppDelegate.sessionManager = sessionManager
    }

    private static func makeModelContainer() -> ModelContainer {
        let schema = Schema([
            MeetingSession.self,
            TranscriptSegment.self,
            MeetingSummary.self,
            ActionItem.self,
            QAMessage.self,
        ])
        try? FileManager.default.createDirectory(at: AppStoragePaths.root, withIntermediateDirectories: true)
        let configuration = ModelConfiguration(schema: schema, url: AppStoragePaths.store)

        do {
            return try ModelContainer(for: schema, configurations: [configuration])
        } catch {
            // Recover from failed lightweight migrations (e.g. new non-optional fields on existing stores).
            Self.removePersistentStore(at: configuration.url)
            do {
                return try ModelContainer(for: schema, configurations: [configuration])
            } catch {
                fatalError("Could not create ModelContainer: \(error)")
            }
        }
    }

    private static func removePersistentStore(at url: URL) {
        let fileManager = FileManager.default
        let relatedURLs = [
            url,
            URL(fileURLWithPath: url.path + "-shm"),
            URL(fileURLWithPath: url.path + "-wal"),
        ]
        for storeURL in relatedURLs where fileManager.fileExists(atPath: storeURL.path) {
            try? fileManager.removeItem(at: storeURL)
        }
    }

    var body: some Scene {
        WindowGroup(id: MainWindowController.windowID) {
            ContentView(sessionManager: sessionManager)
                .preferredColorScheme(appTheme.colorScheme)
        }
        .modelContainer(sharedModelContainer)
        .defaultSize(width: 1100, height: 720)
        .commands {
            // Meets has one main window: no File ▸ New Window (⌘N).
            CommandGroup(replacing: .newItem) {
                ImportRecordingCommand(sessionManager: sessionManager, container: sharedModelContainer)
            }
            CommandGroup(replacing: .appSettings) {
                SettingsMenuCommand()
            }
        }

        Window("Settings", id: SettingsWindow.id) {
            SettingsView()
                .modelContainer(sharedModelContainer)
                .frame(minWidth: 820, minHeight: 560)
                .preferredColorScheme(appTheme.colorScheme)
                .background(SettingsWindowReader())
        }
        .defaultSize(width: 960, height: 700)
        .windowResizability(.contentMinSize)

        Window("Set Up Meets", id: SetupView.windowID) {
            SetupView()
                .preferredColorScheme(appTheme.colorScheme)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .defaultPosition(.center)

        MenuBarExtra {
            MenuBarContentView(sessionManager: sessionManager)
                .modelContainer(sharedModelContainer)
        } label: {
            // The menu bar label renders even with no window open, such as after a login launch.
            MenuBarIconLabel(sessionManager: sessionManager)
                .task {
                    OverlayPanelController.shared.configure(sessionManager: sessionManager)
                    sessionManager.configure(modelContext: sharedModelContainer.mainContext)
                    MeetingRetention.start(context: sharedModelContainer.mainContext, sessionManager: sessionManager)
                    MeetingSpotlightIndex.shared.configure(context: sharedModelContainer.mainContext) { [sessionManager] in
                        sessionManager.state != .idle
                    }
                }
        }
        .menuBarExtraStyle(.menu)
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var sessionManager: SessionManager?

    /// A meeting clicked in Spotlight.
    func application(_ application: NSApplication, continue userActivity: NSUserActivity, restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        guard userActivity.activityType == CSSearchableItemActionType,
              let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              let id = UUID(uuidString: identifier) else { return false }
        Self.sessionManager?.openMeeting(id)
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Opened at login: start in the menu bar, with the main window hidden until it's asked for.
        if Self.wasLaunchedAtLogin {
            MainWindowController.shared.startHidden()
        }
        ScreenShareExclusion.applyToAllWindows()
        Task.detached(priority: .utility) {
            await CLIEnvironment.loadShellPathIfNeeded()
        }
    }

    /// The launch's open-application event says the login item started the app. Only current
    /// during `applicationDidFinishLaunching`.
    private static var wasLaunchedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}
