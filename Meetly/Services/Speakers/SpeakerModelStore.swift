import Foundation
import ArgmaxCore
import SpeakerKit

/// Owns SpeakerKit's speaker-identification models (pyannote, Core ML). They're downloaded once
/// from Settings, from the same Hugging Face host as the Whisper models; after that, telling
/// speakers apart runs entirely on this Mac and never downloads.
@MainActor
@Observable
final class SpeakerModelStore {
    static let shared = SpeakerModelStore()

    private(set) var isInstalling = false
    private(set) var downloadFraction: Double = 0
    private(set) var lastError: String?
    private(set) var isInstalled: Bool
    private var installTask: Task<Void, Never>?

    private init() {
        isInstalled = Self.installedFolder != nil
    }

    /// The models' folder once fully installed; the marker is written last.
    nonisolated static var installedFolder: URL? {
        let marker = AppStoragePaths.speakerModels.appending(path: "installed-folder")
        guard let path = try? String(contentsOf: marker, encoding: .utf8),
              FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    func install() {
        guard installTask == nil else { return }
        lastError = nil
        isInstalling = true
        downloadFraction = 0
        installTask = Task {
            do {
                let base = AppStoragePaths.speakerModels
                try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
                // The only place these models are downloaded.
                let config = PyannoteConfig(downloadBase: base.path, download: true, load: false, verbose: false)
                let loader = PyannoteModelLoader(config: config)
                let folder = try await loader.resolveModels(
                    downloader: ModelDownloader(config: config.modelDownloadConfig),
                    progressCallback: { progress in
                        let fraction = progress.fractionCompleted
                        Task { @MainActor in self.downloadFraction = fraction }
                    }
                )
                try Task.checkCancellation()
                // Load once, so a broken download fails here rather than after a meeting.
                let kit = try await SpeakerKit(PyannoteConfig(modelFolder: folder, download: false, load: true, verbose: false))
                await kit.unloadModels()
                try folder.write(to: base.appending(path: "installed-folder"), atomically: true, encoding: .utf8)
                isInstalled = true
            } catch is CancellationError {
            } catch {
                lastError = error.localizedDescription
            }
            isInstalling = false
            installTask = nil
        }
    }

    func cancelInstall() { installTask?.cancel() }

    func remove() {
        try? FileManager.default.removeItem(at: AppStoragePaths.speakerModels)
        isInstalled = false
    }
}
