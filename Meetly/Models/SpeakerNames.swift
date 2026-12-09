import Foundation
import SwiftData

/// Names for the people in a meeting. A line's speaker key is "me", "other", or "other-N" for
/// remote speaker N in meetings whose speakers earlier versions told apart (`speakerTag`). Unnamed, "me" is the name in
/// Settings ("You" if none), "other" is "Speaker" and "other-N" is "Speaker N".
extension TranscriptSegment {
    var speakerKey: String { SpeakerNames.key(speaker, tag: speakerTag) }
}

enum SpeakerNames {
    static func key(_ speaker: Speaker, tag: Int?) -> String {
        switch speaker {
        case .me: "me"
        case .other: tag.map { "other-\($0)" } ?? "other"
        }
    }

    /// The default name for a key, before the meeting names anyone.
    @MainActor
    static func defaultName(for key: String) -> String {
        if key == "me" {
            let name = AppSettings.myName.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "You" : name
        }
        if key.hasPrefix("other-"), let number = Int(key.dropFirst(6)) {
            return "Speaker \(number)"
        }
        return "Speaker"
    }
}

extension MeetingSession {
    var speakerNames: [String: String] {
        get {
            guard let data = speakerNamesJSON?.data(using: .utf8),
                  let names = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
            return names
        }
        set {
            let cleaned = newValue.filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
            speakerNamesJSON = cleaned.isEmpty ? nil : (try? JSONEncoder().encode(cleaned)).flatMap { String(data: $0, encoding: .utf8) }
        }
    }

    @MainActor
    func speakerName(for key: String) -> String {
        speakerNames[key] ?? SpeakerNames.defaultName(for: key)
    }

    @MainActor
    func speakerName(of segment: TranscriptSegment) -> String {
        speakerName(for: segment.speakerKey)
    }

    /// Names a speaker in this meeting; an empty name goes back to the default.
    func renameSpeaker(_ key: String, to name: String) {
        var names = speakerNames
        names[key] = name.trimmingCharacters(in: .whitespacesAndNewlines)
        speakerNames = names
        try? modelContext?.save()
    }

    /// The speaker keys in this meeting, in order of first appearance.
    var speakerKeys: [String] {
        var seen: [String] = []
        for segment in segments.sorted(by: { $0.startTime < $1.startTime }) where !seen.contains(segment.speakerKey) {
            seen.append(segment.speakerKey)
        }
        return seen
    }
}

/// The names live captions use in the overlay: the recording meeting's own names
/// (it can be renamed while it records), else the defaults. Lines aren't told apart by remote
/// speaker until after the meeting, so only "me" and "other" apply here.
@MainActor
@Observable
final class LiveSpeakerNames {
    static let shared = LiveSpeakerNames()
    weak var session: MeetingSession?

    func name(for key: String) -> String {
        session?.speakerName(for: key) ?? SpeakerNames.defaultName(for: key)
    }
}
