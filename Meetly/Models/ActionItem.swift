import Foundation
import SwiftData

@Model
final class ActionItem {
    var id: UUID
    var text: String
    var isCompleted: Bool
    var sortOrder: Int
    /// The reminder made from it in Reminders (`RemindersExporter`), so it isn't added twice.
    var reminderID: String?
    /// Who took it on, and by when, if anyone said. Optional so existing stores migrate.
    var owner: String?
    var dueDate: Date?
    var summary: MeetingSummary?

    init(
        text: String,
        sortOrder: Int = 0,
        isCompleted: Bool = false,
        summary: MeetingSummary? = nil
    ) {
        self.id = UUID()
        self.text = text
        self.isCompleted = isCompleted
        self.sortOrder = sortOrder
        self.summary = summary
    }
}

extension ActionItem {
    /// The owner and due date the AI found, if any.
    func apply(_ output: ActionItemOutput) {
        owner = output.cleanOwner
        dueDate = output.dueDate
    }

    /// "Maria · Due Fri, Dec 4", or nil with neither.
    var assignmentText: String? {
        var parts: [String] = []
        if let owner, !owner.isEmpty { parts.append(owner) }
        if let dueDate { parts.append("Due " + dueDate.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The text with " (Maria, due Dec 4, 2026)" when it has either, for exports and the AI.
    var textWithAssignment: String {
        var parts: [String] = []
        if let owner, !owner.isEmpty { parts.append(owner) }
        if let dueDate { parts.append("due " + dueDate.formatted(date: .abbreviated, time: .omitted)) }
        return parts.isEmpty ? text : "\(text) (\(parts.joined(separator: ", ")))"
    }

    var isOverdue: Bool {
        guard let dueDate, !isCompleted else { return false }
        return dueDate < Calendar.current.startOfDay(for: .now)
    }
}
