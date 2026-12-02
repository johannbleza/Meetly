import Foundation
import SwiftData

/// Tags the user puts on meetings ("design", "acme", …), compared without case and without a
/// leading "#". The first spelling used is kept.
extension MeetingSession {
    var tagList: [String] { tags ?? [] }

    func hasTag(_ tag: String) -> Bool {
        tagList.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
    }

    func addTag(_ raw: String) {
        guard let tag = MeetingTags.normalized(raw), !hasTag(tag) else { return }
        tags = tagList + [tag]
        try? modelContext?.save()
    }

    func removeTag(_ tag: String) {
        let kept = tagList.filter { $0.caseInsensitiveCompare(tag) != .orderedSame }
        tags = kept.isEmpty ? nil : kept
        try? modelContext?.save()
    }

    func toggleTag(_ tag: String) {
        hasTag(tag) ? removeTag(tag) : addTag(tag)
    }
}

enum MeetingTags {
    static func normalized(_ raw: String) -> String? {
        var tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while tag.hasPrefix("#") { tag.removeFirst() }
        tag = tag.trimmingCharacters(in: .whitespaces)
        guard !tag.isEmpty else { return nil }
        return String(tag.prefix(40))
    }

    /// Every tag in use, most used first, then by name.
    static func all(in sessions: [MeetingSession]) -> [String] {
        var counts: [String: (name: String, count: Int)] = [:]
        for session in sessions {
            for tag in session.tagList {
                let key = tag.lowercased()
                counts[key] = (counts[key]?.name ?? tag, (counts[key]?.count ?? 0) + 1)
            }
        }
        return counts.values
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map(\.name)
    }

    @MainActor
    static func all(in context: ModelContext) -> [String] {
        all(in: (try? context.fetch(FetchDescriptor<MeetingSession>())) ?? [])
    }
}
