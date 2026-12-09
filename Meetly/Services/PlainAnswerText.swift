import Foundation

/// Turns Markdown in an AI answer into the plain text the answer views show. Every prompt asks
/// for plain text, but Apple Intelligence's on-device model writes `**Headings**` and `- ` lists
/// anyway, which the overlay and the meeting page showed as literal asterisks and dashes.
/// Idempotent, so it's safe on text that was already cleaned or was plain to begin with.
enum PlainAnswerText {
    static func clean(_ text: String) -> String {
        guard text.contains(where: { "*#`_[-+".contains($0) }) else { return text }
        var lines: [String] = []
        for rawLine in text.components(separatedBy: "\n") {
            var line = rawLine
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // Horizontal rules.
            if trimmed.count >= 3, Set(trimmed).count == 1, "-*_".contains(trimmed.first!) {
                continue
            }
            line = replace(line, #"^(\s*)#{1,6}\s+"#, with: "$1")
            line = replace(line, #"^(\s*)[-*+]\s+"#, with: "$1• ")
            lines.append(inline(line))
        }
        return lines.joined(separator: "\n")
    }

    private static func inline(_ line: String) -> String {
        var line = line
        line = replace(line, #"\*\*(?=\S)(.+?)(?<=\S)\*\*"#, with: "$1")
        line = replace(line, #"(?<![\w_])__(?=\S)(.+?)(?<=\S)__(?![\w_])"#, with: "$1")
        line = replace(line, #"(?<![\w*])\*(?=\S)([^*\n]+?)(?<=\S)\*(?![\w*])"#, with: "$1")
        line = replace(line, #"`([^`\n]+)`"#, with: "$1")
        line = replace(line, #"\[([^\]\n]+)\]\((https?://[^)\s]+)\)"#, with: "$1 ($2)")
        return line
    }

    private static func replace(_ text: String, _ pattern: String, with template: String) -> String {
        text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
    }
}
