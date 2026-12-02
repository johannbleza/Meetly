import Foundation
import SwiftData

/// A moment the user marked during a call (the overlay or notch's bookmark, or its hot key):
/// when, what was being said then, and an optional note added later on the meeting page.
struct MeetingBookmark: Codable, Identifiable, Hashable {
    var id = UUID()
    var date: Date
    /// The line being spoken when it was marked, so the moment can be found without the time.
    var context: String?
    var note: String?

    var title: String {
        if let note, !note.isEmpty { return note }
        return "Bookmark"
    }
}

extension MeetingSession {
    var bookmarks: [MeetingBookmark] {
        get {
            guard let data = bookmarksJSON?.data(using: .utf8) else { return [] }
            return ((try? JSONDecoder().decode([MeetingBookmark].self, from: data)) ?? []).sorted { $0.date < $1.date }
        }
        set {
            bookmarksJSON = newValue.isEmpty ? nil : (try? JSONEncoder().encode(newValue)).flatMap { String(data: $0, encoding: .utf8) }
        }
    }

    @discardableResult
    func addBookmark(at date: Date = .now, context: String?) -> MeetingBookmark {
        let trimmed = context?.trimmingCharacters(in: .whitespacesAndNewlines)
        let bookmark = MeetingBookmark(date: date, context: trimmed?.isEmpty == false ? String(trimmed!.prefix(280)) : nil)
        bookmarks = bookmarks + [bookmark]
        try? modelContext?.save()
        return bookmark
    }

    func removeBookmark(_ id: UUID) {
        bookmarks = bookmarks.filter { $0.id != id }
        try? modelContext?.save()
    }

    func setNote(_ note: String, ofBookmark id: UUID) {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        bookmarks = bookmarks.map { bookmark in
            guard bookmark.id == id else { return bookmark }
            var changed = bookmark
            changed.note = trimmed.isEmpty ? nil : trimmed
            return changed
        }
        try? modelContext?.save()
    }

    /// "Bookmark at 12:34, note: “…” (being said: “…”)", for exports and the AI.
    func bookmarkLine(_ bookmark: MeetingBookmark) -> String {
        var line = "Bookmark at \(MeetingMarkdownExporter.elapsedTimestamp(bookmark.date, since: startedAt))"
        if let note = bookmark.note { line += ", note: \u{201C}\(note)\u{201D}" }
        if let context = bookmark.context { line += " (being said: \u{201C}\(context)\u{201D})" }
        return line
    }
}
