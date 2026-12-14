import AVFoundation
import Foundation
import MeetlyWebRTCAEC

/// Owned by AudioSourceRouter and accessed under its lock from both capture threads.
nonisolated final class SpeakerEchoCanceller {
    private struct Format: Equatable {
        let rate: Int32
        let channels: Int32

        init?(_ buffer: AVAudioPCMBuffer) {
            guard buffer.format.commonFormat == .pcmFormatFloat32,
                  buffer.format.sampleRate <= 48_000,
                  let rate = Int32(exactly: buffer.format.sampleRate),
                  let channels = Int32(exactly: buffer.format.channelCount),
                  meetly_aec_supports_format(rate, channels) else { return nil }
            self.rate = rate
            self.channels = channels
        }
    }

    private static let streamGap: TimeInterval = 0.35
    private var engine: OpaquePointer?
    private var micFormat: Format?
    private var renderFormat: Format?
    private var lastMic: TimeInterval?
    private var lastRender: TimeInterval?
    private var hasReference = false

    deinit {
        if let engine { meetly_aec_destroy(engine) }
    }

    func feedRender(_ buffer: AVAudioPCMBuffer) {
        let now = ProcessInfo.processInfo.systemUptime
        let format = Format(buffer)
        if renderFormat != format || isStale(lastRender, at: now) {
            discardEngine()
            renderFormat = format
        }
        lastRender = now
        guard let engine, let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        if meetly_aec_feed_render(engine, channels, Int32(buffer.stride), Int32(buffer.frameLength)) {
            hasReference = true
        } else {
            discardEngine()
        }
    }

    var hasRecentReference: Bool {
        renderFormat != nil && !isStale(lastRender, at: ProcessInfo.processInfo.systemUptime)
    }

    func cleanMic(_ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        let now = ProcessInfo.processInfo.systemUptime
        let format = Format(input)
        if micFormat != format || isStale(lastMic, at: now) || isStale(lastRender, at: now) {
            discardEngine()
            micFormat = format
        }
        lastMic = now
        guard let format, let renderFormat, !isStale(lastRender, at: now),
              let source = input.floatChannelData, input.frameLength > 0 else { return input }

        if engine == nil {
            engine = meetly_aec_create(format.rate, format.channels, renderFormat.rate, renderFormat.channels)
        }
        guard let engine, hasReference,
              let output = AVAudioPCMBuffer(pcmFormat: input.format, frameCapacity: input.frameLength),
              let target = output.floatChannelData else { return input }

        output.frameLength = input.frameLength
        guard meetly_aec_process_mic(engine, source, target, Int32(input.stride), Int32(input.frameLength)) else {
            discardEngine()
            return input
        }
        return output
    }

    private func isStale(_ lastFrame: TimeInterval?, at now: TimeInterval) -> Bool {
        guard let lastFrame else { return true }
        return now - lastFrame > Self.streamGap
    }

    private func discardEngine() {
        if let engine { meetly_aec_destroy(engine) }
        engine = nil
        hasReference = false
    }
}
