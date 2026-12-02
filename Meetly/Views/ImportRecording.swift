import AppKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Turns audio and video files into meetings: from File ▸ Import Recording…, the menu bar, or
/// files dropped on the meetings list.
@MainActor
enum RecordingImporter {
    static let acceptedTypes: [UTType] = [.audio, .movie]

    static func chooseAndImport(modelContext: ModelContext, sessionManager: SessionManager) {
        let panel = NSOpenPanel()
        panel.title = "Import Recording"
        panel.message = "Choose audio or video recordings to transcribe and summarize on this Mac."
        panel.prompt = "Import"
        panel.allowedContentTypes = acceptedTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        NSApplication.shared.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        importFiles(panel.urls, modelContext: modelContext, sessionManager: sessionManager)
    }

    /// Imports each file as its own meeting and opens the first.
    static func importFiles(_ urls: [URL], modelContext: ModelContext, sessionManager: SessionManager) {
        Task {
            var first: UUID?
            for url in urls where isImportable(url) {
                let id = await TranscriptionJobs.shared.importFile(url, modelContext: modelContext)
                if first == nil { first = id }
            }
            if let first { sessionManager.openMeeting(first) }
        }
    }

    static func isImportable(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return acceptedTypes.contains { type.conforms(to: $0) }
    }
}

/// File ▸ Import Recording… (⌘I).
struct ImportRecordingCommand: View {
    let sessionManager: SessionManager
    let container: ModelContainer

    var body: some View {
        Button("Import Recording…") {
            RecordingImporter.chooseAndImport(modelContext: container.mainContext, sessionManager: sessionManager)
        }
        .keyboardShortcut("i", modifiers: .command)
    }
}
