import Foundation
import SwiftData

/// Hand edits to a meeting's summary, key points, action items and transcript. Each one saves
/// and marks the summary as edited, so regenerating it asks first.
extension MeetingSummary {
    func setSummaryText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != summaryText else { return }
        summaryText = trimmed
        markEdited()
    }

    func setKeyPoints(_ points: [String]) {
        let cleaned = points
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard cleaned != keyPoints else { return }
        keyPoints = cleaned
        markEdited()
    }

    @discardableResult
    func addActionItem(_ text: String) -> ActionItem? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let modelContext else { return nil }
        let item = ActionItem(text: trimmed, sortOrder: (actionItems.map(\.sortOrder).max() ?? -1) + 1, summary: self)
        modelContext.insert(item)
        actionItems.append(item)
        markEdited()
        return item
    }

    func setText(_ text: String, of item: ActionItem) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != item.text else { return }
        // An emptied item is removed rather than kept as a blank line.
        if trimmed.isEmpty {
            deleteActionItem(item)
        } else {
            item.text = trimmed
            markEdited()
        }
    }

    func deleteActionItem(_ item: ActionItem) {
        actionItems.removeAll { $0.persistentModelID == item.persistentModelID }
        modelContext?.delete(item)
        renumberActionItems()
        markEdited()
    }

    /// Moves an item to `index` in the sorted list.
    func moveActionItem(_ item: ActionItem, to index: Int) {
        var ordered = sortedActionItems
        guard let from = ordered.firstIndex(where: { $0.persistentModelID == item.persistentModelID }) else { return }
        let target = max(0, min(index, ordered.count - 1))
        guard from != target else { return }
        ordered.remove(at: from)
        ordered.insert(item, at: target)
        for (order, entry) in ordered.enumerated() { entry.sortOrder = order }
        markEdited()
    }

    private func renumberActionItems() {
        for (order, entry) in sortedActionItems.enumerated() { entry.sortOrder = order }
    }

    private func markEdited() {
        editedAt = .now
        try? modelContext?.save()
    }
}

extension MeetingSession {
    /// A blank summary to hold hand-written action items when no summary has been generated.
    func summaryForEditing() -> MeetingSummary? {
        if let summary { return summary }
        guard let modelContext else { return nil }
        let created = MeetingSummary(summaryText: "", session: self)
        created.editedAt = .now
        modelContext.insert(created)
        summary = created
        try? modelContext.save()
        return created
    }

    func setText(_ text: String, of segment: TranscriptSegment) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != segment.text else { return }
        if trimmed.isEmpty {
            deleteSegment(segment)
        } else {
            segment.text = trimmed
            // Its translation no longer matches.
            segment.translatedText = nil
            try? modelContext?.save()
        }
    }

    func deleteSegment(_ segment: TranscriptSegment) {
        segments.removeAll { $0.persistentModelID == segment.persistentModelID }
        modelContext?.delete(segment)
        try? modelContext?.save()
    }
}

extension MeetingSummary {
    /// Saves the summary editor's drafts in one go: the text, the key points, and the action
    /// items in their new order (existing items keep their done state; blank lines are dropped).
    func applyEdits(
        summaryText newText: String,
        keyPoints newPoints: [String],
        decisions newDecisions: [String]? = nil,
        openQuestions newQuestions: [String]? = nil,
        actionItems lines: [(item: ActionItem?, text: String)]
    ) {
        guard let modelContext else { return }
        var changed = false

        func cleaned(_ lines: [String]) -> [String]? {
            let kept = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            return kept.isEmpty ? nil : kept
        }
        if let newDecisions, cleaned(newDecisions) != decisions {
            decisions = cleaned(newDecisions)
            changed = true
        }
        if let newQuestions, cleaned(newQuestions) != openQuestions {
            openQuestions = cleaned(newQuestions)
            changed = true
        }

        let trimmedText = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedText != summaryText {
            summaryText = trimmedText
            changed = true
        }

        let points = newPoints
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if points != keyPoints {
            keyPoints = points
            changed = true
        }

        let kept = lines
            .map { (item: $0.item, text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.text.isEmpty }
        let keptIDs = Set(kept.compactMap { $0.item?.persistentModelID })
        for item in actionItems where !keptIDs.contains(item.persistentModelID) {
            actionItems.removeAll { $0.persistentModelID == item.persistentModelID }
            modelContext.delete(item)
            changed = true
        }
        for (order, line) in kept.enumerated() {
            if let item = line.item {
                if item.text != line.text { item.text = line.text; changed = true }
                if item.sortOrder != order { item.sortOrder = order; changed = true }
            } else {
                let item = ActionItem(text: line.text, sortOrder: order, summary: self)
                modelContext.insert(item)
                actionItems.append(item)
                changed = true
            }
        }

        if changed {
            editedAt = .now
            try? modelContext.save()
        }
    }
}
