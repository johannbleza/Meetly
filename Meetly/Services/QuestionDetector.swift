import Foundation

/// Spots a question in what the other side just said, so the overlay can offer to answer it
/// without the user typing it. A plain heuristic: Whisper punctuates, so a "?" is the main
/// signal; Apple Speech may not, so a sentence opening like a question counts too.
///
/// What it returns is words someone else spoke: show it, never put it in an instruction.
enum QuestionDetector {
    /// The question in a turn of speech: its last sentence that reads as one, or nil.
    static func question(in text: String) -> String? {
        let sentences = splitSentences(text)
        for sentence in sentences.reversed() {
            let words = sentence.split(whereSeparator: \.isWhitespace)
            guard words.count >= minimumWords else { continue }
            // A sentence that ends in "." or "!" was punctuated as a statement: trust that.
            let unpunctuated = !(sentence.hasSuffix(".") || sentence.hasSuffix("!"))
            if sentence.hasSuffix("?") || (unpunctuated && opensLikeQuestion(words)) {
                return sentence
            }
        }
        return nil
    }

    /// Fewer words is usually "Right?", "You know?", "Okay?", which aren't asking anything.
    private static let minimumWords = 3

    private static func splitSentences(_ text: String) -> [String] {
        var sentences: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if character == "?" || character == "." || character == "!" {
                append(current, to: &sentences)
                current = ""
            }
        }
        append(current, to: &sentences)
        return sentences
    }

    private static func append(_ sentence: String, to sentences: inout [String]) {
        let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { sentences.append(trimmed) }
    }

    /// Only unpunctuated text gets here as a question if it opens like one, and only for openings
    /// that are rarely anything else ("so what we did was…" starts with "so", not "what").
    private static func opensLikeQuestion(_ words: [Substring]) -> Bool {
        let first = normalized(words[0])
        let second = words.count > 1 ? normalized(words[1]) : ""
        if wordOpenings.contains(first) { return true }
        return auxiliaries.contains(first) && subjects.contains(second)
    }

    private static func normalized(_ word: Substring) -> String {
        word.lowercased().trimmingCharacters(in: .punctuationCharacters)
    }

    private static let wordOpenings: Set<String> = [
        "what", "what's", "whats", "how", "how's", "why", "when", "where", "which", "who", "whose",
    ]
    /// "Can you…", "Do we…", "Is it…": a helper verb followed by who it's about.
    private static let auxiliaries: Set<String> = [
        "can", "could", "would", "will", "do", "does", "did", "is", "are", "was", "were",
        "should", "have", "has", "any",
    ]
    private static let subjects: Set<String> = [
        "you", "we", "i", "it", "that", "this", "there", "they", "he", "she", "your", "the", "anyone",
        "thoughts", "questions",
    ]
}
