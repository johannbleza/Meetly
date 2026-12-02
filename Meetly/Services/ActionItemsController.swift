import Foundation
import SwiftData

@MainActor
@Observable
final class ActionItemsController {
    private(set) var isGenerating = false
    private(set) var errorMessage: String?

    let session: MeetingSession
    private let modelContext: ModelContext
    private let aiService = AIService()
    private var task: Task<Void, Never>?

    init(session: MeetingSession, modelContext: ModelContext) {
        self.session = session
        self.modelContext = modelContext
    }

    var isAvailable: Bool {
        aiService.isAvailable
    }

    var availabilityMessage: String? {
        aiService.availabilityMessage
    }

    var canGenerate: Bool {
        hasSourceContent && isAvailable && !isGenerating
    }

    var hasSourceContent: Bool {
        MeetingContextBuilder.hasContent(for: session)
    }

    /// Starts generating, as a task `cancel()` can stop.
    func start() {
        guard canGenerate, task == nil else { return }
        task = Task {
            await generate()
            task = nil
        }
    }

    /// Stops generating. Whatever was there before is left as it was.
    func cancel() {
        task?.cancel()
    }

    func generate(replacingExisting: Bool = true) async {
        guard canGenerate else { return }

        isGenerating = true
        errorMessage = nil
        defer { isGenerating = false }

        guard aiService.isAvailable else {
            errorMessage = aiService.availabilityMessage
                ?? "Configure \(aiService.provider.label) in Settings to generate action items."
            return
        }

        guard hasSourceContent else {
            errorMessage = "This meeting has no transcript or summary to extract action items from."
            return
        }

        do {
            let context = MeetingContextBuilder.context(for: session)
            let items = try await aiService.generateActionItems(from: context)
            guard !Task.isCancelled else { return }

            guard let summary = session.summary else { return }

            if replacingExisting {
                for item in summary.actionItems {
                    modelContext.delete(item)
                }
                summary.actionItems.removeAll()
            }

            let startOrder = replacingExisting ? 0 : summary.actionItems.count
            for (offset, output) in items.enumerated() {
                let trimmed = output.task.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let item = ActionItem(text: trimmed, sortOrder: startOrder + offset, summary: summary)
                item.apply(output)
                summary.actionItems.append(item)
                modelContext.insert(item)
            }

            try modelContext.save()
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            errorMessage = error.localizedDescription
        }
    }

    func toggleCompletion(for item: ActionItem) {
        item.isCompleted.toggle()
        // Persist after the current turn so the checkbox can flip without
        // blocking on a full SwiftData save of a large meeting store.
        Task { try? modelContext.save() }
    }
}
