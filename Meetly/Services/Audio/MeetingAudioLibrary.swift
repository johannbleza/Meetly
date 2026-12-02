import AVFoundation
import Foundation

/// Where saved meeting audio lives and how its files are named:
/// `Audio/<meeting id>/<stretch start ms>-<source>-<file start ms>.m4a`. A stretch is one
/// recording between a start (or resume) and a pause (or stop); each source's file in it can
/// start a little later than the stretch, such as meeting audio turned on mid-call.
nonisolated enum MeetingAudioLibrary {
    struct AudioFile: Equatable {
        let url: URL
        let source: MeetingAudioRecorder.Source
        let runStartedAt: Date
        let startedAt: Date
    }

    static func folder(for sessionID: UUID) -> URL {
        AppStoragePaths.meetingAudio.appending(path: sessionID.uuidString, directoryHint: .isDirectory)
    }

    static func fileName(source: MeetingAudioRecorder.Source, runStartedAt: Date, fileStartedAt: Date) -> String {
        "\(milliseconds(runStartedAt))-\(source.rawValue)-\(milliseconds(fileStartedAt)).m4a"
    }

    static func files(for sessionID: UUID) -> [AudioFile] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder(for: sessionID), includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap(parse).sorted { ($0.runStartedAt, $0.startedAt) < ($1.runStartedAt, $1.startedAt) }
    }

    static func hasAudio(for sessionID: UUID) -> Bool {
        !files(for: sessionID).isEmpty
    }

    static func delete(for sessionID: UUID) {
        try? FileManager.default.removeItem(at: folder(for: sessionID))
    }

    /// Removes the stretches recorded at or after `date`, such as a continued recording that
    /// added nothing to the meeting.
    static func deleteRuns(for sessionID: UUID, since date: Date) {
        for file in files(for: sessionID) where file.runStartedAt >= date.addingTimeInterval(-0.001) {
            try? FileManager.default.removeItem(at: file.url)
        }
    }

    static func deleteAll() {
        try? FileManager.default.removeItem(at: AppStoragePaths.meetingAudio)
    }

    /// Deletes audio whose meeting is gone (deleted while the app was quit, or by an older version).
    static func removeOrphans(keeping sessionIDs: Set<UUID>) {
        let folders = (try? FileManager.default.contentsOfDirectory(at: AppStoragePaths.meetingAudio, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            guard let id = UUID(uuidString: folder.lastPathComponent), !sessionIDs.contains(id) else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// Bytes used by all saved audio.
    static func totalSize() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: AppStoragePaths.meetingAudio, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    private static func parse(_ url: URL) -> AudioFile? {
        guard url.pathExtension == "m4a" else { return nil }
        let parts = url.deletingPathExtension().lastPathComponent.split(separator: "-")
        guard parts.count == 3,
              let run = Double(parts[0]),
              let source = MeetingAudioRecorder.Source(rawValue: String(parts[1])),
              let start = Double(parts[2]) else { return nil }
        return AudioFile(
            url: url,
            source: source,
            runStartedAt: Date(timeIntervalSince1970: run / 1000),
            startedAt: Date(timeIntervalSince1970: start / 1000)
        )
    }

    private static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }
}

/// A meeting's recordings laid end to end: each stretch follows the last, with mic and meeting
/// audio mixed, and the time between stretches (pauses, continuing later) left out.
nonisolated struct MeetingAudioTimeline: Sendable {
    struct Run: Sendable {
        let startedAt: Date
        let duration: TimeInterval
        /// Where this stretch starts on the timeline.
        let offset: TimeInterval
    }

    let runs: [Run]
    let composition: AVComposition?

    var duration: TimeInterval { runs.last.map { $0.offset + $0.duration } ?? 0 }

    /// Builds the timeline from the meeting's files, reading each one's length.
    static func load(sessionID: UUID) async -> MeetingAudioTimeline {
        let files = MeetingAudioLibrary.files(for: sessionID)
        guard !files.isEmpty else { return MeetingAudioTimeline(runs: [], composition: nil) }

        let composition = AVMutableComposition()
        var tracks: [MeetingAudioRecorder.Source: AVMutableCompositionTrack] = [:]
        var runs: [Run] = []
        var offset: TimeInterval = 0

        let byRun = Dictionary(grouping: files, by: \.runStartedAt)
        for runStart in byRun.keys.sorted() {
            var runDuration: TimeInterval = 0
            for file in byRun[runStart] ?? [] {
                let asset = AVURLAsset(url: file.url)
                guard let assetTrack = try? await asset.loadTracks(withMediaType: .audio).first,
                      let length = try? await asset.load(.duration), length.seconds > 0 else { continue }
                let lead = max(0, file.startedAt.timeIntervalSince(runStart))
                let track = tracks[file.source] ?? composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                tracks[file.source] = track
                try? track?.insertTimeRange(
                    CMTimeRange(start: .zero, duration: length),
                    of: assetTrack,
                    at: CMTime(seconds: offset + lead, preferredTimescale: 600)
                )
                runDuration = max(runDuration, lead + length.seconds)
            }
            guard runDuration > 0 else { continue }
            runs.append(Run(startedAt: runStart, duration: runDuration, offset: offset))
            offset += runDuration
        }
        return MeetingAudioTimeline(runs: runs, composition: runs.isEmpty ? nil : composition)
    }

    /// Where something said at `date` is on the timeline, if it was recorded.
    func time(for date: Date) -> TimeInterval? {
        // Lines can be stamped a moment before their stretch's first buffer.
        let tolerance: TimeInterval = 2
        guard let run = runs.last(where: { $0.startedAt.addingTimeInterval(-tolerance) <= date }),
              date.timeIntervalSince(run.startedAt) <= run.duration + tolerance else { return nil }
        return min(max(0, run.offset + date.timeIntervalSince(run.startedAt)), duration)
    }

    /// The wall-clock moment playing at `time`.
    func date(at time: TimeInterval) -> Date? {
        guard let run = runs.last(where: { $0.offset <= time }) else { return nil }
        return run.startedAt.addingTimeInterval(time - run.offset)
    }
}
