import AVFoundation
import Foundation
import OSLog

/// Saves a meeting's audio next to its transcript: one AAC file per source (mic, meeting audio)
/// per recording stretch, in `MeetingAudioLibrary.folder(for:)`.
///
/// `write` is called on capture threads with the same buffers transcription gets. It copies the
/// buffer and encodes it on its own serial queue, so it never blocks a capture thread and never
/// touches the MainActor. Gaps (a muted mic, a stream that stalls) are filled with silence, so a
/// file's position always matches the wall clock since it started.
nonisolated final class MeetingAudioRecorder: @unchecked Sendable {
    enum Source: String, CaseIterable {
        case mic
        case system
    }

    private struct Track {
        let file: AVAudioFile
        let startedAt: Date
        var framesWritten: AVAudioFramePosition
    }

    /// Gaps shorter than this are buffer jitter, not silence.
    private static let gapTolerance: TimeInterval = 0.25

    private let queue = DispatchQueue(label: "johann.Meetly.audio-recorder", qos: .utility)
    private let lock = NSLock()
    private var folder: URL?
    private var runStartedAt: Date?
    // Only touched on `queue`.
    private var tracks: [Source: Track] = [:]
    private let logger = Logger(subsystem: "johann.Meetly", category: "AudioRecorder")

    /// Starts a recording stretch for a meeting. Pausing or stopping ends it with `finishRun()`.
    func beginRun(sessionID: UUID) {
        let folder = MeetingAudioLibrary.folder(for: sessionID)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        lock.withLock {
            self.folder = folder
            self.runStartedAt = Date()
        }
    }

    /// Safe to call from capture threads.
    func write(_ buffer: AVAudioPCMBuffer, from source: Source) {
        let arrivedAt = Date()
        guard let (folder, runStartedAt) = lock.withLock({ () -> (URL, Date)? in
            guard let folder, let runStartedAt else { return nil }
            return (folder, runStartedAt)
        }), let copy = Self.copy(buffer) else { return }

        queue.async { [self] in
            append(copy, from: source, arrivedAt: arrivedAt, folder: folder, runStartedAt: runStartedAt)
        }
    }

    /// Closes the current stretch's files. Returns once everything written so far is on disk.
    func finishRun() async {
        lock.withLock {
            folder = nil
            runStartedAt = nil
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                // Releasing the AVAudioFile finishes and closes it.
                tracks.removeAll()
                continuation.resume()
            }
        }
    }

    // MARK: Encoding (on `queue`)

    private func append(_ buffer: AVAudioPCMBuffer, from source: Source, arrivedAt: Date, folder: URL, runStartedAt: Date) {
        let format = buffer.format
        // The buffer ends as it arrives.
        let bufferStart = arrivedAt.addingTimeInterval(-Double(buffer.frameLength) / format.sampleRate)

        if tracks[source] == nil || tracks[source]?.file.processingFormat != format {
            tracks[source] = nil
            guard let track = makeTrack(for: source, format: format, startedAt: bufferStart, folder: folder, runStartedAt: runStartedAt) else { return }
            tracks[source] = track
        }
        guard var track = tracks[source] else { return }

        do {
            let expected = AVAudioFramePosition(bufferStart.timeIntervalSince(track.startedAt) * format.sampleRate)
            let gap = expected - track.framesWritten
            if Double(gap) / format.sampleRate > Self.gapTolerance {
                try writeSilence(frames: gap, to: track.file)
                track.framesWritten += gap
            }
            try track.file.write(from: buffer)
            track.framesWritten += AVAudioFramePosition(buffer.frameLength)
            tracks[source] = track
        } catch {
            logger.error("Could not write \(source.rawValue, privacy: .public) audio: \(error.localizedDescription, privacy: .public)")
            tracks[source] = nil
        }
    }

    private func makeTrack(for source: Source, format: AVAudioFormat, startedAt: Date, folder: URL, runStartedAt: Date) -> Track? {
        let name = MeetingAudioLibrary.fileName(source: source, runStartedAt: runStartedAt, fileStartedAt: startedAt)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: min(format.channelCount, 2),
            AVEncoderBitRatePerChannelKey: 48_000,
        ]
        do {
            let file = try AVAudioFile(
                forWriting: folder.appending(path: name),
                settings: settings,
                commonFormat: format.commonFormat,
                interleaved: format.isInterleaved
            )
            return Track(file: file, startedAt: startedAt, framesWritten: 0)
        } catch {
            logger.error("Could not create \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func writeSilence(frames: AVAudioFramePosition, to file: AVAudioFile) throws {
        var remaining = frames
        let chunk = AVAudioFrameCount(file.processingFormat.sampleRate)
        while remaining > 0 {
            let count = AVAudioFrameCount(min(Int64(chunk), remaining))
            guard let silence = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else { return }
            silence.frameLength = count
            // New buffers are zero-filled.
            try file.write(from: silence)
            remaining -= AVAudioFramePosition(count)
        }
    }

    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let target = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (from, to) in zip(source, target) {
            guard let fromData = from.mData, let toData = to.mData else { continue }
            memcpy(toData, fromData, Int(min(from.mDataByteSize, to.mDataByteSize)))
        }
        return copy
    }
}
