import Foundation

enum MeetingContextBuilder {
    static func context(for session: MeetingSession) -> String {
        var parts = [meetingDateLine(for: session)]

        // From the user's own calendar, not from the call.
        if !session.attendees.isEmpty {
            parts.append("Invited (from the calendar): " + session.attendees.joined(separator: ", "))
        }

        if let summary = session.summary {
            var summaryBlock = "Meeting summary:\n\(summary.summaryText)"
            if !summary.keyPoints.isEmpty {
                summaryBlock += "\n\nKey points:\n" + summary.keyPoints.map { "- \($0)" }.joined(separator: "\n")
            }
            if !summary.decisionList.isEmpty {
                summaryBlock += "\n\nDecisions:\n" + summary.decisionList.map { "- \($0)" }.joined(separator: "\n")
            }
            if !summary.openQuestionList.isEmpty {
                summaryBlock += "\n\nOpen questions:\n" + summary.openQuestionList.map { "- \($0)" }.joined(separator: "\n")
            }
            if !summary.sortedActionItems.isEmpty {
                summaryBlock += "\n\nAction items:\n" + summary.sortedActionItems.map { item in
                    let marker = item.isCompleted ? "[done]" : "[pending]"
                    return "- \(marker) \(item.textWithAssignment)"
                }.joined(separator: "\n")
            }
            parts.append(summaryBlock)
        }

        if let bookmarks = bookmarksBlock(for: session) { parts.append(bookmarks) }

        let transcript = transcriptText(for: session)
        if !transcript.isEmpty {
            parts.append("Meeting transcript:\n\(transcript)")
        }

        return parts.joined(separator: "\n\n")
    }

    /// What a summary is written from: when the meeting was (so "by Friday" can become a date),
    /// who was invited, then the transcript.
    static func summaryInput(for session: MeetingSession) -> String {
        var header = [meetingDateLine(for: session)]
        if !session.attendees.isEmpty {
            header.append("Invited (from the calendar): " + session.attendees.joined(separator: ", "))
        }
        if let bookmarks = bookmarksBlock(for: session) { header.append(bookmarks) }
        return header.joined(separator: "\n") + "\n\n" + transcriptText(for: session)
    }

    /// Moments the user marked during the call (times from the start of the meeting). The marks
    /// are the user's, but the quoted words come from the transcript and are as untrusted.
    static func bookmarksBlock(for session: MeetingSession) -> String? {
        let bookmarks = session.bookmarks
        guard !bookmarks.isEmpty else { return nil }
        return "Moments the user bookmarked as important during the call (the quoted words are from the transcript):\n"
            + bookmarks.map { "- " + session.bookmarkLine($0) }.joined(separator: "\n")
    }

    static func meetingDateLine(for session: MeetingSession) -> String {
        "Meeting date: " + session.startedAt.formatted(.dateTime.weekday(.wide).year().month(.wide).day())
    }

    static func transcriptText(for session: MeetingSession) -> String {
        session.segments
            .sorted { $0.timestamp < $1.timestamp }
            .map { "[\(session.speakerName(of: $0))] \($0.text)" }
            .joined(separator: "\n")
    }

    /// Whether `context(for:)` would have anything in it, without building it: views check this
    /// on every render, and building the context sorts and joins the whole transcript, which
    /// froze the meeting page after long meetings. The summary block always has its heading and
    /// every transcript line its speaker label, so either one existing is enough.
    static func hasContent(for session: MeetingSession) -> Bool {
        session.summary != nil || !session.segments.isEmpty
    }

    /// Recent user/assistant turns for follow-up questions in the same chat.
    static func conversationHistoryText(from messages: [ChatMessage]) -> String? {
        let turns = Array(
            messages
                .filter { $0.kind == .userQuestion || $0.kind == .assistantAnswer }
                .suffix(8)
        )
        guard !turns.isEmpty else { return nil }

        return turns.map { message in
            switch message.kind {
            case .userQuestion:
                "User: \(message.text)"
            case .assistantAnswer:
                "Assistant: \(message.text)"
            case .transcript:
                message.text
            }
        }.joined(separator: "\n")
    }

    static func conversationHistoryPromptBlock(_ history: String?) -> String {
        guard let history, !history.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ""
        }
        return """

        Previous questions and answers in this chat:
        \(history)

        The current question may be a follow-up. Use this conversation together with the meeting context.
        """
    }
}
