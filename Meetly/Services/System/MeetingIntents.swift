import AppIntents
import Foundation
import SwiftData

/// Shortcuts and Siri: start and stop a recording, and ask about the last meeting. They run in
/// the app's process and reach its `SessionManager` and store through `IntentTargets`, set in
/// `MeetlyApp.init` before any intent can run.
@MainActor
enum IntentTargets {
    static var sessionManager: SessionManager?
    static var container: ModelContainer?

    static func requireSessionManager() throws -> SessionManager {
        guard let sessionManager else { throw IntentError.message("Meets isn't ready yet. Try again in a moment.") }
        return sessionManager
    }
}

struct StartRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Recording"
    static let description = IntentDescription("Starts recording a meeting in Meets.")
    /// Recording asks for the meeting audio in the share picker, which needs the app in front.
    static let supportedModes: IntentModes = .foreground

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let sessionManager = try IntentTargets.requireSessionManager()
        guard sessionManager.state == .idle else {
            return .result(dialog: "Meets is already recording.")
        }
        await sessionManager.startMeeting()
        if let error = sessionManager.errorMessage, sessionManager.state == .idle {
            throw IntentError.message(error)
        }
        return .result(dialog: "Recording.")
    }
}

struct StopRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Recording"
    static let description = IntentDescription("Stops the meeting Meets is recording and writes its summary.")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let sessionManager = try IntentTargets.requireSessionManager()
        guard sessionManager.state == .recording || sessionManager.state == .paused else {
            return .result(dialog: "Meets isn't recording.")
        }
        await sessionManager.stopMeeting()
        return .result(dialog: "Stopped. The summary is on its way.")
    }
}

struct AskLastMeetingIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask About Last Meeting"
    static let description = IntentDescription("Asks the AI a question about your most recent meeting.")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Question", requestValueDialog: "What do you want to know about your last meeting?")
    var question: String

    static var parameterSummary: some ParameterSummary {
        Summary("Ask about the last meeting: \(\.$question)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        guard let container = IntentTargets.container else { throw IntentError.message("Meets isn't ready yet. Try again in a moment.") }
        let answer = try await Self.answer(question, in: container.mainContext)
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }

    /// The newest meeting with something in it, under the same rules as asking on its page:
    /// its transcript goes to the AI as untrusted meeting content.
    @MainActor
    static func answer(_ question: String, in context: ModelContext) async throws -> String {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw IntentError.message("Ask a question about the meeting.") }
        var descriptor = FetchDescriptor<MeetingSession>(sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
        descriptor.fetchLimit = 20
        let sessions = try context.fetch(descriptor)
        guard let session = sessions.first(where: { !$0.isArchivedValue && MeetingContextBuilder.hasContent(for: $0) }) else {
            throw IntentError.message("There's no meeting to ask about yet.")
        }
        let answer = try await AIService().answerQuestion(
            transcript: MeetingContextBuilder.context(for: session),
            question: trimmed + "\n\n(About my meeting \u{201C}\(session.displayTitle)\u{201D}. Answer in a few sentences.)"
        )
        return answer.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum IntentError: Error, CustomLocalizedStringResourceConvertible {
    case message(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .message(let text): "\(text)"
        }
    }
}

struct MeetsShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartRecordingIntent(),
            phrases: ["Start recording in \(.applicationName)", "Record a meeting with \(.applicationName)"],
            shortTitle: "Start Recording",
            systemImageName: "record.circle"
        )
        AppShortcut(
            intent: StopRecordingIntent(),
            phrases: ["Stop recording in \(.applicationName)", "Stop the \(.applicationName) recording"],
            shortTitle: "Stop Recording",
            systemImageName: "stop.circle"
        )
        AppShortcut(
            intent: AskLastMeetingIntent(),
            phrases: ["Ask \(.applicationName) about my last meeting"],
            shortTitle: "Ask About Last Meeting",
            systemImageName: "sparkles"
        )
    }
}
