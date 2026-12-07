import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// Exports a meeting's saved audio as one .m4a: its recording stretches end to end with the
/// microphone and meeting audio mixed, the same timeline the meeting page plays.
enum MeetingAudioExporter {
    enum ExportError: LocalizedError {
        case noAudio
        case cannotExport

        var errorDescription: String? {
            switch self {
            case .noAudio: "This meeting has no saved audio."
            case .cannotExport: "The audio couldn't be prepared for export."
            }
        }
    }

    nonisolated static func hasAudio(_ session: MeetingSession) -> Bool {
        MeetingAudioLibrary.hasAudio(for: session.id)
    }

    /// Asks where to save, then writes it in the background.
    @MainActor
    static func export(_ session: MeetingSession) {
        let panel = NSSavePanel()
        panel.title = "Export Audio"
        panel.nameFieldStringValue = MeetingMarkdownExporter.suggestedFilename(for: session, extension: "m4a")
        panel.allowedContentTypes = [.mpeg4Audio]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let sessionID = session.id
        Task {
            do {
                try await write(sessionID: sessionID, to: url)
            } catch {
                let alert = NSAlert()
                alert.messageText = "Audio Export Failed"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                alert.runModal()
            }
        }
    }

    nonisolated static func write(sessionID: UUID, to url: URL) async throws {
        let timeline = await MeetingAudioTimeline.load(sessionID: sessionID)
        guard let composition = timeline.composition else { throw ExportError.noAudio }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw ExportError.cannotExport
        }
        // The save panel already asked before replacing a file.
        try? FileManager.default.removeItem(at: url)
        try await session.export(to: url, as: .m4a)
    }
}
