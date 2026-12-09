import Foundation
import SwiftData

enum Speaker: String, Codable, CaseIterable {
    case me = "me"
    case other = "other"

    var label: String {
        switch self {
        case .me: "You"
        case .other: "Speaker"
        }
    }

    init?(rawValue: String) {
        switch rawValue {
        case "me":
            self = .me
        case "other":
            self = .other
        default:
            // Legacy Person N tags from the reverted diarization experiment.
            if rawValue.hasPrefix("person-") {
                self = .other
            } else {
                return nil
            }
        }
    }
}

@Model
final class TranscriptSegment {
    var text: String
    var timestamp: Date
    var speakerRaw: String
    var isFinal: Bool
    /// When the speech started; `timestamp` is when its transcript arrived, seconds later.
    /// Optional so existing stores migrate (older lines only have `timestamp`).
    var spokenAt: Date?
    /// This line in `MeetingSession.translationLanguage`, if the transcript was translated.
    var translatedText: String?
    /// Which remote speaker said a meeting-audio line (1, 2, …), from earlier versions that told
    /// speakers apart. Nothing sets it now; old meetings keep their numbered speakers.
    var speakerTag: Int?
    var session: MeetingSession?

    /// When this line was said, as near as is known.
    var startTime: Date { spokenAt ?? timestamp }

    var speaker: Speaker {
        get { Speaker(rawValue: speakerRaw) ?? .other }
        set { speakerRaw = newValue.rawValue }
    }

    init(
        text: String,
        timestamp: Date = .now,
        speaker: Speaker,
        isFinal: Bool = true,
        session: MeetingSession? = nil
    ) {
        self.text = text
        self.timestamp = timestamp
        self.speakerRaw = speaker.rawValue
        self.isFinal = isFinal
        self.session = session
    }
}

struct LiveTranscriptSegment: Identifiable, Equatable {
    let id: UUID
    let text: String
    let timestamp: Date
    let speaker: Speaker
    let isFinal: Bool

    init(
        id: UUID = UUID(),
        text: String,
        timestamp: Date = .now,
        speaker: Speaker,
        isFinal: Bool
    ) {
        self.id = id
        self.text = text
        self.timestamp = timestamp
        self.speaker = speaker
        self.isFinal = isFinal
    }

    init(from segment: TranscriptSegment) {
        self.id = UUID()
        self.text = segment.text
        self.timestamp = segment.timestamp
        self.speaker = segment.speaker
        self.isFinal = segment.isFinal
    }
}
