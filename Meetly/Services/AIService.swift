import Foundation

/// Fronts Apple Intelligence, the on-device model every AI feature uses. Nothing leaves the Mac.
@MainActor
final class AIService {
    private let client = FoundationModelsClient()

    var isAvailable: Bool {
        FoundationModelsClient.isAvailable
    }

    /// Why AI features can't run on this Mac right now, or nil if they can.
    var availabilityMessage: String? {
        FoundationModelsClient.availabilityMessage
    }

    /// Answers about a transcript. `onPartialAnswer` gets the answer as it's written; the
    /// returned text is the final answer.
    func answerQuestion(
        transcript: String,
        question: String,
        conversationHistory: String? = nil,
        duringCall: Bool = false,
        onPartialAnswer: (@MainActor (String) -> Void)? = nil
    ) async throws -> String {
        let answer = try await client.answerQuestion(
            transcript: transcript,
            question: question,
            conversationHistory: conversationHistory,
            duringCall: duringCall,
            onPartialText: onPartialAnswer
        )
        // Answers are shown as plain text; the model writes Markdown despite the prompt.
        return PlainAnswerText.clean(answer)
    }

    func generateSummary(from transcript: String, style: SummaryStyle) async throws -> SummaryOutput {
        try await client.generateSummary(from: transcript, style: style)
    }

    func generateActionItems(from context: String) async throws -> [ActionItemOutput] {
        try await client.generateActionItems(from: context)
    }

    func testConnection() async throws {
        try await client.testConnection()
    }
}
