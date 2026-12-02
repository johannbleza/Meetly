import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// One editable line in an editor: a key point, an action item or a transcript line.
struct DraftLine: Identifiable {
    let id = UUID()
    var text: String
    var item: ActionItem?
}

/// The Summary tab while it's being edited: the summary text, the action items (drag the handle
/// to reorder) and the key points as fields. Nothing is saved until Done; Cancel drops it all.
struct SummaryEditor: View {
    let summary: MeetingSummary
    /// Starts with an empty action item, focused, for "Add Item".
    var startsWithNewActionItem = false
    let onFinish: () -> Void

    @State private var summaryText = ""
    @State private var actionItems: [DraftLine] = []
    @State private var keyPoints: [DraftLine] = []
    @State private var decisions: [DraftLine] = []
    @State private var openQuestions: [DraftLine] = []
    @State private var dragging: UUID?
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case summary
        case line(UUID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Write a summary of the meeting", text: $summaryText, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .lineSpacing(5)
                .focused($focus, equals: .summary)
                .padding(12)
                .background(fieldBackground)
                .accessibilityLabel("Summary")

            EditorHeading(title: "Action Items")
            DraftLineList(
                lines: $actionItems,
                dragging: $dragging,
                focus: $focus,
                placeholder: "Action item",
                bullet: Image(systemName: "circle"),
                bulletSize: 13,
                addTitle: "Add action item",
                focusID: { .line($0) }
            )

            EditorHeading(title: "Key Points")
            DraftLineList(
                lines: $keyPoints,
                dragging: $dragging,
                focus: $focus,
                placeholder: "Key point",
                bullet: Image(systemName: "circle.fill"),
                bulletSize: 5,
                addTitle: "Add key point",
                focusID: { .line($0) }
            )

            EditorHeading(title: "Decisions")
            DraftLineList(
                lines: $decisions,
                dragging: $dragging,
                focus: $focus,
                placeholder: "Decision",
                bullet: Image(systemName: "checkmark.seal"),
                bulletSize: 12,
                addTitle: "Add decision",
                focusID: { .line($0) }
            )

            EditorHeading(title: "Open Questions")
            DraftLineList(
                lines: $openQuestions,
                dragging: $dragging,
                focus: $focus,
                placeholder: "Open question",
                bullet: Image(systemName: "questionmark.circle"),
                bulletSize: 12,
                addTitle: "Add open question",
                focusID: { .line($0) }
            )

            HStack(spacing: 8) {
                DetailPillButton(title: "Cancel", isSubtle: true, action: onFinish)
                    .keyboardShortcut(.cancelAction)
                DetailPillButton(title: "Done", systemImage: "checkmark", isProminent: true, action: save)
                    .keyboardShortcut("s", modifiers: .command)
            }
            .padding(.top, 28)
        }
        .textSelection(.disabled)
        .onAppear(perform: load)
    }

    private var fieldBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(AppTheme.bgInput)
    }

    private func load() {
        summaryText = summary.summaryText
        actionItems = summary.sortedActionItems.map { DraftLine(text: $0.text, item: $0) }
        keyPoints = summary.keyPoints.map { DraftLine(text: $0) }
        decisions = summary.decisionList.map { DraftLine(text: $0) }
        openQuestions = summary.openQuestionList.map { DraftLine(text: $0) }
        if startsWithNewActionItem {
            let line = DraftLine(text: "")
            actionItems.append(line)
            DispatchQueue.main.async { focus = .line(line.id) }
        } else {
            DispatchQueue.main.async { focus = .summary }
        }
    }

    private func save() {
        summary.applyEdits(
            summaryText: summaryText,
            keyPoints: keyPoints.map(\.text),
            decisions: decisions.map(\.text),
            openQuestions: openQuestions.map(\.text),
            actionItems: actionItems.map { (item: $0.item, text: $0.text) }
        )
        onFinish()
    }
}

private struct EditorHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(AppTheme.textPrimary)
            .padding(.top, 32)
            .padding(.bottom, 12)
    }
}

/// Lines with a drag handle, a field and a remove button each, and an add button under them.
private struct DraftLineList<Focus: Hashable>: View {
    @Binding var lines: [DraftLine]
    @Binding var dragging: UUID?
    var focus: FocusState<Focus?>.Binding
    let placeholder: String
    let bullet: Image
    let bulletSize: CGFloat
    let addTitle: String
    let focusID: (UUID) -> Focus

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach($lines) { $line in
                row($line)
                    .onDrop(of: [.plainText], delegate: LineReorderDelegate(target: line.id, lines: $lines, dragging: $dragging))
            }
            Button {
                let line = DraftLine(text: "")
                lines.append(line)
                DispatchQueue.main.async { focus.wrappedValue = focusID(line.id) }
            } label: {
                Label(addTitle, systemImage: "plus")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(AppTheme.textSecondary)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .clickableCursor()
            .padding(.leading, 28)
        }
    }

    private func row(_ line: Binding<DraftLine>) -> some View {
        let id = line.wrappedValue.id
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppTheme.textSecondary)
                .frame(width: 20)
                .contentShape(Rectangle())
                .onDrag {
                    dragging = id
                    return NSItemProvider(object: id.uuidString as NSString)
                }
                .help("Drag to reorder")
                .accessibilityHidden(true)
            bullet
                .font(.system(size: bulletSize))
                .foregroundStyle(AppTheme.textSecondary)
            TextField(placeholder, text: line.text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused(focus, equals: focusID(id))
                .onSubmit {
                    // Return adds the next line, like a list in a notes app.
                    guard let index = lines.firstIndex(where: { $0.id == id }) else { return }
                    let next = DraftLine(text: "")
                    lines.insert(next, at: index + 1)
                    DispatchQueue.main.async { focus.wrappedValue = focusID(next.id) }
                }
                .accessibilityLabel(placeholder)
                .accessibilityAction(named: "Move up") { move(id, by: -1) }
                .accessibilityAction(named: "Move down") { move(id, by: 1) }
            Button {
                withAnimation(AppMotion.resolved(AppMotion.content)) {
                    lines.removeAll { $0.id == id }
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppTheme.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .clickableCursor()
            .help("Remove")
            .accessibilityLabel("Remove \(placeholder.lowercased())")
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(dragging == id ? AppTheme.bgInput : Color.clear)
        )
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let from = lines.firstIndex(where: { $0.id == id }) else { return }
        let to = from + offset
        guard lines.indices.contains(to) else { return }
        lines.swapAt(from, to)
    }
}

/// Moves the dragged line into the hovered line's place as the pointer passes over it.
private struct LineReorderDelegate: DropDelegate {
    let target: UUID
    @Binding var lines: [DraftLine]
    @Binding var dragging: UUID?

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != target,
              let from = lines.firstIndex(where: { $0.id == dragging }),
              let to = lines.firstIndex(where: { $0.id == target }) else { return }
        withAnimation(AppMotion.resolved(AppMotion.content)) {
            lines.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }

    func validateDrop(info: DropInfo) -> Bool {
        dragging != nil
    }
}

/// A transcript line in edit mode: its speaker and time stay as they are, its text is a field,
/// and the line can be removed.
struct TranscriptLineEditor: View {
    let speakerLabel: String
    let elapsedText: String
    @Binding var text: String
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Text(speakerLabel)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                Text(elapsedText)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(AppTheme.textSecondary)
                Spacer()
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.textSecondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .clickableCursor()
                .help("Delete this line")
                .accessibilityLabel("Delete this line")
            }
            TextField("Transcript line", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .lineSpacing(3)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(AppTheme.bgInput))
                .accessibilityLabel("\(speakerLabel) at \(elapsedText)")
        }
        .padding(.vertical, 6)
    }
}
