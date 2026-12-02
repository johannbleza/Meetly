import Foundation
import SwiftData

/// Builds what the AI reads to answer a question about all of the user's meetings: the
/// meetings that best match the question's words (newer first among equals), each with its
/// summary, decisions, open questions and action items, and for the best matches the transcript
/// lines around each match. It's all meeting content, so it goes to the AI exactly where a single
/// meeting's transcript does, under the same untrusted-transcript rules and tool limits.
enum LibraryContextBuilder {
    struct Result {
        let text: String
        /// The meetings included, most relevant first.
        let sources: [MeetingSession]
    }

    /// Apple Intelligence keeps only the end of a long input, so the most relevant meetings are
    /// written last.
    @MainActor
    static func build(question: String, sessions: [MeetingSession], budget: Int) -> Result {
        let keywords = keywords(in: question)
        let ranked = sessions
            .map { (session: $0, score: score($0, keywords: keywords)) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.session.startedAt > $1.session.startedAt }

        var blocks: [String] = []
        var included: [MeetingSession] = []
        var used = 0
        for (rank, entry) in ranked.enumerated() {
            let withExcerpts = rank < 5 && entry.score > 0
            let block = Self.block(for: entry.session, keywords: keywords, excerpts: withExcerpts)
            guard used + block.count <= budget else {
                if included.count >= 3 { break } else { continue }
            }
            blocks.append(block)
            included.append(entry.session)
            used += block.count
        }

        let header = """
        Notes from the user's meetings on this Mac, \(included.count) of \(sessions.count), the most \
        relevant last. Today is \(Date.now.formatted(.dateTime.weekday(.wide).year().month(.wide).day())).
        """
        return Result(text: ([header] + blocks.reversed()).joined(separator: "\n\n---\n\n"), sources: included)
    }

    @MainActor
    private static func block(for session: MeetingSession, keywords: Set<String>, excerpts: Bool) -> String {
        var lines = ["Meeting: \(session.displayTitle) (\(session.startedAt.formatted(date: .complete, time: .shortened)))"]
        if !session.attendees.isEmpty { lines.append("Invited: " + session.attendees.joined(separator: ", ")) }
        if let summary = session.summary {
            if !summary.summaryText.isEmpty { lines.append("Summary: " + summary.summaryText) }
            if !summary.decisionList.isEmpty { lines.append("Decisions: " + summary.decisionList.joined(separator: "; ")) }
            if !summary.openQuestionList.isEmpty { lines.append("Open questions: " + summary.openQuestionList.joined(separator: "; ")) }
            if !summary.sortedActionItems.isEmpty {
                lines.append("Action items: " + summary.sortedActionItems.map {
                    ($0.isCompleted ? "[done] " : "[open] ") + $0.textWithAssignment
                }.joined(separator: "; "))
            }
        }
        if excerpts || session.summary == nil {
            let excerpt = transcriptExcerpt(session, keywords: keywords, limit: session.summary == nil ? 1_200 : 2_000)
            if !excerpt.isEmpty { lines.append("Transcript excerpts:\n" + excerpt) }
        }
        return lines.joined(separator: "\n")
    }

    /// Lines that mention a keyword, with the line before and after; the start of the meeting
    /// when nothing matches.
    @MainActor
    private static func transcriptExcerpt(_ session: MeetingSession, keywords: Set<String>, limit: Int) -> String {
        let segments = session.segments.sorted { $0.timestamp < $1.timestamp }
        guard !segments.isEmpty else { return "" }
        var picked = IndexSet()
        for (index, segment) in segments.enumerated() where !keywords.isDisjoint(with: words(in: segment.text)) {
            picked.insert(integersIn: max(0, index - 1)...min(segments.count - 1, index + 1))
        }
        if picked.isEmpty { picked.insert(integersIn: 0..<min(6, segments.count)) }
        var text = ""
        var last: Int?
        for index in picked {
            if let last, index > last + 1 { text += "…\n" }
            let line = "[\(session.speakerName(of: segments[index]))] \(segments[index].text)\n"
            guard text.count + line.count <= limit else { break }
            text += line
            last = index
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func score(_ session: MeetingSession, keywords: Set<String>) -> Int {
        guard !keywords.isEmpty else { return 0 }
        var score = 5 * keywords.intersection(words(in: session.title ?? "")).count
        if let summary = session.summary {
            let summaryText = ([summary.summaryText] + summary.keyPoints + summary.decisionList + summary.openQuestionList + summary.actionItems.map(\.text)).joined(separator: " ")
            score += 3 * keywords.intersection(words(in: summaryText)).count
        }
        score += 2 * keywords.intersection(Set(session.attendees.flatMap { words(in: $0) })).count
        var transcriptHits = 0
        for segment in session.segments where transcriptHits < 20 {
            transcriptHits += keywords.intersection(words(in: segment.text)).count
        }
        return score + transcriptHits
    }

    static func keywords(in question: String) -> Set<String> {
        words(in: question).subtracting(stopWords)
    }

    private static func words(in text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 3 })
    }

    private static let stopWords: Set<String> = [
        "the", "and", "for", "are", "but", "not", "you", "all", "any", "can", "had", "her", "was", "one", "our",
        "out", "has", "have", "him", "his", "how", "its", "may", "new", "now", "old", "see", "two", "who", "did",
        "does", "what", "when", "where", "which", "why", "with", "about", "from", "that", "this", "they", "them",
        "their", "there", "these", "those", "were", "will", "would", "could", "should", "been", "into", "than",
        "then", "also", "just", "over", "some", "such", "only", "very", "said", "say", "says", "tell", "meeting",
        "meetings", "last", "week", "talk", "talked", "discuss", "discussed", "anyone", "someone", "mentioned",
    ]
}

/// A question asked from search mode about all meetings, and its answer.
@MainActor
@Observable
final class LibraryQuestionController {
    private(set) var question: String?
    private(set) var answer = ""
    private(set) var isAnswering = false
    private(set) var errorMessage: String?
    private(set) var sourceIDs: [UUID] = []

    @ObservationIgnored private let aiService = AIService()
    @ObservationIgnored private var task: Task<Void, Never>?

    func ask(_ text: String, sessions: [MeetingSession]) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        task?.cancel()
        question = trimmed
        answer = ""
        errorMessage = nil
        isAnswering = true
        // Apple Intelligence reads about 12,000 characters; the command-line tools much more.
        let budget = aiService.provider.cliAgent == nil ? 11_000 : 80_000
        let context = LibraryContextBuilder.build(question: trimmed, sessions: sessions, budget: budget)
        sourceIDs = context.sources.map(\.id)
        task = Task {
            defer { isAnswering = false }
            do {
                let result = try await aiService.answerQuestion(
                    transcript: context.text,
                    question: trimmed + "\n\n(This question is about all of my meetings. When the answer comes from a meeting, name it by its title and date.)",
                    onPartialAnswer: { [weak self] partial in self?.answer = partial }
                )
                guard !Task.isCancelled else { return }
                answer = result
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    func clear() {
        task?.cancel()
        task = nil
        question = nil
        answer = ""
        errorMessage = nil
        isAnswering = false
        sourceIDs = []
    }
}
