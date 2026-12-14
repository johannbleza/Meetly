import AppKit
import AVFoundation
import Foundation
import SwiftData
import SwiftUI

enum MeetingState: Equatable {
    case idle
    case recording
    case paused
    case summarizing
}

enum OverlayPresentation: Equatable {
    case hidden
    case folded
    case expanded
}

/// Where the overlay lives: its own floating panel, or an ordinary window when it's tiled.
enum OverlayDock: Equatable {
    case floating
    /// An ordinary window that can be tiled beside the call or go full screen
    /// (`MeetingWindowController`).
    case window
}

@MainActor
@Observable
final class SessionManager {
    private(set) var state: MeetingState = .idle
    private(set) var currentSession: MeetingSession? {
        didSet { LiveSpeakerNames.shared.session = currentSession }
    }

    /// The meeting being recorded or summarized. It can't be deleted or archived until that
    /// finishes, because transcripts and the summary are still being written into it.
    func isInUse(_ session: MeetingSession) -> Bool {
        currentSession?.id == session.id
    }
    private(set) var chatMessages: [ChatMessage] = []
    /// In-progress speech, one caption per speaker, so two people talking don't overwrite each other.
    private(set) var liveCaptions: [LiveCaption] = []
    private(set) var transcriptHistory: [String] = []
    private(set) var activeQuestion: String?
    /// Bumped to open the question field in whichever overlay is showing, the floating one or
    /// the meeting window.
    private(set) var composeRequest = 0
    /// Bumped by the overlay settings' Reset to defaults; the overlay puts its size back.
    private(set) var overlaySizeResetRequest = 0
    private(set) var activeAnswer: String?
    /// Overlay Q&A thread; cleared when the overlay chat is closed.
    private(set) var overlayQAMessages: [ChatMessage] = []
    private(set) var isAwaitingAnswer = false
    private(set) var errorMessage: String?
    private(set) var warningMessage: String?
    private(set) var needsSystemAudioPicker = false
    private(set) var isSystemAudioEnabled = false
    private(set) var isMicrophoneMuted = false
    private(set) var sessionStartedAt: Date?
    private(set) var overlayPresentation: OverlayPresentation = .hidden
    /// Every meeting starts in the floating overlay; tiling it as a window lasts until the
    /// meeting ends or it's floated again.
    private(set) var overlayDock: OverlayDock = .floating
    private(set) var lastCompletedSessionID: UUID?
    /// A meeting to show in the main window, asked for from outside it (a notification,
    /// Spotlight, a shortcut). The main window navigates there and clears it.
    var openMeetingRequest: UUID?

    /// Opens the main window on a meeting.
    func openMeeting(_ id: UUID) {
        MainWindowController.shared.showMainWindow()
        openMeetingRequest = id
    }
    /// A call waiting for the user to choose whether to record it.
    private(set) var detectedMeetingPrompt: DetectedMeeting? {
        didSet {
            if detectedMeetingPrompt == nil, oldValue != nil { MeetingNotifications.shared.withdrawCall() }
        }
    }
    /// When the recording will stop on its own because the call ended.
    private(set) var autoStopDeadline: Date?
    /// When the recording will stop on its own because nothing has been heard for a while.
    private(set) var idleStopDeadline: Date?

    private let audioCaptureService = AudioCaptureService()
    private let audioSourceRouter = AudioSourceRouter()
    private let audioRecorder = MeetingAudioRecorder()
    private let transcriptionService = LiveTranscriptionService()
    private let aiService = AIService()
    private let meetingDetector = MeetingDetector()

    private var modelContext: ModelContext?
    #if DEBUG
    var debugModelContext: ModelContext? { modelContext }
    #endif
    private var partialMessageIDs: [Speaker: UUID] = [:]
    /// Mic transcripts that still match speech from the meeting audio.
    private var micBleedFilter = MicBleedFilter()
    private var heldMicFinals: [HeldMicFinal] = []
    /// Newest meeting audio already covered by a final transcript, on the `systemUptime` clock.
    private var transcribedSystemSpeechUptime: TimeInterval?
    private var lastFinalTranscriptAt: [Speaker: Date] = [:]
    private var pausedAt: Date?
    private var accumulatedPausedDuration: TimeInterval = 0
    private var overlayQAConversationID = UUID()
    private var isStartingMeeting = false
    /// The call this recording stops with. Stays nil for meetings without a call, such as in-person ones.
    private var autoStopSource: MeetingSource?
    private var autoStopTask: Task<Void, Never>?
    /// The summary written as a meeting stops; `stopSummarizing()` cancels it.
    private var summaryTask: Task<Void, Never>?
    private var idleStopTask: Task<Void, Never>?
    /// Last transcript or user action in the current recording.
    private var lastRecordingActivityAt = Date()
    private var isPickingSystemAudio = false
    /// A call the user declined or stopped recording, so it doesn't prompt again.
    private var suppressedSource: MeetingSource?
    /// Calendar events answered "not now" or recorded; each is offered once.
    private var dismissedCalendarEvents: Set<String> = []
    private var overlayShownForPrompt = false
    /// Set while recording into an earlier meeting, so stopping with nothing new can put it back as it was.
    private var continuation: Continuation?
    #if DEBUG
    /// Scripted overlay states for tuning the overlay (`OverlayDemoDriver`); detection stays out of the way.
    var isOverlayDemoActive = false
    private var overlayDemoTask: Task<Void, Never>?
    #endif

    private let transcriptMergePauseThreshold: TimeInterval = 3
    /// Meeting audio older than this can't explain a new mic transcript, even if its own transcript is late.
    private let micBleedOverlapWindow: TimeInterval = 4
    /// Longest a mic transcript waits for the meeting-audio transcript it might duplicate.
    private let micHoldDuration: TimeInterval = 5
    /// Quiet this long means the meeting-audio utterance is over.
    private let systemUtteranceEndSilence: TimeInterval = 0.7
    private let autoStopCountdown: TimeInterval = 15
    /// Longer than the call-ended countdown: nothing else suggests the user has left.
    private let idleStopCountdown: TimeInterval = 60

    private struct Continuation {
        let startedAt = Date()
        let segmentCountAtStart: Int
        let previousEndedAt: Date?
        let previousGapDuration: TimeInterval?
    }

    private struct HeldMicFinal {
        let text: String
        let receivedAt: Date
        let spokenAt: Date?
    }

    var isMeetingActive: Bool {
        state == .recording || state == .paused
    }

    var isOverlayVisible: Bool {
        overlayPresentation != .hidden
    }

    var sessionElapsedTime: TimeInterval {
        guard let sessionStartedAt else { return 0 }
        var elapsed = Date().timeIntervalSince(sessionStartedAt) - accumulatedPausedDuration
        if let pausedAt {
            elapsed -= Date().timeIntervalSince(pausedAt)
        }
        return max(0, elapsed)
    }

    var isAIAvailable: Bool {
        aiService.isAvailable
    }

    var aiAvailabilityMessage: String? {
        aiService.availabilityMessage
    }

    private func beginAudioRun(for session: MeetingSession) {
        guard AppSettings.saveMeetingAudio else { return }
        audioRecorder.beginRun(sessionID: session.id)
    }

    func configure(modelContext: ModelContext) {
        self.modelContext = modelContext
        // Audio of meetings deleted while Meets wasn't running, or by a version that didn't save audio.
        // Skipped if the meetings can't be read: everything would look orphaned.
        if let sessions = try? modelContext.fetch(FetchDescriptor<MeetingSession>()) {
            let sessionIDs = Set(sessions.map(\.id))
            Task.detached(priority: .utility) {
                MeetingAudioLibrary.removeOrphans(keeping: sessionIDs)
            }
        }
        CalendarService.shared.start()
        MeetingNotifications.shared.configure(sessionManager: self)
        meetingDetector.onUpdate = { [weak self] in
            self?.reconcileDetection()
        }
        meetingDetector.start()
    }

    func toggleOverlay() {
        if overlayPresentation == .hidden {
            showOverlay()
        } else {
            hideOverlay()
        }
    }

    func handleOverlayShortcut() {
        switch state {
        case .idle, .recording, .paused:
            if overlayPresentation != .hidden, !OverlayPanelController.shared.isOnActiveScreen {
                // It's open on another display: bring it here instead of hiding it.
                showOverlay(followingPointer: true)
            } else {
                toggleOverlay()
            }
        case .summarizing:
            break
        }
    }

    func showOverlay(followingPointer: Bool = false) {
        overlayPresentation = .expanded
        OverlayPanelController.shared.show(followingPointer: followingPointer)
        OverlayPanelController.shared.updateForPresentation(.expanded)
    }

    func hideOverlay() {
        // Hiding the overlay while it's asking counts as answering "not now".
        if let detectedMeetingPrompt {
            suppress(detectedMeetingPrompt.source)
            self.detectedMeetingPrompt = nil
            overlayShownForPrompt = false
        }
        overlayPresentation = .hidden
        OverlayPanelController.shared.hide()
    }

    func foldOverlay() {
        guard isMeetingActive, overlayDock == .floating else { return }
        overlayPresentation = .folded
        OverlayPanelController.shared.updateForPresentation(.folded)
    }

    func expandOverlay() {
        guard isMeetingActive, overlayDock == .floating else { return }
        overlayPresentation = .expanded
        OverlayPanelController.shared.updateForPresentation(.expanded)
    }

    /// Opens the meeting in its own window, which can be tiled beside the call or go full screen.
    func openOverlayAsWindow(frame: NSRect? = nil) {
        guard isMeetingActive, overlayDock != .window else { return }
        overlayPresentation = .expanded
        OverlayPanelController.shared.openAsWindow(frame: frame)
    }

    /// The meeting window goes back to the floating overlay.
    func floatOverlayFromWindow() {
        guard overlayDock == .window else { return }
        overlayPresentation = .expanded
        OverlayPanelController.shared.floatFromWindow()
    }

    /// Records where the overlay ended up. Called by `OverlayPanelController`, so menus and
    /// toolbars always match what's on screen.
    func setOverlayDock(_ dock: OverlayDock) {
        guard overlayDock != dock else { return }
        overlayDock = dock
    }

    func startMeeting() async {
        await startMeeting(continuing: nil)
    }

    /// Records more of an earlier meeting into the same session, e.g. after quitting Meetly mid-call.
    func continueMeeting(_ session: MeetingSession) async {
        await startMeeting(continuing: session)
    }

    private func startMeeting(continuing earlierSession: MeetingSession?) async {
        guard state == .idle, !isStartingMeeting, let modelContext else { return }

        isStartingMeeting = true
        autoStopSource = meetingDetector.activeMeeting?.source
        defer {
            isStartingMeeting = false
            // The share picker can stay open for a while, and that time isn't silence.
            noteRecordingActivity()
            reconcileDetection()
        }

        errorMessage = nil
        warningMessage = nil
        needsSystemAudioPicker = false
        isSystemAudioEnabled = false
        isMicrophoneMuted = false
        audioSourceRouter.reset()
        chatMessages = []
        liveCaptions = []
        micBleedFilter.reset()
        heldMicFinals = []
        transcribedSystemSpeechUptime = nil
        transcriptHistory = []
        activeQuestion = nil
        activeAnswer = nil
        overlayQAMessages = []
        overlayQAConversationID = UUID()
        partialMessageIDs.removeAll()
        lastFinalTranscriptAt.removeAll()
        pausedAt = nil
        accumulatedPausedDuration = 0

        // E2E runs never open the mic, and a Debug build signed differently has no permission.
        var needsMicrophone = true
        #if DEBUG
        needsMicrophone = !E2EDriver.isActive
        #endif
        if needsMicrophone, await !requestMicrophonePermission() {
            errorMessage = "Microphone permission is required to start a meeting."
            return
        }

        // Whisper runs without this permission; prepare() requests it if a meeting falls back to Apple Speech.
        if AppSettings.transcriptionEngine == .appleSpeech {
            guard await AppleSpeechChannel.requestAuthorization() else {
                errorMessage = "Speech recognition permission is required to transcribe meetings."
                return
            }
        }

        let session: MeetingSession
        if let earlierSession {
            session = earlierSession
            beginContinuation(of: session)
        } else {
            session = MeetingSession()
            session.isArchived = false
            if let event = CalendarService.shared.currentEvent() {
                session.apply(event)
                dismissedCalendarEvents.insert(event.id)
            }
            modelContext.insert(session)
            continuation = nil
        }
        try? modelContext.save()

        currentSession = session
        beginAudioRun(for: session)
        // Shifted by the gap so the timer picks up where the earlier recording left off.
        sessionStartedAt = session.startedAt.addingTimeInterval(session.continuationGapDuration ?? 0)
        state = .recording
        overlayPresentation = .expanded

        do {
            try await transcriptionService.prepare(language: session.transcriptionLanguage ?? AppSettings.transcriptionLanguage)
            try await transcriptionService.start()

            transcriptionService.onPartialResult = { [weak self] text, speaker in
                self?.handlePartialTranscript(text: text, speaker: speaker)
            }

            transcriptionService.onFinalResult = { [weak self] text, speaker, spokenAt in
                self?.handleFinalTranscript(text: text, speaker: speaker, spokenAt: spokenAt)
            }

            transcriptionService.onSystemChannelError = { [weak self] error in
                self?.handleSystemChannelError(error)
            }

            wireAudioRouting()

            if let warning = try await audioCaptureService.start() {
                warningMessage = warning
            }

            // Meetings start in the floating overlay; the main window gives way to it.
            overlayPresentation = .expanded
            MainWindowController.shared.hideMainWindow()
            OverlayPanelController.shared.startFloating()
            OverlayPanelController.shared.updateForPresentation(.expanded)

            // The share picker opens with the floating overlay as its key window
            // (`prepareForContentSharingPicker`). The main window is already ordered out: it
            // must not be ordered out while the picker is up, or the picker cancels itself.
            if AppSettings.captureMeetingAudioByDefault {
                if state == .recording {
                    await enableSystemAudioAtStart()
                }
            }

            // After the picker, which clears warningMessage on success.
            if let notice = transcriptionService.fallbackNotice {
                warningMessage = [warningMessage, notice].compactMap { $0 }.joined(separator: " ")
            }

        } catch {
            errorMessage = error.localizedDescription
            await stopMeeting(saveSummary: false)
        }
    }

    func enableSystemAudio() async {
        guard isMeetingActive, state == .recording else { return }
        noteRecordingActivity()
        isPickingSystemAudio = true
        defer {
            isPickingSystemAudio = false
            noteRecordingActivity()
        }
        await enableSystemAudioAtStart(forcePicker: true)
    }

    private func enableSystemAudioAtStart(forcePicker: Bool = false) async {
        prepareForContentSharingPicker()

        let warning: String?
        if forcePicker {
            warning = await audioCaptureService.enableSystemAudioViaPicker()
        } else {
            warning = await audioCaptureService.startSystemAudioIfPossible()
        }

        if let warning {
            warningMessage = warning
            needsSystemAudioPicker = true
            isSystemAudioEnabled = false
            audioSourceRouter.isSystemAudioEnabled = false
        } else {
            warningMessage = nil
            needsSystemAudioPicker = false
            isSystemAudioEnabled = true
            audioSourceRouter.isSystemAudioEnabled = true
        }
    }

    /// Ensures the app is active and has a key window so `SCContentSharingPicker` can present.
    private func prepareForContentSharingPicker() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        if NSApp.keyWindow == nil {
            if MainWindowController.shared.isMainWindowVisible {
                MainWindowController.shared.showMainWindow()
            } else {
                OverlayPanelController.shared.presentKeyWindowForPicker()
            }
        }
    }

    private func wireAudioRouting() {
        let router = audioSourceRouter
        let transcription = transcriptionService

        let recorder = audioRecorder
        router.onMicBuffer = { buffer, arrivedAt in
            recorder.write(buffer, from: .mic, arrivedAt: arrivedAt)
            transcription.feedMicBuffer(buffer)
        }
        router.onSystemBuffer = { buffer in
            recorder.write(buffer, from: .system)
            transcription.feedSystemBuffer(buffer)
        }

        // Single hop: capture thread → router → STT feed (no MainActor marshal for PCM).
        audioCaptureService.onMicBuffer = { buffer in
            router.processMicBuffer(buffer)
        }
        audioCaptureService.onSystemBuffer = { buffer in
            router.processSystemBuffer(buffer)
        }
    }

    #if DEBUG
    /// Plays an audio file into the recording as if it came from the mic or the meeting audio,
    /// through the same router the capture taps use. Feeding the mic mutes the real one first.
    func debugFeedAudio(from url: URL, system: Bool) async throws -> TimeInterval {
        guard isMeetingActive else { throw E2EError("not recording") }
        let router = audioSourceRouter
        if !system { setMicrophoneMuted(true) }
        return try await DebugAudioFeeder.feed(url) { buffer in
            if system {
                router.processSystemBuffer(buffer)
            } else {
                router.processMicBuffer(buffer)
            }
        }
    }
    #endif

    private func handleSystemChannelError(_ error: Error) {
        warningMessage = "Meeting audio transcription failed: \(error.localizedDescription)"
        isSystemAudioEnabled = false
        audioSourceRouter.isSystemAudioEnabled = false
        needsSystemAudioPicker = true
    }

    func toggleMicrophoneMute() {
        guard isMeetingActive else { return }
        setMicrophoneMuted(!isMicrophoneMuted)
    }

    func setMicrophoneMuted(_ muted: Bool) {
        guard isMeetingActive else { return }
        noteRecordingActivity()
        isMicrophoneMuted = muted
        audioCaptureService.setMicrophoneMuted(muted)
        if muted {
            audioSourceRouter.finishMicStretch()
            finalizePartialMessage(for: .me)
            removeCaption(for: .me)
        }
    }

    func pauseMeeting() async {
        guard state == .recording else { return }

        await audioCaptureService.pause()
        audioSourceRouter.finishMicStretch()
        await transcriptionService.pause()
        await audioRecorder.finishRun()
        releaseHeldMicFinals()
        finalizePartialMessages()
        liveCaptions = []
        pausedAt = Date()
        state = .paused
    }

    func resumeMeeting() async {
        guard state == .paused else { return }
        let pauseStartedAt = pausedAt

        do {
            try await transcriptionService.resume()
            if let currentSession { beginAudioRun(for: currentSession) }
            prepareForContentSharingPicker()
            if let warning = try await audioCaptureService.resume() {
                warningMessage = warning
                if audioCaptureService.isSystemAudioRunning {
                    isSystemAudioEnabled = true
                    audioSourceRouter.isSystemAudioEnabled = true
                } else if isSystemAudioEnabled {
                    isSystemAudioEnabled = false
                    audioSourceRouter.isSystemAudioEnabled = false
                }
            }
            if let pauseStartedAt {
                accumulatedPausedDuration += Date().timeIntervalSince(pauseStartedAt)
            }
            pausedAt = nil
            noteRecordingActivity()
            state = .recording
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func stopMeeting(saveSummary: Bool = true) async {
        disarmAutoStop()
        // State stays .recording during the awaits below, so a poll mustn't see the recording as idle.
        noteRecordingActivity()
        suppressedSource = meetingDetector.activeMeeting?.source

        await audioCaptureService.stop()
        audioSourceRouter.finishMicStretch()
        await transcriptionService.stop()
        await audioRecorder.finishRun()
        releaseHeldMicFinals()

        overlayPresentation = .hidden
        // The overlay goes away and the main window comes back.
        OverlayPanelController.shared.returnToMainWindow()
        overlayDock = .floating

        if let currentSession {
            savePartialsIfTranscriptEmpty(in: currentSession)
        }

        if let currentSession, let continuation,
           currentSession.segments.count == continuation.segmentCountAtStart {
            // Nothing new was recorded: leave the earlier meeting, and its summary, untouched.
            MeetingAudioLibrary.deleteRuns(for: currentSession.id, since: continuation.startedAt)
            currentSession.endedAt = continuation.previousEndedAt
            currentSession.continuationGapDuration = continuation.previousGapDuration
            try? modelContext?.save()
        } else if let currentSession, !hasTranscript(currentSession) {
            // No await until currentSession clears below, so a late transcript can't reach the deleted session.
            MeetingAudioLibrary.delete(for: currentSession.id)
            modelContext?.delete(currentSession)
            try? modelContext?.save()
        } else if let currentSession {
            currentSession.endedAt = .now
            try? modelContext?.save()
            // Tells the remote speakers apart in the background, from the saved meeting audio.
            TranscriptionJobs.shared.identifySpeakersAfterMeeting(currentSession)

            if saveSummary {
                lastCompletedSessionID = currentSession.id
                state = .summarizing
                let task = Task { await self.generateSummary(for: currentSession) }
                summaryTask = task
                await task.value
                summaryTask = nil
            }
        }

        finalizePartialMessages()
        audioSourceRouter.reset()
        isMicrophoneMuted = false
        state = .idle
        currentSession = nil
        continuation = nil
        sessionStartedAt = nil
        pausedAt = nil
        accumulatedPausedDuration = 0
        reconcileDetection()
    }

    private func beginContinuation(of session: MeetingSession) {
        let segments = session.segments.sorted { $0.timestamp < $1.timestamp }
        continuation = Continuation(
            segmentCountAtStart: session.segments.count,
            previousEndedAt: session.endedAt,
            previousGapDuration: session.continuationGapDuration
        )

        // A meeting cut off by quitting has no end time; its last transcript is the closest thing.
        let recordingEndedAt = session.endedAt ?? segments.last?.timestamp ?? session.startedAt
        let gap = max(0, Date().timeIntervalSince(recordingEndedAt))
        session.continuationGapDuration = (session.continuationGapDuration ?? 0) + gap
        session.endedAt = nil
        restoreTranscript(from: segments)
    }

    /// Shows the earlier transcript in the overlay, which also puts it in the Q&A context.
    private func restoreTranscript(from segments: [TranscriptSegment]) {
        var lastTimestamp: [Speaker: Date] = [:]
        var lastSpeaker: Speaker?
        for segment in segments {
            let sender: ChatMessageSender = segment.speaker == .me ? .me : .other
            let merging = lastSpeaker == segment.speaker
                && lastTimestamp[segment.speaker].map {
                    segment.timestamp.timeIntervalSince($0) <= transcriptMergePauseThreshold
                } ?? false
            appendToTranscriptHistory(sender: sender, text: segment.text, merging: merging)
            if merging, let lastIndex = chatMessages.indices.last {
                chatMessages[lastIndex].text += " \(segment.text)"
            } else {
                chatMessages.append(
                    ChatMessage(
                        kind: .transcript,
                        sender: sender,
                        text: segment.text,
                        timestamp: segment.timestamp,
                        isPartial: false
                    )
                )
            }
            lastTimestamp[segment.speaker] = segment.timestamp
            lastSpeaker = segment.speaker
        }
    }

    private func hasTranscript(_ session: MeetingSession) -> Bool {
        !MeetingContextBuilder.transcriptText(for: session)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    /// Apple Speech can stop before finalizing a short utterance. Without this, a meeting
    /// whose only words were on screen as captions would be discarded as empty.
    private func savePartialsIfTranscriptEmpty(in session: MeetingSession) {
        guard !hasTranscript(session) else { return }
        for (speaker, messageID) in partialMessageIDs {
            guard let text = chatMessages.first(where: { $0.id == messageID })?.text,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            commitFinalTranscript(text: text, speaker: speaker, timestamp: .now)
        }
    }

    // MARK: - Meeting detection

    /// "Not now" for a prompt: an app until it lets go of the mic, a calendar event for good.
    private func suppress(_ source: MeetingSource) {
        if case .calendar(let eventID) = source {
            dismissedCalendarEvents.insert(eventID)
        } else {
            suppressedSource = source
        }
    }

    /// The calendar event to offer while idle, unless it was already answered.
    private var calendarPrompt: DetectedMeeting? {
        guard let event = CalendarService.shared.eventToPrompt(), !dismissedCalendarEvents.contains(event.id) else { return nil }
        return DetectedMeeting(source: .calendar(eventID: event.id), name: event.title, isConfirmedMeeting: true, startsAt: event.start)
    }

    func dismissDetectedMeeting() {
        guard let detectedMeetingPrompt else { return }
        suppress(detectedMeetingPrompt.source)
        self.detectedMeetingPrompt = nil
        hideOverlayIfOpenedForPrompt()
    }

    /// Cancels the countdown. Auto-stop arms again if the call's mic comes back.
    func keepRecordingAfterCallEnded() {
        disarmAutoStop()
    }

    /// Brings prompts and auto-stop in line with the current call. Safe to run at any time.
    private func reconcileDetection() {
        #if DEBUG
        if isOverlayDemoActive { return }
        #endif
        let activeMeeting = meetingDetector.activeMeeting

        if let suppressedSource, activeMeeting?.source != suppressedSource {
            self.suppressedSource = nil
        }

        switch state {
        case .idle:
            // Leave everything in place until startMeeting() has succeeded or failed.
            guard !isStartingMeeting else { return }
            disarmAutoStop()

            if let activeMeeting, AppSettings.detectMeetings, activeMeeting.source != suppressedSource {
                showDetectedMeetingPrompt(activeMeeting)
            } else if let calendarPrompt {
                showDetectedMeetingPrompt(calendarPrompt)
            } else {
                clearDetectedMeetingPrompt()
                hideOverlayIfOpenedForPrompt()
            }

        case .recording, .paused:
            clearDetectedMeetingPrompt()
            overlayShownForPrompt = false

            // stopMeeting() would strand the picker's caller if it ran while the share picker is open.
            guard !isStartingMeeting, !isPickingSystemAudio else { return }
            reconcileIdleStop(activeMeeting: activeMeeting)

            guard AppSettings.autoStopWhenCallEnds else {
                disarmAutoStop()
                return
            }

            if let activeMeeting {
                cancelAutoStopCountdown()
                autoStopSource = activeMeeting.source
            } else if autoStopSource != nil, autoStopTask == nil {
                beginAutoStopCountdown()
            }

        case .summarizing:
            clearDetectedMeetingPrompt()
            overlayShownForPrompt = false
            disarmAutoStop()
        }
    }

    private func showDetectedMeetingPrompt(_ meeting: DetectedMeeting) {
        if detectedMeetingPrompt != meeting {
            // The overlay opens for it, but it's easily missed on another Space or behind a
            // full-screen call: say so in a notification too, once per call.
            if overlayPresentation == .hidden, detectedMeetingPrompt?.source != meeting.source {
                MeetingNotifications.shared.callDetected(meeting)
            }
            detectedMeetingPrompt = meeting
        }
        if overlayPresentation == .hidden {
            showOverlay()
            overlayShownForPrompt = true
        }
    }

    private func clearDetectedMeetingPrompt() {
        if detectedMeetingPrompt != nil {
            detectedMeetingPrompt = nil
        }
    }

    private func hideOverlayIfOpenedForPrompt() {
        guard overlayShownForPrompt else { return }
        overlayShownForPrompt = false
        hideOverlay()
    }

    private func beginAutoStopCountdown() {
        autoStopDeadline = Date().addingTimeInterval(autoStopCountdown)
        if overlayPresentation == .hidden {
            showOverlay()
        }

        autoStopTask = Task { [weak self, autoStopCountdown] in
            try? await Task.sleep(for: .seconds(autoStopCountdown))
            guard !Task.isCancelled, let self, self.isMeetingActive else { return }
            // Otherwise stopMeeting() would cancel this task, and with it the summary it generates.
            self.autoStopTask = nil
            await self.stopMeeting()
        }
    }

    private func cancelAutoStopCountdown() {
        autoStopTask?.cancel()
        autoStopTask = nil
        // This runs on every poll, and the overlay redraws on any write.
        if autoStopDeadline != nil {
            autoStopDeadline = nil
        }
    }

    private func disarmAutoStop() {
        cancelAutoStopCountdown()
        autoStopSource = nil
    }

    /// Cancels the countdown and restarts the silence timer.
    func keepRecordingDespiteSilence() {
        noteRecordingActivity()
    }

    private func noteRecordingActivity() {
        lastRecordingActivityAt = Date()
        cancelIdleStopCountdown()
    }

    /// Stops recordings left running. Paused recordings capture nothing, and a detected call
    /// has its own end signal and can be quiet for long stretches, so neither counts as idle.
    private func reconcileIdleStop(activeMeeting: DetectedMeeting?) {
        let limitMinutes = AppSettings.idleRecordingStopMinutes
        guard state == .recording,
              activeMeeting == nil,
              limitMinutes > 0,
              Date().timeIntervalSince(lastRecordingActivityAt) >= TimeInterval(limitMinutes) * 60 else {
            cancelIdleStopCountdown()
            return
        }
        if idleStopTask == nil {
            beginIdleStopCountdown()
        }
    }

    private func beginIdleStopCountdown() {
        idleStopDeadline = Date().addingTimeInterval(idleStopCountdown)
        if overlayPresentation == .hidden {
            showOverlay()
        }

        idleStopTask = Task { [weak self, idleStopCountdown] in
            try? await Task.sleep(for: .seconds(idleStopCountdown))
            guard !Task.isCancelled, let self, self.state == .recording else { return }
            // Otherwise stopMeeting() would cancel this task, and with it the summary it generates.
            self.idleStopTask = nil
            await self.stopMeeting()
        }
    }

    private func cancelIdleStopCountdown() {
        idleStopTask?.cancel()
        idleStopTask = nil
        // This runs on every poll and transcript, and the overlay redraws on any write.
        if idleStopDeadline != nil {
            idleStopDeadline = nil
        }
    }

    func dismissActiveAnswer() {
        overlayQAConversationID = UUID()
        overlayQAMessages = []
        activeAnswer = nil
        activeQuestion = nil
        isAwaitingAnswer = false
    }

    func requestComposer() {
        composeRequest += 1
    }

    /// The overlay settings' Reset to defaults: the translucent background, 100% text, and the
    /// overlay's default size. Hiding from screen share is left as it is, so a reset never
    /// shows the overlay in a call unnoticed.
    func resetOverlayAppearance() {
        AppSettings.overlaySolidBackground = false
        UserDefaults.standard.removeObject(forKey: AppSettings.overlayTextScaleKey)
        overlaySizeResetRequest += 1
    }

    // MARK: - Chat history

    /// Whether anything has been asked about the meeting being recorded, including chats since closed.
    var hasChatHistory: Bool {
        !(currentSession?.qaMessages ?? []).isEmpty
    }

    /// Reopens the overlay chat with every question asked about this meeting and its answer, so
    /// earlier chats can be read back and followed up on. Built from what's saved, so it includes
    /// chats that were closed, but not error replies (those aren't saved).
    func showChatHistory() {
        guard !isAwaitingAnswer, let session = currentSession else { return }
        let messages = session.sortedQAMessages.map(\.chatMessage)
        guard let lastQuestion = messages.last(where: { $0.kind == .userQuestion }) else { return }
        noteRecordingActivity()
        overlayQAConversationID = UUID()
        overlayQAMessages = messages
        activeQuestion = lastQuestion.text
        activeAnswer = messages.last?.kind == .assistantAnswer ? messages.last?.text : nil
        if overlayPresentation == .hidden {
            showOverlay()
        }
    }

    // MARK: - Help me now

    var canHelpMeNow: Bool {
        isMeetingActive && !isAwaitingAnswer
    }

    /// The overlay's one "help me" verb (its prominent button, ⌘↵, and the hot key): suggests
    /// what to say next.
    func helpMeNow() async {
        guard canHelpMeNow else { return }
        if overlayPresentation == .hidden {
            showOverlay()
        }
        await askQuestion(
            OverlayQuickPrompt.whatToSay,
            instruction: OverlayQuickPrompt.whatToSayInstruction(myLabel: ChatMessageSender.me.label),
            focusOnRecent: true
        )
    }

    /// Rewrites the latest overlay answer (Shorter, Bullets, Longer). Asked in the same chat, so
    /// the answer reaches the AI as history; the instruction itself is fixed.
    func reshapeAnswer(_ reshape: AnswerReshape) async {
        guard isMeetingActive, !isAwaitingAnswer,
              overlayQAMessages.last?.kind == .assistantAnswer else { return }
        await askQuestion(reshape.label, instruction: reshape.instruction)
    }

    func askQuestion(
        _ text: String,
        instruction: String? = nil,
        shownAs: String? = nil,
        focusOnRecent: Bool = false
    ) async {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, isMeetingActive else { return }
        noteRecordingActivity()

        let conversationID = overlayQAConversationID
        // "What to say" replies to the moment, so earlier answers (a recap) mustn't pull it back
        // to the whole meeting. It stays in the chat, so Shorter / Longer still see it.
        let conversationHistory = focusOnRecent
            ? nil
            : MeetingContextBuilder.conversationHistoryText(from: overlayQAMessages)
        let askedSession = currentSession
        let askedAt = Date.now
        let userMessage = ChatMessage(
            kind: .userQuestion,
            sender: .user,
            text: question
        )
        chatMessages.append(userMessage)
        overlayQAMessages.append(userMessage)
        activeQuestion = shownAs ?? question
        activeAnswer = nil

        guard aiService.isAvailable else {
            let message = aiService.availabilityMessage ?? "AI is unavailable right now."
            errorMessage = message
            appendOverlayAnswer(message, conversationID: conversationID)
            return
        }

        isAwaitingAnswer = true

        do {
            let transcript = focusOnRecent ? replyTranscriptContext() : transcriptContext()
            let answer = try await aiService.answerQuestion(
                transcript: transcript,
                question: instruction ?? question,
                conversationHistory: conversationHistory,
                duringCall: true
            ) { [weak self] partial in
                // Shown as it's written; `isAwaitingAnswer` stays on until the final answer is saved.
                guard let self, conversationID == overlayQAConversationID, isAwaitingAnswer else { return }
                activeAnswer = partial.isEmpty ? nil : partial
            }
            // Saved even if the overlay chat was closed meanwhile, so it shows in the meeting's history.
            askedSession?.appendQAExchange(
                question: question,
                askedAt: askedAt,
                answer: answer,
                context: modelContext
            )
            appendOverlayAnswer(answer, conversationID: conversationID)
        } catch {
            errorMessage = error.localizedDescription
            appendOverlayAnswer(
                "Sorry, I couldn't answer that: \(error.localizedDescription)",
                conversationID: conversationID
            )
        }

        if conversationID == overlayQAConversationID {
            isAwaitingAnswer = false
        }
    }

    private func appendOverlayAnswer(_ text: String, conversationID: UUID) {
        guard conversationID == overlayQAConversationID else { return }
        activeAnswer = text
        let message = ChatMessage(kind: .assistantAnswer, sender: .assistant, text: text)
        chatMessages.append(message)
        overlayQAMessages.append(message)
    }

    private func handlePartialTranscript(text: String, speaker: Speaker) {
        let sender: ChatMessageSender = speaker == .me ? .me : .other
        guard text != "…" else { return }
        noteRecordingActivity()

        if speaker == .other {
            micBleedFilter.recordSystemText(text, isFinal: false)
            discardMicBleed()
        } else if shouldHideMicPartial(text) {
            return
        }

        showCaption(text, for: sender)

        if let existingID = partialMessageIDs[speaker],
           let index = chatMessages.firstIndex(where: { $0.id == existingID }) {
            chatMessages[index].text = text
            chatMessages[index].isPartial = true
        } else {
            let message = ChatMessage(
                kind: .transcript,
                sender: sender,
                text: text,
                isPartial: true
            )
            partialMessageIDs[speaker] = message.id
            chatMessages.append(message)
        }
    }

    private func handleFinalTranscript(text: String, speaker: Speaker, spokenAt: Date?) {
        noteRecordingActivity()

        switch speaker {
        case .other:
            micBleedFilter.recordSystemText(text, isFinal: true)
            discardMicBleed()
            commitFinalTranscript(text: text, speaker: .other, timestamp: .now, spokenAt: spokenAt)
            markSystemTranscriptCaughtUpIfQuiet()
        case .me:
            if micBleedFilter.isBleed(text) {
                discardMicPartial()
            } else if isSystemTranscriptBehind {
                // The transcript this might duplicate hasn't been decoded yet. Wait for it
                // rather than show a "You" line that would then have to be taken back.
                discardMicPartial()
                holdMicFinal(text, spokenAt: spokenAt)
            } else {
                commitFinalTranscript(text: text, speaker: .me, timestamp: .now, spokenAt: spokenAt)
            }
        }
    }

    /// Mic captions wait while meeting audio is untranscribed, unless the user was already
    /// talking: speaker bleed starts with the meeting audio, never ahead of it.
    private func shouldHideMicPartial(_ text: String) -> Bool {
        if micBleedFilter.isBleed(text) {
            discardMicPartial()
            return true
        }
        return partialMessageIDs[.me] == nil && isSystemTranscriptBehind
    }

    private var isSystemTranscriptBehind: Bool {
        guard let lastSpeech = audioSourceRouter.lastSystemSpeechUptime,
              ProcessInfo.processInfo.systemUptime - lastSpeech <= micBleedOverlapWindow else {
            return false
        }
        guard let transcribedSystemSpeechUptime else { return true }
        return lastSpeech > transcribedSystemSpeechUptime
    }

    /// Once a final covers all the meeting audio heard so far, anything still held didn't match it,
    /// so it's the user's own speech.
    private func markSystemTranscriptCaughtUpIfQuiet() {
        guard let lastSpeech = audioSourceRouter.lastSystemSpeechUptime,
              ProcessInfo.processInfo.systemUptime - lastSpeech >= systemUtteranceEndSilence else {
            return
        }
        transcribedSystemSpeechUptime = lastSpeech
        releaseHeldMicFinals()
    }

    private func discardMicBleed() {
        heldMicFinals.removeAll { micBleedFilter.isBleed($0.text) }
        if let caption = liveCaptions.first(where: { $0.speaker == .me }),
           micBleedFilter.isBleed(caption.text) {
            discardMicPartial()
        }
    }

    private func discardMicPartial() {
        if let id = partialMessageIDs[.me] {
            chatMessages.removeAll { $0.id == id }
        }
        partialMessageIDs[.me] = nil
        removeCaption(for: .me)
    }

    private func holdMicFinal(_ text: String, spokenAt: Date?) {
        let held = HeldMicFinal(text: text, receivedAt: .now, spokenAt: spokenAt)
        heldMicFinals.append(held)
        Task { [weak self, micHoldDuration] in
            try? await Task.sleep(for: .seconds(micHoldDuration))
            self?.releaseExpiredMicFinals()
        }
    }

    private func releaseExpiredMicFinals() {
        let expired = heldMicFinals.filter { Date().timeIntervalSince($0.receivedAt) >= micHoldDuration }
        heldMicFinals.removeAll { Date().timeIntervalSince($0.receivedAt) >= micHoldDuration }
        expired.forEach { commitFinalTranscript(text: $0.text, speaker: .me, timestamp: $0.receivedAt, spokenAt: $0.spokenAt) }
    }

    private func releaseHeldMicFinals() {
        let held = heldMicFinals
        heldMicFinals = []
        held.forEach { commitFinalTranscript(text: $0.text, speaker: .me, timestamp: $0.receivedAt, spokenAt: $0.spokenAt) }
    }

    private func showCaption(_ text: String, for sender: ChatMessageSender) {
        if let index = liveCaptions.firstIndex(where: { $0.speaker == sender }) {
            liveCaptions[index].text = text
        } else {
            liveCaptions.append(LiveCaption(speaker: sender, text: text))
        }
    }

    private func removeCaption(for sender: ChatMessageSender) {
        liveCaptions.removeAll { $0.speaker == sender }
    }

    private func commitFinalTranscript(text: String, speaker: Speaker, timestamp: Date, spokenAt: Date? = nil) {
        guard let currentSession, let modelContext else { return }

        let sender: ChatMessageSender = speaker == .me ? .me : .other
        let merging = shouldMergeTranscript(with: speaker)

        removeCaption(for: sender)
        appendToTranscriptHistory(sender: sender, text: text, merging: merging)
        mergeOrAppendFinalTranscript(text: text, sender: sender, merging: merging)

        partialMessageIDs[speaker] = nil
        lastFinalTranscriptAt[speaker] = .now

        let segment = TranscriptSegment(
            text: text,
            timestamp: timestamp,
            speaker: speaker,
            isFinal: true,
            session: currentSession
        )
        segment.spokenAt = spokenAt.map { min($0, timestamp) }
        currentSession.segments.append(segment)
        modelContext.insert(segment)
        try? modelContext.save()
    }

    private func shouldMergeTranscript(with speaker: Speaker) -> Bool {
        guard let lastAt = lastFinalTranscriptAt[speaker] else { return false }
        return Date().timeIntervalSince(lastAt) <= transcriptMergePauseThreshold
    }

    private func appendToTranscriptHistory(sender: ChatMessageSender, text: String, merging: Bool) {
        let prefix = "[\(sender.label)] "
        if merging,
           let lastIndex = transcriptHistory.indices.last,
           transcriptHistory[lastIndex].hasPrefix(prefix) {
            transcriptHistory[lastIndex] += " \(text)"
        } else {
            transcriptHistory.append("\(prefix)\(text)")
        }
    }

    private func mergeOrAppendFinalTranscript(
        text: String,
        sender: ChatMessageSender,
        merging: Bool
    ) {
        if let partialIndex = lastPartialTranscriptIndex(for: sender) {
            if merging, let blockIndex = lastFinalizedTranscriptIndex(for: sender), blockIndex != partialIndex {
                chatMessages[blockIndex].text += " \(text)"
                chatMessages.remove(at: partialIndex)
            } else {
                chatMessages[partialIndex].text = text
                chatMessages[partialIndex].isPartial = false
            }
        } else if merging, let blockIndex = lastFinalizedTranscriptIndex(for: sender) {
            chatMessages[blockIndex].text += " \(text)"
        } else {
            chatMessages.append(
                ChatMessage(
                    kind: .transcript,
                    sender: sender,
                    text: text,
                    isPartial: false
                )
            )
        }
    }

    private func lastFinalizedTranscriptIndex(for sender: ChatMessageSender) -> Int? {
        chatMessages.lastIndex(where: { $0.kind == .transcript && !$0.isPartial && $0.sender == sender })
    }

    private func lastPartialTranscriptIndex(for sender: ChatMessageSender) -> Int? {
        chatMessages.lastIndex(where: { $0.kind == .transcript && $0.isPartial && $0.sender == sender })
    }

    private func finalizePartialMessages() {
        for index in chatMessages.indices where chatMessages[index].isPartial {
            chatMessages[index].isPartial = false
        }
        partialMessageIDs.removeAll()
    }

    private func finalizePartialMessage(for speaker: Speaker) {
        if let id = partialMessageIDs[speaker],
           let index = chatMessages.firstIndex(where: { $0.id == id }) {
            chatMessages[index].isPartial = false
        }
        partialMessageIDs[speaker] = nil
    }

    private func transcriptContext() -> String {
        var lines = chatMessages
            .filter { $0.kind == .transcript }
            .map { "[\($0.sender.label)] \($0.text)" }

        if lines.isEmpty {
            lines = transcriptHistory
        }

        return lines.joined(separator: "\n")
    }

    /// The transcript for "What to say": a little background, then the latest exchange under its
    /// own heading. Sized so Apple Intelligence's 60-line cut (`TranscriptTrimmer.recentLines`)
    /// never drops a heading.
    private func replyTranscriptContext(now: Date = .now) -> String {
        let messages = chatMessages.filter { $0.kind == .transcript }
        guard !messages.isEmpty else { return transcriptContext() }
        let lines = messages.map { "[\($0.sender.label)] \($0.text)" }

        // The last 90 seconds, but at least 6 lines and at most 16.
        let windowStart = messages.firstIndex { now.timeIntervalSince($0.timestamp) <= 90 } ?? messages.count
        let recentStart = max(lines.count - 16, min(windowStart, lines.count - 6), 0)
        let recent = lines[recentStart...]
        var earlier = Array(lines[..<recentStart].suffix(30))
        while earlier.joined(separator: "\n").count > 3_000, earlier.count > 1 {
            earlier.removeFirst()
        }

        var sections: [String] = []
        if !earlier.isEmpty {
            sections.append("Earlier in the meeting (background only):\n" + earlier.joined(separator: "\n"))
        }
        sections.append("Most recent (respond to this; the last line is the latest):\n" + recent.joined(separator: "\n"))
        return sections.joined(separator: "\n\n")
    }

    /// Stops the summary a stopping meeting is writing. The meeting is kept as it is, with its
    /// earlier summary if it had one; it can be summarized again from its page.
    func stopSummarizing() {
        summaryTask?.cancel()
    }

    private func generateSummary(for session: MeetingSession) async {
        guard let modelContext else { return }

        // Without Apple Intelligence the meeting keeps its transcript and can be summarized later.
        guard aiService.isAvailable,
              !MeetingContextBuilder.transcriptText(for: session).isEmpty else { return }
        let transcript = MeetingContextBuilder.summaryInput(for: session)

        do {
            let output = try await aiService.generateSummary(from: transcript, style: .forSession(session))
            guard !Task.isCancelled else { return }
            // A continued meeting already has one; its action items go with it via cascade.
            if let existing = session.summary {
                session.summary = nil
                modelContext.delete(existing)
            }
            let summary = MeetingSummary(
                summaryText: output.summary,
                keyPoints: output.keyPoints,
                session: session
            )
            summary.apply(output)
            summary.actionItems = output.actionItems.enumerated().map { index, output in
                let item = ActionItem(text: output.task, sortOrder: index, summary: summary)
                item.apply(output)
                return item
            }
            for item in summary.actionItems {
                modelContext.insert(item)
            }
            session.applyGeneratedTitle(output.title)
            session.summary = summary
            modelContext.insert(summary)
            try modelContext.save()
            MeetingNotifications.shared.summaryReady(for: session)
        } catch {
            // Stopped on purpose: not an error.
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func requestMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        default:
            return false
        }
    }
}

#if DEBUG
// MARK: - Overlay demo

extension SessionManager {
    private static let overlayDemoAnswer =
        "Confirm the scope out loud: \"So release one is sign-in and billing, and platform owns the migration.\" "
        + "Then ask who signs off on the billing cutover date, since nobody has claimed it yet."

    /// Puts the overlay into a scripted state without audio, the store or the AI tools, so it
    /// can be recorded and tuned. Driven by `OverlayDemoDriver`.
    func debugApplyOverlayDemo(_ step: String) {
        switch step {
        case "idle", "detected":
            overlayDemoTask?.cancel()
            resetOverlayDemoTranscript()
            state = .idle
            sessionStartedAt = nil
            errorMessage = nil
            detectedMeetingPrompt = step == "detected"
                ? DetectedMeeting(source: .otherApp(bundleID: "us.zoom.xos"), name: "Zoom", isConfirmedMeeting: true)
                : nil
            showOverlay()
        case "recording":
            overlayDemoTask?.cancel()
            resetOverlayDemoTranscript()
            detectedMeetingPrompt = nil
            state = .recording
            sessionStartedAt = Date().addingTimeInterval(-754)
            if overlayPresentation == .hidden {
                showOverlay()
            }
        case "speak":
            playOverlayDemoSpeech(
                "Thanks everyone for joining. Before we get into the roadmap, can we agree on what ships in the first release and who owns the migration?",
                speaker: .other
            )
        case "speakMe":
            playOverlayDemoSpeech(
                "I think the migration should stay with the platform team, and we keep the release scoped to sign-in and billing.",
                speaker: .me
            )
        case "final":
            overlayDemoTask?.cancel()
            finalizeOverlayDemoCaptions()
        case "compose":
            // Opens the question field, empty, in whichever overlay is showing.
            composeRequest += 1
        case "ask":
            activeQuestion = OverlayQuickPrompt.whatToSay
                activeAnswer = nil
            isAwaitingAnswer = true
        case "answer":
            overlayDemoTask?.cancel()
            isAwaitingAnswer = false
            activeAnswer = Self.overlayDemoAnswer
        case "askAI":
            // The real AI path (streaming, the during-call rule) on a canned transcript. Nothing is saved.
            overlayDemoTask?.cancel()
            activeQuestion = OverlayQuickPrompt.whatToSay
            activeAnswer = nil
            isAwaitingAnswer = true
            overlayDemoTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let started = Date.now
                var partials = 0
                let answer: String
                do {
                    answer = try await aiService.answerQuestion(
                        transcript: "[Speaker] Can we agree on what ships in the first release and who owns the billing migration?\n[You] I think platform should own the migration.",
                        question: OverlayQuickPrompt.whatToSay,
                        duringCall: true
                    ) { [weak self] partial in
                        guard let self, isAwaitingAnswer else { return }
                        partials += 1
                        activeAnswer = partial.isEmpty ? nil : partial
                    }
                } catch {
                    answer = "Error: \(error.localizedDescription)"
                }
                NSLog("MeetlyDemo askAI %.2fs by %@, %d partials: %@", Date.now.timeIntervalSince(started), aiService.lastAnsweredBy?.label ?? "none", partials, answer)
                activeAnswer = answer
                isAwaitingAnswer = false
            }
        case "answerStream":
            // Writes the answer a few words at a time, as a streamed answer arrives, with
            // `isAwaitingAnswer` on until the end like a real streamed answer.
            overlayDemoTask?.cancel()
            activeAnswer = nil
            isAwaitingAnswer = true
            let words = Self.overlayDemoAnswer.split(separator: " ")
            overlayDemoTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                for count in stride(from: 3, through: words.count + 2, by: 3) {
                    guard let self, !Task.isCancelled else { return }
                    activeAnswer = words.prefix(count).joined(separator: " ")
                    try? await Task.sleep(for: .milliseconds(70))
                }
                guard let self, !Task.isCancelled else { return }
                activeAnswer = Self.overlayDemoAnswer
                isAwaitingAnswer = false
            }
        case "answers":
            // Three answered questions, for the answer card's pager.
            overlayDemoTask?.cancel()
            let pairs = [
                (OverlayQuickPrompt.recap, "You agreed to scope the first release to sign-in and billing. Platform owns the migration."),
                ("Who owns the release notes?", "Nobody yet. Priya offered to draft them if design sends screenshots by Friday."),
                (OverlayQuickPrompt.whatToSay, Self.overlayDemoAnswer),
            ]
            overlayQAMessages = pairs.flatMap { question, answer in
                [
                    ChatMessage(kind: .userQuestion, sender: .user, text: question),
                    ChatMessage(kind: .assistantAnswer, sender: .assistant, text: answer),
                ]
            }
            activeQuestion = pairs.last?.0
            activeAnswer = pairs.last?.1
            isAwaitingAnswer = false
        case "reshape":
            // The real Shorter chip on the current answer (asks the AI; saved only with a meeting).
            Task { await reshapeAnswer(.shorter) }
        case "dismiss":
            dismissActiveAnswer()
        case "countdown":
            autoStopDeadline = Date().addingTimeInterval(15)
        case "keep":
            autoStopDeadline = nil
            idleStopDeadline = nil
        case "pause":
            state = .paused
        case "resume":
            state = .recording
        case "mute":
            isMicrophoneMuted.toggle()
        case "mainWindow":
            MainWindowController.shared.showMainWindow()
        case "window":
            // The meeting in its own window.
            openOverlayAsWindow()
        case "windowFull":
            OverlayPanelController.shared.debugToggleMeetingWindowFullScreen()
        case "windowFloat":
            floatOverlayFromWindow()
        case "windowNarrow":
            openOverlayAsWindow()
            MeetingWindowController.shared.debugShowNarrow()
        case "picker":
            // The real share-picker path a meeting start takes with the main window hidden, so
            // the floating overlay has to be the picker's key window. Records nothing.
            MainWindowController.shared.hideMainWindow()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isPickingSystemAudio = true
                await self.enableSystemAudioAtStart(forcePicker: true)
                self.isPickingSystemAudio = false
            }
        case "show":
            showOverlay()
        case "hide":
            hideOverlay()
        case "stop":
            overlayDemoTask?.cancel()
            hideOverlay()
            resetOverlayDemoTranscript()
            state = .idle
            sessionStartedAt = nil
        default:
            break
        }
    }

    private func playOverlayDemoSpeech(_ text: String, speaker: ChatMessageSender) {
        overlayDemoTask?.cancel()
        finalizeOverlayDemoCaptions()
        overlayDemoTask = Task { @MainActor [weak self] in
            let words = text.split(separator: " ")
            for count in 1...words.count {
                try? await Task.sleep(for: .milliseconds(170))
                guard let self, !Task.isCancelled else { return }
                self.showCaption(words.prefix(count).joined(separator: " "), for: speaker)
            }
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, !Task.isCancelled else { return }
            self.finalizeOverlayDemoCaptions()
        }
    }

    private func finalizeOverlayDemoCaptions() {
        for caption in liveCaptions {
            chatMessages.append(ChatMessage(kind: .transcript, sender: caption.speaker, text: caption.text))
        }
        liveCaptions = []
    }

    private func resetOverlayDemoTranscript() {
        chatMessages = []
        liveCaptions = []
        activeQuestion = nil
        activeAnswer = nil
        isAwaitingAnswer = false
        autoStopDeadline = nil
        idleStopDeadline = nil
        isMicrophoneMuted = false
    }
}
#endif
