import Foundation
import OSLog

/// Where Meetly keeps its data now that it runs outside the App Sandbox. The generic default
/// locations would be shared with every other unsandboxed app.
nonisolated enum AppStoragePaths {
    static var root: URL {
        #if DEBUG
        if let debugRootOverride { return debugRootOverride }
        #endif
        return defaultRoot
    }

    private static var defaultRoot: URL {
        URL.applicationSupportDirectory.appending(path: "Meetly", directoryHint: .isDirectory)
    }

    #if DEBUG
    /// Debug builds launched with `-MeetlyStoreRoot <folder>` keep meetings, audio and every other
    /// file there instead, so end-to-end tests never touch the real meetings.
    static let debugRootOverride: URL? = UserDefaults.standard.string(forKey: "MeetlyStoreRoot")
        .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
    #endif

    static var store: URL {
        root.appending(path: storeFileName)
    }

    /// Saved meeting audio, one folder per meeting (`MeetingAudioLibrary`).
    static var meetingAudio: URL {
        root.appending(path: "Audio", directoryHint: .isDirectory)
    }

    /// Models earlier versions downloaded for Whisper and speaker identification. Nothing reads
    /// them any more; `RetiredData` deletes them. (Images dropped on meetings, in `DroppedImages`,
    /// are the user's and stay.)
    static var retiredFolders: [URL] {
        ["WhisperModels", "SpeakerModels"].map {
            defaultRoot.appending(path: $0, directoryHint: .isDirectory)
        }
    }

    fileprivate static let storeFileName = "default.store"
}

/// Copies data from the old App Sandbox container on the first unsandboxed launch. The container
/// is left untouched as a backup. Must run before anything opens the store or reads settings.
nonisolated enum LegacyContainerMigration {
    private static let migratedDefaultsKey = "didMigrateSandboxDefaults"
    private static let logger = Logger(subsystem: "johann.Meetly", category: "LegacyContainerMigration")

    static func runIfNeeded() {
        #if DEBUG
        // A test store starts empty: never copy the old container's meetings into it.
        if AppStoragePaths.debugRootOverride != nil { return }
        #endif
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else { return }
        let libraryFolder = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Containers/\(bundleIdentifier)/Data/Library", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: libraryFolder.path) else { return }

        let legacySupport = libraryFolder.appending(path: "Application Support", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: AppStoragePaths.root, withIntermediateDirectories: true)
            try migrateStore(from: legacySupport)
        } catch {
            logger.error("Could not copy sandbox data: \(error.localizedDescription, privacy: .public)")
        }
        migrateDefaults(from: libraryFolder.appending(path: "Preferences/\(bundleIdentifier).plist"))
    }

    private static func migrateStore(from legacySupport: URL) throws {
        let fileManager = FileManager.default
        let name = AppStoragePaths.storeFileName
        let legacyStore = legacySupport.appending(path: name)
        guard !fileManager.fileExists(atPath: AppStoragePaths.store.path),
              fileManager.fileExists(atPath: legacyStore.path) else { return }

        // Copy everything into a staging folder first, then move the main store file last,
        // so an interrupted copy can't leave a store missing its write-ahead log.
        let staging = AppStoragePaths.root.appending(path: ".migrating-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }

        let companions = ["\(name)-wal", "\(name)-shm", ".default_SUPPORT"]
        for item in companions + [name] {
            let source = legacySupport.appending(path: item)
            if fileManager.fileExists(atPath: source.path) {
                try fileManager.copyItem(at: source, to: staging.appending(path: item))
            }
        }
        for item in companions + [name] {
            let staged = staging.appending(path: item)
            if fileManager.fileExists(atPath: staged.path) {
                try fileManager.moveItem(at: staged, to: AppStoragePaths.root.appending(path: item))
            }
        }
    }

    private static func migrateDefaults(from legacyPreferences: URL) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: migratedDefaultsKey),
              let legacyValues = NSDictionary(contentsOf: legacyPreferences) as? [String: Any] else { return }

        for (key, value) in legacyValues where !key.hasPrefix("gemini") && defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }

        defaults.set(true, forKey: migratedDefaultsKey)
    }
}

/// Removes what Claude, Codex, Whisper and speaker identification left behind once Meets went
/// Apple-only: their downloaded models (often gigabytes) and settings.
nonisolated enum RetiredData {
    private static let doneKey = "didRemoveRetiredData"
    private static let retiredDefaults = [
        "aiProvider", "claudeModel", "claudeLiveModel", "codexModel", "codexLiveModel",
        "aiFallbackEnabled", "aiWebSearchEnabled", "transcriptionEngine", "whisperModel",
        "identifySpeakers", "whisperInstalledModelFolders",
    ]

    static func removeIfNeeded() {
        #if DEBUG
        // The Debug app shares the real app's folder and defaults.
        if AppStoragePaths.debugRootOverride != nil { return }
        #endif
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }
        for folder in AppStoragePaths.retiredFolders {
            try? FileManager.default.removeItem(at: folder)
        }
        retiredDefaults.forEach(defaults.removeObject(forKey:))
        defaults.set(true, forKey: doneKey)
    }
}
