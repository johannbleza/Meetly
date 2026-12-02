import AVFoundation
import Foundation
import Speech

/// Transcribes a whole recording at once, for re-transcribing a meeting's saved audio or
/// importing a file. Unlike live transcription there's no hurry: utterances can be long, and
/// each line's start and end are known exactly from the audio.
nonisolated enum FileTranscriber {
    struct Line: Sendable {
        let text: String
        /// Seconds from the start of the file.
        let start: TimeInterval
        let end: TimeInterval
    }

    /// Which engine and language to transcribe with.
    struct Options: Sendable {
        /// Nil uses Apple Speech.
        var whisperModel: WhisperModel?
        var language: String
    }

    enum FileTranscriberError: LocalizedError {
        case noAudio

        var errorDescription: String? {
            switch self {
            case .noAudio: "This file has no audio to transcribe."
            }
        }
    }

    private static let sampleRate = 16_000.0

    // MARK: Whisper

    /// Transcribes with an already loaded Whisper model. `progress` gets 0…1.
    static func transcribe(
        _ url: URL,
        runtime: WhisperRuntime,
        progress: @Sendable (Double) async -> Void
    ) async throws -> [Line] {
        let samples = try await readSamples(url)
        let regions = speechRegions(in: samples)
        var lines: [Line] = []
        for (index, region) in regions.enumerated() {
            try Task.checkCancellation()
            let text = try await runtime.transcribeOffline(Array(samples[region]))
            if !text.isEmpty {
                lines.append(Line(
                    text: text,
                    start: Double(region.lowerBound) / sampleRate,
                    end: Double(region.upperBound) / sampleRate
                ))
            }
            await progress(Double(index + 1) / Double(regions.count))
        }
        return lines
    }

    /// 16 kHz mono samples of a file's audio, from any audio or video file AVFoundation reads.
    static func readSamples(_ url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw FileTranscriberError.noAudio }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? FileTranscriberError.noAudio }

        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var chunk = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
            chunk.withUnsafeMutableBytes { bytes in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: bytes.baseAddress!)
            }
            samples.append(contentsOf: chunk)
        }
        if reader.status == .failed { throw reader.error ?? FileTranscriberError.noAudio }
        return samples
    }

    /// Where people are talking: spans of speech separated by at least 0.7 s of quiet, each at
    /// most 25 s (Whisper's window is 30 s), cut at the quietest moment near the limit.
    static func speechRegions(in samples: [Float]) -> [Range<Int>] {
        let frame = Int(sampleRate * 0.03)
        guard samples.count >= frame else { return [] }
        let frameCount = samples.count / frame
        var energy = [Float](repeating: 0, count: frameCount)
        for index in 0..<frameCount {
            var sum: Float = 0
            for sample in samples[(index * frame)..<((index + 1) * frame)] { sum += sample * sample }
            energy[index] = (sum / Float(frame)).squareRoot()
        }

        // A quiet recording's speech can sit under the live threshold; take the louder of the
        // two so a noisy one doesn't read as one long utterance.
        let sorted = energy.sorted()
        let noiseFloor = sorted[sorted.count / 10]
        let threshold = max(0.004, min(0.008, noiseFloor * 4))
        let endSilence = Int(0.7 / 0.03), preRoll = Int(0.3 / 0.03), postRoll = Int(0.2 / 0.03)
        let maxFrames = Int(25 / 0.03), minSpeech = Int(0.25 / 0.03)

        var regions: [Range<Int>] = []
        var start: Int?
        var lastSpeech = 0
        var speechFrames = 0

        func close(at end: Int) {
            guard let regionStart = start else { return }
            if speechFrames >= minSpeech {
                regions.append(max(0, regionStart - preRoll)..<min(frameCount, end + postRoll))
            }
            start = nil
            speechFrames = 0
        }

        for index in 0..<frameCount {
            let isSpeech = energy[index] >= threshold
            if isSpeech {
                if start == nil { start = index }
                lastSpeech = index
                speechFrames += 1
            }
            guard let regionStart = start else { continue }
            if !isSpeech, index - lastSpeech >= endSilence {
                close(at: lastSpeech + 1)
            } else if index - regionStart >= maxFrames {
                // Cut at the quietest frame in the last 3 s before the limit.
                let window = (index - Int(3 / 0.03))...index
                let cut = window.min { energy[$0] < energy[$1] } ?? index
                let saved = speechFrames
                close(at: cut)
                if saved >= minSpeech { start = cut; speechFrames = 1; lastSpeech = index }
            }
        }
        close(at: lastSpeech + 1)

        return regions.map { ($0.lowerBound * frame)..<min(samples.count, $0.upperBound * frame) }
    }

    // MARK: Apple Speech

    /// Transcribes with Apple Speech, which reads the file itself and times each result.
    static func transcribeWithAppleSpeech(
        _ url: URL,
        language: String,
        progress: @Sendable (Double) async -> Void
    ) async throws -> [Line] {
        let locale = try await AppleSpeechChannel.resolveLocale(preferred: TranscriptionLanguage.locale(for: language))
        try await AppleSpeechChannel.prepareAssets(for: locale)
        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.audioTimeRange]
        )
        let file = try AVAudioFile(forReading: url)
        let duration = Double(file.length) / file.processingFormat.sampleRate
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        async let collected: [Line] = {
            var lines: [Line] = []
            for try await result in transcriber.results where result.isFinal {
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let start = result.range.start.seconds
                let end = (result.range.start + result.range.duration).seconds
                lines.append(Line(text: text, start: start.isFinite ? start : 0, end: end.isFinite ? end : start))
                if duration > 0 { await progress(min(1, end / duration)) }
            }
            return lines
        }()

        if let last = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await collected
    }
}
