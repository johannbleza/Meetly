import Foundation
import OSLog

/// One place an answer can come from.
enum AIBackend: Equatable {
    case agent(CLIAgent)
    case appleIntelligence

    var label: String {
        switch self {
        case .agent(let agent): agent.label
        case .appleIntelligence: AIProvider.appleIntelligence.label
        }
    }
}

/// Fronts the AI providers. With fallback on (`AppSettings.aiFallbackEnabled`), a request the
/// selected command-line tool can't serve (not installed, signed out, out of usage, failed) goes to
/// the other tool, then to Apple Intelligence as the last resort. Apple Intelligence as the selected
/// provider never falls back to a tool, since that would send an on-device user's meetings off the Mac,
/// except for images and attached context, which it can't read (as before).
@MainActor
final class AIService {
    private let foundationClient = FoundationModelsClient()
    private let logger = Logger(subsystem: "johann.Meetly", category: "AIFallback")

    /// Tools that just reported a usage limit, and when to try them again. Limits last hours, so
    /// trying the tool first on every question would add its failure time to each answer.
    private static var limitedUntil: [CLIAgent: Date] = [:]
    private static let limitBackoff: TimeInterval = 15 * 60

    var provider: AIProvider {
        AppSettings.aiProvider
    }

    /// Which backend gave the last successful answer, summary or action items.
    private(set) var lastAnsweredBy: AIBackend?

    /// Where requests go, in order, among those installed and available. Tools out of usage go
    /// last rather than away, in case the limit has reset.
    func backends(needsTools: Bool) -> [AIBackend] {
        let fallback = AppSettings.aiFallbackEnabled
        var order: [AIBackend]
        switch provider {
        case .claude:
            order = fallback ? [.agent(.claude), .agent(.codex), .appleIntelligence] : [.agent(.claude)]
        case .codex:
            order = fallback ? [.agent(.codex), .agent(.claude), .appleIntelligence] : [.agent(.codex)]
        case .appleIntelligence:
            order = needsTools ? CLIAgent.allCases.map(AIBackend.agent) : [.appleIntelligence]
        }
        if needsTools {
            order.removeAll { $0 == .appleIntelligence }
        }
        let available = order.filter { backend in
            switch backend {
            case .agent(let agent): agent.isInstalled
            case .appleIntelligence: FoundationModelsClient.isAvailable
            }
        }
        let now = Date.now
        let isLimited: (AIBackend) -> Bool = { backend in
            guard case .agent(let agent) = backend, let until = Self.limitedUntil[agent] else { return false }
            return until > now
        }
        return available.filter { !isLimited($0) } + available.filter(isLimited)
    }

    var isAvailable: Bool {
        !backends(needsTools: false).isEmpty
    }

    var availabilityMessage: String? {
        guard !isAvailable else { return nil }
        if let agent = provider.cliAgent {
            return agent.setupMessage
        }
        return FoundationModelsClient.availabilityMessage
    }

    /// The first tool for images and attached context, which the on-device model can't read.
    var toolAgent: CLIAgent? {
        for case .agent(let agent) in backends(needsTools: true) {
            return agent
        }
        return nil
    }

    func answerQuestion(
        transcript: String,
        question: String,
        images: [ChatImageAttachment] = [],
        context: [URL] = [],
        conversationHistory: String? = nil,
        duringCall: Bool = false,
        onPartialAnswer: (@MainActor (String) -> Void)? = nil
    ) async throws -> String {
        let needsTools = !images.isEmpty || !context.isEmpty
        let backends = backends(needsTools: needsTools)
        guard !backends.isEmpty else {
            throw AIError.unavailable(
                needsTools ? Self.toolsUnavailableMessage(images: !images.isEmpty) : unavailableMessage
            )
        }
        let attachments = context.isEmpty ? ContextAttachments() : await ContextAttachments.load(context)

        return try await withFallback(backends, onSwitch: {
            // The next one starts from "Thinking…", not from the failed one's half answer.
            onPartialAnswer?("")
        }) { backend in
            switch backend {
            case .agent(let agent):
                try await Self.streaming(onPartialAnswer) { onPartialText in
                    try await CLIAgentClient(agent: agent).answerQuestion(
                        transcript: transcript,
                        question: question,
                        images: images,
                        context: attachments,
                        conversationHistory: conversationHistory,
                        duringCall: duringCall,
                        onPartialText: onPartialText
                    )
                }
            case .appleIntelligence:
                try await foundationClient.answerQuestion(
                    transcript: transcript,
                    question: question,
                    conversationHistory: conversationHistory
                )
            }
        }
    }

    func generateSummary(from transcript: String, style: SummaryStyle) async throws -> SummaryOutput {
        try await withFallback(try availableBackends()) { backend in
            switch backend {
            case .agent(let agent):
                try await CLIAgentClient(agent: agent).generateSummary(from: transcript, style: style)
            case .appleIntelligence:
                try await foundationClient.generateSummary(from: transcript, style: style)
            }
        }
    }

    func generateActionItems(from context: String) async throws -> [ActionItemOutput] {
        try await withFallback(try availableBackends()) { backend in
            switch backend {
            case .agent(let agent):
                try await CLIAgentClient(agent: agent).generateActionItems(from: context)
            case .appleIntelligence:
                try await foundationClient.generateActionItems(from: context)
            }
        }
    }

    /// Tests the selected provider only: falling back would hide a broken sign-in.
    func testConnection() async throws {
        if let agent = provider.cliAgent {
            try await CLIAgentClient(agent: agent).testConnection()
        } else {
            try await foundationClient.testConnection()
        }
    }

    // MARK: - Fallback

    private var unavailableMessage: String {
        availabilityMessage ?? "Configure \(provider.label) in Settings."
    }

    private func availableBackends() throws -> [AIBackend] {
        let backends = backends(needsTools: false)
        guard !backends.isEmpty else { throw AIError.unavailable(unavailableMessage) }
        return backends
    }

    /// Tries each backend in turn until one answers. Throws the first one's error if none does,
    /// since that's the provider the user picked. Cancelling stops here, without trying the rest.
    private func withFallback<T>(
        _ backends: [AIBackend],
        onSwitch: () -> Void = {},
        _ run: (AIBackend) async throws -> T
    ) async throws -> T {
        var firstError: Error?
        for (index, backend) in backends.enumerated() {
            if index > 0 {
                onSwitch()
            }
            do {
                let result = try await run(backend)
                lastAnsweredBy = backend
                if case .agent(let agent) = backend {
                    Self.limitedUntil[agent] = nil
                }
                if index > 0 {
                    logger.notice("Answered by \(backend.label, privacy: .public) after \(backends[0].label, privacy: .public) failed")
                }
                return result
            } catch {
                if error is CancellationError || Task.isCancelled {
                    throw error
                }
                logger.notice("\(backend.label, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                if case .agent(let agent) = backend, Self.isUsageLimit(error) {
                    Self.limitedUntil[agent] = Date.now.addingTimeInterval(Self.limitBackoff)
                }
                firstError = firstError ?? error
            }
        }
        throw firstError ?? AIError.unavailable(unavailableMessage)
    }

    /// Whether a tool's error reads like an exhausted plan or rate limit.
    private static func isUsageLimit(_ error: Error) -> Bool {
        let message = error.localizedDescription.lowercased()
        return ["usage limit", "rate limit", "limit reached", "reached your", "hit your", "quota", "429", "too many requests"]
            .contains { message.contains($0) }
    }

    /// Runs `answer`, handing the text written so far to `onPartialAnswer` on the main actor.
    /// Partials arrive on a pipe-reading thread for every few words; only the newest is kept, so
    /// the overlay redraws at most every `partialInterval` and never shows an older text after a
    /// newer one. Delivery stops when this returns, so no partial lands after the final answer.
    private static func streaming(
        _ onPartialAnswer: (@MainActor (String) -> Void)?,
        answer: (_ onPartialText: (@Sendable (String) -> Void)?) async throws -> String
    ) async throws -> String {
        guard let onPartialAnswer else {
            return try await answer(nil)
        }
        let (partials, continuation) = AsyncStream.makeStream(
            of: String.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        let delivery = Task { @MainActor in
            for await text in partials {
                onPartialAnswer(text)
                try? await Task.sleep(for: partialInterval)
            }
        }
        defer { delivery.cancel() }
        do {
            let result = try await answer { _ = continuation.yield($0) }
            continuation.finish()
            return result
        } catch {
            continuation.finish()
            throw error
        }
    }

    private static let partialInterval = Duration.milliseconds(70)

    static func toolsUnavailableMessage(images: Bool) -> String {
        "Install and sign in to Claude Code or Codex to ask about \(images ? "images" : "attached files and folders")."
    }
}
