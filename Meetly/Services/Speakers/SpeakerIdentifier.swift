import Foundation
import SpeakerKit
import SwiftData

/// Tells the people on the other end of a call apart, on this Mac, from a meeting's saved
/// meeting audio (SpeakerKit's pyannote models). "You" is already known from the mic, so only
/// meeting-audio lines (`.other`) get a `speakerTag`.
///
/// All of a meeting's meeting-audio files are diarized in one pass, laid end to end, so a
/// speaker keeps one number across pauses and continued recordings. A transcript line takes the
/// speaker heard most between its start and the next meeting-audio line's start (capped), so a
/// bubble that merged two remote voices goes to whoever spoke most of it.
nonisolated enum SpeakerIdentifier {
    struct Turn: Sendable {
        let start: Date
        let end: Date
        let speaker: Int
    }

    enum Failure: LocalizedError {
        case notInstalled
        case noMeetingAudio

        var errorDescription: String? {
            switch self {
            case .notInstalled: "Install speaker identification in Settings ▸ Transcription first."
            case .noMeetingAudio: "This meeting has no saved meeting audio to tell speakers apart from."
            }
        }
    }

    /// Who spoke when in a meeting's saved meeting audio. Never downloads.
    static func turns(sessionID: UUID, progress: @escaping @Sendable (Double) async -> Void) async throws -> [Turn] {
        guard let folder = SpeakerModelStore.installedFolder else { throw Failure.notInstalled }
        let files = MeetingAudioLibrary.files(for: sessionID).filter { $0.source == .system }
        guard !files.isEmpty else { throw Failure.noMeetingAudio }

        var samples: [Float] = []
        var offsets: [(sampleOffset: Int, start: Date)] = []
        for (index, file) in files.enumerated() {
            let fileSamples = try await FileTranscriber.readSamples(file.url)
            offsets.append((samples.count, file.startedAt))
            samples.append(contentsOf: fileSamples)
            await progress(0.2 * Double(index + 1) / Double(files.count))
        }

        let kit = try await SpeakerKit(PyannoteConfig(modelFolder: folder.path, download: false, load: true, verbose: false))
        defer { Task { await kit.unloadModels() } }
        let result = try await kit.diarize(audioArray: samples) { p in
            let fraction = p.fractionCompleted
            Task { await progress(0.2 + 0.8 * fraction) }
        }

        let rate = Double(FileTranscriber.sampleRate)
        return result.segments.compactMap { segment -> Turn? in
            guard let speaker = segment.speaker.speakerId else { return nil }
            let startSample = Int(Double(segment.startTime) * rate)
            // The file this turn starts in sets its wall-clock time.
            guard let file = offsets.last(where: { $0.sampleOffset <= startSample }) else { return nil }
            let fileOffset = Double(file.sampleOffset) / rate
            return Turn(
                start: file.start.addingTimeInterval(Double(segment.startTime) - fileOffset),
                end: file.start.addingTimeInterval(Double(segment.endTime) - fileOffset),
                speaker: speaker
            )
        }
    }

    /// Gives each meeting-audio line the speaker heard most over it. Speakers are numbered from 1
    /// in the order they first speak. Returns how many remote speakers there were.
    @MainActor
    @discardableResult
    static func apply(_ turns: [Turn], to session: MeetingSession) -> Int {
        let lines = session.segments
            .filter { $0.speaker == .other }
            .sorted { $0.startTime < $1.startTime }
        var tags: [TranscriptSegment: Int] = [:]
        for (index, line) in lines.enumerated() {
            let start = line.startTime
            let next = index + 1 < lines.count ? lines[index + 1].startTime : .distantFuture
            let end = min(next, max(line.timestamp, start.addingTimeInterval(1)), start.addingTimeInterval(30))
            var overlap: [Int: TimeInterval] = [:]
            for turn in turns {
                let seconds = min(end, turn.end).timeIntervalSince(max(start, turn.start))
                if seconds > 0 { overlap[turn.speaker, default: 0] += seconds }
            }
            if let best = overlap.max(by: { $0.value < $1.value })?.key {
                tags[line] = best
            }
        }
        // Number speakers 1, 2, … by first appearance rather than SpeakerKit's cluster ids.
        var numbering: [Int: Int] = [:]
        for line in lines {
            guard let cluster = tags[line] else { continue }
            if numbering[cluster] == nil { numbering[cluster] = numbering.count + 1 }
        }
        // One voice is just "Other": numbering it would add nothing.
        let isSingle = numbering.count < 2
        for line in lines {
            line.speakerTag = isSingle ? nil : tags[line].flatMap { numbering[$0] }
        }
        session.speakersIdentifiedAt = .now
        try? session.modelContext?.save()
        return numbering.count
    }
}
