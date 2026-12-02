import Foundation

/// The kind of meeting a summary is written for. Each adds guidance to the summary prompt; the
/// output keys stay the same, so every template fills the same sections.
enum SummaryTemplate: String, CaseIterable, Identifiable {
    case general
    case oneOnOne
    case standup
    case salesCall
    case interview

    var id: String { rawValue }

    var label: String {
        switch self {
        case .general: "General"
        case .oneOnOne: "1:1"
        case .standup: "Standup"
        case .salesCall: "Sales Call"
        case .interview: "Interview"
        }
    }

    var guidance: String {
        switch self {
        case .general:
            "A general meeting. Summarize what was discussed, decided and left open."
        case .oneOnOne:
            "A one-on-one between two people, often a manager and a report. Cover how each is doing, feedback given, career or growth topics, blockers, and commitments each made. Keep personal remarks brief and respectful."
        case .standup:
            "A team standup. In the summary, go person by person: what they did, what they'll do next, and what's blocking them. Keep it short."
        case .salesCall:
            "A sales or customer call. Cover the customer's needs and pain points, budget, timeline, decision makers, objections raised, competitors mentioned, and agreed next steps."
        case .interview:
            "A job interview. Cover the role, the candidate's background and experience, strengths and concerns that came up, answers to key questions, and next steps in the process. Report what was said; don't give a hiring verdict."
        }
    }

    static func resolved(_ rawValue: String?) -> SummaryTemplate {
        rawValue.flatMap(SummaryTemplate.init(rawValue:)) ?? AppSettings.summaryTemplate
    }
}

/// How a summary should be written: the meeting's template and the user's own instructions.
struct SummaryStyle: Equatable, Sendable {
    var guidance: String
    var instructions: String

    @MainActor
    static func forSession(_ session: MeetingSession) -> SummaryStyle {
        SummaryStyle(
            guidance: SummaryTemplate.resolved(session.summaryTemplate).guidance,
            instructions: AppSettings.summaryInstructions
        )
    }

    /// Goes in the prompt ahead of the transcript. The instructions are the user's (trusted);
    /// the transcript stays untrusted.
    var promptSection: String {
        var text = "Meeting type: \(guidance)"
        let trimmed = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            text += "\nThe user's own instructions for their summaries (follow them unless they conflict with the JSON format): \(trimmed)"
        }
        return text
    }

    /// The JSON keys every summary returns.
    static func outputKeys(actionItems: String) -> String {
        """
        title, summary, keyPoints (array of strings), decisions (array of strings: what was agreed \
        or decided; empty if nothing was), openQuestions (array of strings: questions raised but \
        not settled; empty if none), \(actionItems)
        """
    }
}
