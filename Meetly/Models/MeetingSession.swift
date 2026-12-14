import Foundation
import SwiftData

@Model
final class MeetingSession {
    var id: UUID
    var startedAt: Date
    var endedAt: Date?
    var title: String?
    /// Set once the user renames the meeting, so a regenerated summary keeps their title.
    var titleEditedAt: Date?
    /// The language this meeting is transcribed in, when it differs from the app's setting
    /// (`TranscriptionLanguage`). Optional so existing stores migrate.
    var transcriptionLanguage: String?
    /// The language the transcript was translated into on this Mac, if it was.
    var translationLanguage: String?
    /// When the remote speakers were last told apart (`SpeakerIdentifier`).
    var speakersIdentifiedAt: Date?
    /// The names given to this meeting's speakers, JSON `[speaker key: name]` (`speakerNames`).
    /// A string rather than a dictionary so existing stores migrate.
    var speakerNamesJSON: String?
    /// The calendar event the meeting was recorded during, and its title, if the calendar is on.
    var calendarEventID: String?
    var calendarEventTitle: String?
    /// Who else was invited, from the calendar event: JSON `[String]` (`attendees`).
    var attendeesJSON: String?
    /// The summary template for this meeting (`SummaryTemplate`), when not the app's default.
    var summaryTemplate: String?
    /// The user's tags, in the order added (`MeetingTags`). Optional so existing stores migrate.
    var tags: [String]?
    /// When the meeting was added to the library: recorded or imported (an import's `startedAt`
    /// is the file's date). Nil for meetings from before it was kept.
    var addedAt: Date?
    /// Bookmarks, from a removed feature: no longer read or written, but kept so the store
    /// doesn't have to migrate (SwiftData migrations here are destructive).
    var bookmarksJSON: String?
    var isArchived: Bool?
    var archivedAt: Date?
    /// Set while the meeting is pinned to the top of the meetings list.
    var pinnedAt: Date?
    /// Time between recording stretches of a continued meeting, left out of `duration`.
    var continuationGapDuration: TimeInterval?
    /// Files and folders attached for the AI, from a removed feature: no longer read or written,
    /// but kept so the store doesn't have to migrate.
    var contextPaths: [String]?
    @Relationship(deleteRule: .cascade, inverse: \TranscriptSegment.session)
    var segments: [TranscriptSegment]
    @Relationship(deleteRule: .cascade, inverse: \MeetingSummary.session)
    var summary: MeetingSummary?
    /// Questions asked about this meeting and their answers. Optional so existing stores migrate.
    @Relationship(deleteRule: .cascade, inverse: \QAMessage.session)
    var qaMessages: [QAMessage]?

    init(
        id: UUID = UUID(),
        startedAt: Date = .now,
        endedAt: Date? = nil,
        title: String? = nil,
        isArchived: Bool? = false,
        archivedAt: Date? = nil,
        segments: [TranscriptSegment] = [],
        summary: MeetingSummary? = nil
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.title = title
        self.isArchived = isArchived
        self.archivedAt = archivedAt
        self.segments = segments
        self.summary = summary
        self.addedAt = .now
    }

    /// How old the meeting is for `MeetingRetention`: when it last ended (a continued meeting
    /// counts from its latest recording) or was added (an import of an old file counts from the
    /// import), whichever is later.
    var lastActivityAt: Date {
        max(addedAt ?? .distantPast, endedAt ?? startedAt)
    }

    var duration: TimeInterval? {
        guard let endedAt else { return nil }
        return max(0, endedAt.timeIntervalSince(startedAt) - (continuationGapDuration ?? 0))
    }

    var displayTitle: String {
        if let title, !title.isEmpty { return title }
        return startedAt.formatted(date: .abbreviated, time: .shortened)
    }

    /// A title from the AI, unless the user has named the meeting themselves.
    /// After a meeting, the user's title or the calendar event's says more than a generated one
    /// and is kept. A summary the user regenerates (`replacingTitle`) takes the new title anyway.
    func applyGeneratedTitle(_ generated: String, replacingTitle: Bool = false) {
        guard replacingTitle || (titleEditedAt == nil && calendarEventTitle == nil) else { return }
        let trimmed = generated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        title = trimmed
        titleEditedAt = nil
    }

    /// The user's own title. An empty name leaves the title as it was.
    func rename(to newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != title else { return }
        title = trimmed
        titleEditedAt = .now
        try? modelContext?.save()
    }

    var attendees: [String] {
        get {
            guard let data = attendeesJSON?.data(using: .utf8) else { return [] }
            return (try? JSONDecoder().decode([String].self, from: data)) ?? []
        }
        set {
            attendeesJSON = newValue.isEmpty ? nil : (try? JSONEncoder().encode(newValue)).flatMap { String(data: $0, encoding: .utf8) }
        }
    }

    /// Takes the title and attendees of the calendar event it's recorded during.
    func apply(_ event: CalendarService.Event) {
        calendarEventID = event.id
        calendarEventTitle = event.title
        if titleEditedAt == nil { title = event.title }
        attendees = event.attendees
    }

    var isArchivedValue: Bool {
        isArchived ?? false
    }

    var isPinned: Bool {
        pinnedAt != nil
    }

    var sortedQAMessages: [QAMessage] {
        (qaMessages ?? []).sorted { $0.timestamp < $1.timestamp }
    }
}
