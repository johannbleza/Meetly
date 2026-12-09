import AVFoundation
import Foundation
import Speech

/// Transcribes a whole recording at once, for re-transcribing a meeting's saved audio or
/// importing a file. Unlike live transcription there's no hurry: each line's start and end are
/// known exactly from the audio.
nonisolated enum FileTranscriber {
    struct Line: Sendable {
        let text: String
        /// Seconds from the start of the file.
        let start: TimeInterval
        let end: TimeInterval
    }

    enum FileTranscriberError: LocalizedError {
        case noAudio

        var errorDescription: String? {
            switch self {
            case .noAudio: "This file has no audio to transcribe."
            }
        }
    }

    /// Transcribes with Apple Speech, which reads the file itself and times each result.
    /// `progress` gets 0…1.
    static func transcribe(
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
