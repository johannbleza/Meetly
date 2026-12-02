import Foundation
import SQLite3
import SwiftData

/// Copies the whole library to a folder the user picks: a consistent copy of the database
/// (SQLite's online backup, so a meeting being written can't tear it), the saved audio, and a
/// Markdown file per meeting that any app can read. Everything stays on this Mac.
enum LibraryBackup {
    enum Kind {
        /// Database, Markdown and (optionally) audio, with a README on restoring.
        case backup(includeAudio: Bool)
        /// Markdown files only.
        case markdown
    }

    struct Result {
        let folder: URL
        let meetingCount: Int
    }

    enum BackupError: LocalizedError {
        case database(String)

        var errorDescription: String? {
            switch self {
            case .database(let message): "The meetings database couldn't be copied: \(message)"
            }
        }
    }

    /// Writes into a new dated folder inside `destination`.
    @MainActor
    static func run(_ kind: Kind, to destination: URL, context: ModelContext) async throws -> Result {
        let stamp = stampFormatter.string(from: .now)
        let name: String = switch kind {
        case .backup: "Meets Backup \(stamp)"
        case .markdown: "Meets Meetings \(stamp)"
        }
        let folder = uniqueURL(destination.appending(path: name, directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        // The Markdown is built here, where the models live, a few meetings at a time.
        let sessions = try context.fetch(FetchDescriptor<MeetingSession>(sortBy: [SortDescriptor(\.startedAt)]))
        var documents: [(path: String, text: String)] = []
        var usedNames = Set<String>()
        for (index, session) in sessions.enumerated() {
            let base = fileName(for: session)
            var fileName = base + ".md"
            var counter = 2
            while usedNames.contains(fileName.lowercased()) {
                fileName = "\(base) \(counter).md"
                counter += 1
            }
            usedNames.insert(fileName.lowercased())
            let subfolder = session.isArchivedValue ? "Archived/" : ""
            documents.append((subfolder + fileName, MeetingMarkdownExporter.markdown(for: session)))
            if index % 10 == 9 { await Task.yield() }
        }

        let markdownFolder: URL = switch kind {
        case .backup: folder.appending(path: "Meetings", directoryHint: .isDirectory)
        case .markdown: folder
        }
        let store = AppStoragePaths.store
        let audio = AppStoragePaths.meetingAudio
        let root = AppStoragePaths.root
        try await Task.detached(priority: .userInitiated) {
            for document in documents {
                let url = markdownFolder.appending(path: document.path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try document.text.write(to: url, atomically: true, encoding: .utf8)
            }
            guard case .backup(let includeAudio) = kind else { return }
            let database = folder.appending(path: "Meets.store")
            try copyDatabase(from: store, to: database)
            for suffix in ["-wal", "-shm"] {
                try? FileManager.default.removeItem(at: URL(filePath: database.path + suffix))
            }
            if includeAudio, FileManager.default.fileExists(atPath: audio.path) {
                try FileManager.default.copyItem(at: audio, to: folder.appending(path: "Audio", directoryHint: .isDirectory))
            }
            try readme(dataFolder: root, includesAudio: includeAudio, count: documents.count)
                .write(to: folder.appending(path: "README.txt"), atomically: true, encoding: .utf8)
        }.value
        return Result(folder: folder, meetingCount: sessions.count)
    }

    /// SQLite's online backup: a consistent snapshot, write-ahead log included, while the app
    /// keeps the store open.
    nonisolated static func copyDatabase(from source: URL, to destination: URL) throws {
        var sourceDB: OpaquePointer?
        var destinationDB: OpaquePointer?
        defer {
            sqlite3_close(sourceDB)
            sqlite3_close(destinationDB)
        }
        guard sqlite3_open_v2(source.path, &sourceDB, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw BackupError.database(String(cString: sqlite3_errmsg(sourceDB)))
        }
        guard sqlite3_open(destination.path, &destinationDB) == SQLITE_OK else {
            throw BackupError.database(String(cString: sqlite3_errmsg(destinationDB)))
        }
        guard let backup = sqlite3_backup_init(destinationDB, "main", sourceDB, "main") else {
            throw BackupError.database(String(cString: sqlite3_errmsg(destinationDB)))
        }
        var status: Int32
        repeat {
            status = sqlite3_backup_step(backup, 256)
            if status == SQLITE_BUSY || status == SQLITE_LOCKED { sqlite3_sleep(20) }
        } while status == SQLITE_OK || status == SQLITE_BUSY || status == SQLITE_LOCKED
        sqlite3_backup_finish(backup)
        guard status == SQLITE_DONE else {
            throw BackupError.database(String(cString: sqlite3_errstr(status)))
        }
        // The copy keeps the store's write-ahead-log mode; one self-contained file is easier to
        // keep and to open read-only.
        sqlite3_exec(destinationDB, "PRAGMA journal_mode=DELETE", nil, nil, nil)
    }

    nonisolated private static func readme(dataFolder: URL, includesAudio: Bool, count: Int) -> String {
        """
        Meets backup: \(count) meetings, made \(Date.now.formatted(date: .complete, time: .shortened)).

        Meetings/   One Markdown file per meeting (summary, action items, transcript). Archived meetings are in Meetings/Archived.
        Meets.store The meetings database.
        \(includesAudio ? "Audio/      The saved meeting audio.\n" : "")
        To restore everything into Meets on a Mac:
        1. Quit Meets (menu bar icon ▸ Quit Meets).
        2. In Finder, choose Go ▸ Go to Folder… and open \(dataFolder.path)
        3. Move default.store, default.store-wal and default.store-shm somewhere safe (or to the Trash).
        4. Copy Meets.store from this backup into that folder and rename it default.store.\(includesAudio ? "\n5. Replace the Audio folder there with the Audio folder from this backup." : "")
        Then open Meets.
        """
    }

    @MainActor
    private static func fileName(for session: MeetingSession) -> String {
        let stamp = stampFormatter.string(from: session.startedAt)
        let title = session.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleaned = title.map { "/:\\?%*|\"<>".contains($0) ? "-" : $0 }.prefix(80)
        return cleaned.isEmpty ? stamp : "\(stamp) \(String(cleaned))"
    }

    /// "2026-12-02 1337": local date and 24-hour time, so names sort in order whatever the
    /// Mac's clock style. (The ISO 8601 style is in UTC; the hour style follows a 12-hour clock.)
    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        return formatter
    }()

    private static func uniqueURL(_ url: URL) -> URL {
        var candidate = url
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent().appending(path: "\(url.lastPathComponent) \(counter)", directoryHint: .isDirectory)
            counter += 1
        }
        return candidate
    }
}
