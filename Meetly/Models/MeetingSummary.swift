import Foundation
import SwiftData

@Model
final class MeetingSummary {
    var summaryText: String
    var keyPoints: [String]
    @Relationship(deleteRule: .cascade, inverse: \ActionItem.summary)
    var actionItems: [ActionItem]
    var generatedAt: Date
    /// Set when the user edits the summary, key points or action items by hand, so regenerating
    /// asks before replacing their changes. Optional so existing stores migrate.
    var editedAt: Date?
    /// What was decided and what was left open. Optional so existing stores migrate.
    var decisions: [String]?
    var openQuestions: [String]?
    var session: MeetingSession?

    init(
        summaryText: String,
        keyPoints: [String] = [],
        actionItems: [ActionItem] = [],
        generatedAt: Date = .now,
        session: MeetingSession? = nil
    ) {
        self.summaryText = summaryText
        self.keyPoints = keyPoints
        self.actionItems = actionItems
        self.generatedAt = generatedAt
        self.session = session
    }

    var decisionList: [String] { decisions ?? [] }
    var openQuestionList: [String] { openQuestions ?? [] }

    /// Takes the generated sections other than action items.
    func apply(_ output: SummaryOutput) {
        summaryText = output.summary
        keyPoints = output.keyPoints
        decisions = Self.clean(output.decisions)
        openQuestions = Self.clean(output.openQuestions)
    }

    private static func clean(_ lines: [String]?) -> [String]? {
        let kept = (lines ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return kept.isEmpty ? nil : kept
    }

    var sortedActionItems: [ActionItem] {
        actionItems.sorted { $0.sortOrder < $1.sortOrder }
    }
}
