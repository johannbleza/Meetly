import AVFoundation
import Foundation
import OSLog

@MainActor
final class MicrophoneCapture {
    private static let logger = Logger(subsystem: "johann.Meetly", category: "MicrophoneCapture")

    private var engine = AVAudioEngine()
    private var isRunning = false

    /// Read from the audio tap thread; write from the main actor only.
    nonisolated(unsafe) private(set) var isMuted = false

    /// Invoked on the audio tap thread — keep handlers off the main actor.
    nonisolated(unsafe) var onBuffer: ((AVAudioPCMBuffer) -> Void)?

    func setMuted(_ muted: Bool) {
        isMuted = muted
    }

    func start() throws {
        guard !isRunning else { return }

        // Voice processing can only be switched while the engine is stopped, and a fresh
        // engine picks up a changed setting or input device cleanly.
        engine = AVAudioEngine()
        let inputNode = engine.inputNode
        if AppSettings.echoCancellation {
            enableEchoCancellation(on: inputNode)
        }

        let format = inputNode.outputFormat(forBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self, !self.isMuted else { return }
            guard let mono = Self.firstChannel(of: buffer) else { return }
            self.onBuffer?(mono)
        }

        engine.prepare()
        try engine.start()
        isRunning = true
    }

    func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
    }

    /// Apple's voice processing (the echo canceller FaceTime uses) removes what the Mac plays
    /// through its speakers from the mic, so the call doesn't come back in as an echo.
    private func enableEchoCancellation(on inputNode: AVAudioInputNode) {
        do {
            try inputNode.setVoiceProcessingEnabled(true)
        } catch {
            // Recording still works without it, just with the raw mic.
            Self.logger.error("Echo cancellation unavailable: \(error.localizedDescription, privacy: .public)")
            return
        }
        // Voice processing turns other apps down by default, which would be the call itself.
        inputNode.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
            enableAdvancedDucking: false,
            duckingLevel: .min
        )
    }

    /// Voice processing can report several input channels; the processed voice is the first.
    /// Everything downstream (transcription, saved audio) takes one channel.
    nonisolated private static func firstChannel(of buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let format = buffer.format
        guard format.channelCount > 1 else { return buffer }
        guard format.commonFormat == .pcmFormatFloat32,
              let source = buffer.floatChannelData,
              let monoFormat = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: format.sampleRate,
                  channels: 1,
                  interleaved: false
              ),
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength) else {
            return buffer
        }
        mono.frameLength = buffer.frameLength
        if format.isInterleaved {
            let stride = Int(format.channelCount)
            let samples = source[0]
            for frame in 0..<Int(buffer.frameLength) {
                mono.floatChannelData![0][frame] = samples[frame * stride]
            }
        } else {
            mono.floatChannelData![0].update(from: source[0], count: Int(buffer.frameLength))
        }
        return mono
    }
}
