import AVFoundation
import Foundation

/// Plays one meeting's saved audio for its page: from a transcript line, or with the player bar.
@MainActor
@Observable
final class MeetingAudioPlayer {
    static let rates: [Float] = [1, 1.25, 1.5, 2]

    private(set) var isLoaded = false
    private(set) var isPlaying = false
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var rate: Float = 1
    /// The moment of the meeting playing now, for highlighting its transcript line.
    private(set) var currentDate: Date?

    @ObservationIgnored private var timeline = MeetingAudioTimeline(runs: [], composition: nil)
    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var loadedSessionID: UUID?

    var hasAudio: Bool { isLoaded && duration > 0 }

    /// Reads the meeting's audio. Cheap to call again for the same meeting.
    func load(sessionID: UUID, force: Bool = false) async {
        guard force || loadedSessionID != sessionID else { return }
        unload()
        loadedSessionID = sessionID
        let timeline = await MeetingAudioTimeline.load(sessionID: sessionID)
        guard loadedSessionID == sessionID else { return }
        self.timeline = timeline
        duration = timeline.duration
        if let composition = timeline.composition {
            let player = AVPlayer(playerItem: AVPlayerItem(asset: composition))
            player.actionAtItemEnd = .pause
            self.player = player
            timeObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.2, preferredTimescale: 600),
                queue: .main
            ) { [weak self] time in
                MainActor.assumeIsolated { self?.tick(time.seconds) }
            }
            endObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification,
                object: player.currentItem,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isPlaying = false
                }
            }
        }
        isLoaded = true
    }

    func unload() {
        player?.pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        player = nil
        timeline = MeetingAudioTimeline(runs: [], composition: nil)
        loadedSessionID = nil
        isLoaded = false
        isPlaying = false
        currentTime = 0
        duration = 0
        currentDate = nil
    }

    /// Whether something said at `date` was recorded.
    func canPlay(at date: Date) -> Bool {
        timeline.time(for: date) != nil
    }

    func play(from date: Date) {
        guard let time = timeline.time(for: date) else { return }
        seek(to: time)
        resume()
    }

    func togglePlayback() {
        if isPlaying {
            pause()
        } else {
            if currentTime >= duration - 0.1 { seek(to: 0) }
            resume()
        }
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func seek(to time: TimeInterval) {
        let clamped = min(max(0, time), duration)
        currentTime = clamped
        currentDate = timeline.date(at: clamped)
        player?.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func skip(by seconds: TimeInterval) {
        seek(to: currentTime + seconds)
    }

    func setRate(_ newRate: Float) {
        rate = newRate
        if isPlaying { player?.rate = newRate }
    }

    private func resume() {
        guard let player else { return }
        player.playImmediately(atRate: rate)
        isPlaying = true
    }

    private func tick(_ seconds: TimeInterval) {
        guard seconds.isFinite else { return }
        currentTime = seconds
        currentDate = isPlaying || seconds > 0 ? timeline.date(at: seconds) : nil
    }
}
