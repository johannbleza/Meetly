import AVFoundation
import Foundation

nonisolated final class AudioSourceRouter: @unchecked Sendable {
    /// Matches the level `WhisperSegmenter` treats as speech.
    private static let systemSpeechThreshold: Float = 0.008
    /// Allow playback callbacks to arrive before cancelling their echo in the mic.
    private static let micLookahead: TimeInterval = 0.1

    private struct MicPacket {
        let buffer: AVAudioPCMBuffer
        let arrivedAt: Date

        var duration: TimeInterval {
            Double(buffer.frameLength) / buffer.format.sampleRate
        }
    }

    private let lock = NSLock()
    private var _isSystemAudioEnabled = false
    private var _lastSystemSpeechUptime: TimeInterval?
    private var echoCanceller = SpeakerEchoCanceller()
    private var pendingMic: [MicPacket] = []
    private var pendingMicDuration: TimeInterval = 0

    var isSystemAudioEnabled: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _isSystemAudioEnabled
        }
        set {
            lock.lock()
            _isSystemAudioEnabled = newValue
            lock.unlock()
        }
    }

    /// When meeting audio was last audible, on the `systemUptime` clock.
    /// Known immediately, while the transcript of that audio can lag by seconds.
    var lastSystemSpeechUptime: TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        return _isSystemAudioEnabled ? _lastSystemSpeechUptime : nil
    }

    /// Includes the capture arrival time, before echo processing delays delivery.
    var onMicBuffer: ((AVAudioPCMBuffer, Date) -> Void)?
    var onSystemBuffer: ((AVAudioPCMBuffer) -> Void)?

    func reset() {
        lock.withLock {
            _isSystemAudioEnabled = false
            _lastSystemSpeechUptime = nil
            pendingMic.removeAll()
            pendingMicDuration = 0
            echoCanceller = SpeakerEchoCanceller()
        }
    }

    /// Call after the mic has stopped delivering buffers and before closing downstream consumers.
    func finishMicStretch() {
        lock.withLock {
            deliverPendingMic(keeping: 0)
            echoCanceller = SpeakerEchoCanceller()
        }
    }

    /// Safe to call from capture threads.
    func processMicBuffer(_ buffer: AVAudioPCMBuffer) {
        let arrivedAt = Date()
        lock.withLock {
            guard echoCanceller.hasRecentReference,
                  buffer.frameLength > 0,
                  let copy = AudioFormatConverter.copy(buffer) else {
                deliverPendingMic(keeping: 0)
                onMicBuffer?(buffer, arrivedAt)
                return
            }
            let packet = MicPacket(buffer: copy, arrivedAt: arrivedAt)
            pendingMic.append(packet)
            pendingMicDuration += packet.duration
            deliverPendingMic(keeping: Self.micLookahead)
        }
    }

    private func deliverPendingMic(keeping duration: TimeInterval) {
        while let packet = pendingMic.first {
            let remaining = pendingMicDuration - packet.duration
            guard remaining + 1e-9 >= duration else { break }
            pendingMic.removeFirst()
            pendingMicDuration = pendingMic.isEmpty ? 0 : remaining
            let cleaned = echoCanceller.cleanMic(packet.buffer)
            onMicBuffer?(cleaned, packet.arrivedAt)
        }
    }

    /// Safe to call from capture threads.
    func processSystemBuffer(_ buffer: AVAudioPCMBuffer) {
        let hasSpeech = AudioFormatConverter.rmsEnergy(of: buffer) >= Self.systemSpeechThreshold
        lock.withLock {
            if hasSpeech {
                _lastSystemSpeechUptime = ProcessInfo.processInfo.systemUptime
            }
            echoCanceller.feedRender(buffer)
        }
        onSystemBuffer?(buffer)
    }
}
