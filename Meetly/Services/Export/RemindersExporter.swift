import EventKit
import Foundation
import SwiftData

/// Adds a meeting's open action items to Reminders on this Mac (EventKit; macOS asks once for
/// access), in a "Meets" list made in the default reminders account. Each item is added once.
@MainActor
enum RemindersExporter {
    enum Failure: LocalizedError {
        case denied
        case noAccount

        var errorDescription: String? {
            switch self {
            case .denied: "Meets isn't allowed to use Reminders. Turn it on in System Settings ▸ Privacy & Security ▸ Reminders."
            case .noAccount: "Reminders has no account to add a list to."
            }
        }
    }

    static let listName = "Meets"
    private static let store = EKEventStore()

    /// The items that would be added: open ones not added before.
    static func pendingItems(of session: MeetingSession) -> [ActionItem] {
        (session.summary?.sortedActionItems ?? []).filter { !$0.isCompleted && $0.reminderID == nil }
    }

    /// Returns how many reminders were added.
    @discardableResult
    static func send(_ session: MeetingSession) async throws -> Int {
        let items = pendingItems(of: session)
        guard !items.isEmpty else { return 0 }
        guard try await store.requestFullAccessToReminders() else { throw Failure.denied }
        let list = try meetsList()
        let note = "From \u{201C}\(session.displayTitle)\u{201D}, \(session.startedAt.formatted(date: .abbreviated, time: .shortened))"
        for item in items {
            let reminder = EKReminder(eventStore: store)
            reminder.calendar = list
            reminder.title = item.text
            reminder.notes = item.owner.map { "\(note)\nOwner: \($0)" } ?? note
            if let due = item.dueDate {
                reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day], from: due)
            }
            try store.save(reminder, commit: false)
            item.reminderID = reminder.calendarItemIdentifier
        }
        try store.commit()
        try? session.modelContext?.save()
        return items.count
    }

    private static func meetsList() throws -> EKCalendar {
        if let existing = store.calendars(for: .reminder).first(where: { $0.title == listName && $0.allowsContentModifications }) {
            return existing
        }
        guard let source = store.defaultCalendarForNewReminders()?.source else { throw Failure.noAccount }
        let list = EKCalendar(for: .reminder, eventStore: store)
        list.title = listName
        list.source = source
        try store.saveCalendar(list, commit: true)
        return list
    }
}
