import Foundation

struct ActionItemsOutput: Codable {
    let actionItems: [ActionItemOutput]
}

/// One action item from the AI: the task, and who owns it and when it's due when the meeting
/// said so. Older answers (and models that ignore the format) give plain strings; both decode.
struct ActionItemOutput: Codable, Equatable {
    let task: String
    let owner: String?
    /// "YYYY-MM-DD".
    let due: String?

    /// The format the command-line tools are asked for. Apple Intelligence is asked for plain
    /// strings: its on-device model guessed owners and dates that weren't said.
    static let promptSpec = """
    actionItems (array of objects with "task"; "owner", the person who took it on, only if the \
    transcript says who; "due", a YYYY-MM-DD date, only if a deadline is said, worked out from the \
    meeting date)
    """

    init(task: String, owner: String? = nil, due: String? = nil) {
        self.task = task
        self.owner = owner
        self.due = due
    }

    private enum CodingKeys: String, CodingKey { case task, text, owner, due }

    init(from decoder: Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            self.init(task: text)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let task = try container.decodeIfPresent(String.self, forKey: .task)
            ?? container.decode(String.self, forKey: .text)
        self.init(
            task: task,
            owner: try? container.decodeIfPresent(String.self, forKey: .owner),
            due: try? container.decodeIfPresent(String.self, forKey: .due)
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(task, forKey: .task)
        try container.encodeIfPresent(owner, forKey: .owner)
        try container.encodeIfPresent(due, forKey: .due)
    }

    /// The due date as a day in this Mac's time zone, if it parses.
    var dueDate: Date? {
        guard let due else { return nil }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: due.trimmingCharacters(in: .whitespaces))
    }

    var cleanOwner: String? {
        guard let owner = owner?.trimmingCharacters(in: .whitespacesAndNewlines), !owner.isEmpty,
              !["none", "null", "unknown", "n/a"].contains(owner.lowercased()) else { return nil }
        return owner
    }
}
