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

/// Where the overlay lives: grown out of the notch, or pulled out into its own floating panel.
enum OverlayDock: Equatable {
    case notch
    case floating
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
    private(set) var activeQuestionImages: [ChatImageAttachment] = []
    /// Images pasted or dropped for the next question. Shared by the floating overlay and the
    /// notch, so they carry over when the overlay docks or pops out.
    var pendingQuestionImages: [ChatImageAttachment] = []
    /// Bumped to open the question field in whichever overlay is showing, the floating one or
    /// the notch (after a drop, for one).
    private(set) var composeRequest = 0
    private(set) var activeAnswer: String?
    /// Overlay Q&A thread; cleared when the overlay chat is closed.
    private(set) var overlayQAMessages: [ChatMessage] = []
    private(set) var isAwaitingAnswer = false
    private(set) var isCapturingScreen = false
    private(set) var errorMessage: String?
    private(set) var warningMessage: String?
    private(set) var needsSystemAudioPicker = false
    private(set) var isSystemAudioEnabled = false
    private(set) var isMicrophoneMuted = false
    private(set) var sessionStartedAt: Date?
    private(set) var overlayPresentation: OverlayPresentation = .hidden
    /// Every meeting starts in the notch; pulling the overlay out lasts until the meeting ends.
    private(set) var overlayDock: OverlayDock = .notch
    private(set) var aiProviderSelection: AIProvider = AppSettings.aiProvider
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
    /// The summary written as a meeting stops; `stopSummarizing()` cancels it, which also ends
    /// the command-line tool it's waiting on.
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
    /// Scripted overlay states for tuning the notch (`NotchDemoDriver`); detection stays out of the way.
    var isNotchDemoActive = false
    private var notchDemoTask: Task<Void, Never>?
    /// Demo-only stand-ins: there's no saved session to attach context to.
    var notchDemoContext: [URL] = []
    #endif

    private let transcriptMergePauseThreshold: TimeInterval = 3
    /// Meeting audio older than this can't explain a new mic transcript, even if its own transcript is late.
    private let micBleedOverlapWindow: TimeInterval = 4
    /// Longest a mic transcript waits for the meeting-audio transcript it might duplicate.
    private let micHoldDuration: TimeInterval = 5
    /// Matches `WhisperSegmenter`'s end-of-speech silence: quiet this long means the utterance is over.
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

    var aiProvider: AIProvider {
        aiProviderSelection
    }

    func setAIProvider(_ provider: AIProvider) {
        aiProviderSelection = provider
        AppSettings.aiProvider = provider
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

    /// Pulls the overlay out of the notch into the floating panel, e.g. to type a follow-up.
    func popOutOverlay() {
        guard overlayDock == .notch else { return }
        overlayPresentation = .expanded
        OverlayPanelController.shared.popOut()
    }

    /// Flies the floating overlay back into the notch.
    func dockOverlay() {
        guard overlayDock == .floating else { return }
        overlayPresentation = .expanded
        OverlayPanelController.shared.dockOverlay()
    }

    /// The main window was dragged into the notch: it's sucked in, and the notch opens over it
    /// on the meeting, or on "Ready to record" when there isn't one.
    func dockMainWindowIntoNotch() {
        guard state != .summarizing else { return }
        overlayDock = .notch
        overlayPresentation = .expanded
        // It holds the main window now, so a call that ends doesn't close it.
        overlayShownForPrompt = false
        OverlayPanelController.shared.dockMainWindow()
    }

    /// The main window came back out of the idle notch, which closes behind it. Like hiding
    /// the overlay, that answers a call prompt with "not now".
    func mainWindowLeftNotch() {
        if let detectedMeetingPrompt {
            suppress(detectedMeetingPrompt.source)
            self.detectedMeetingPrompt = nil
        }
        overlayShownForPrompt = false
        overlayPresentation = .hidden
    }

    /// Records where the overlay ended up. Called by `OverlayPanelController` as its handoff
    /// animations finish, so menus and toolbars always match what's on screen.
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
        activeQuestionImages = []
        pendingQuestionImages = []
        activeAnswer = nil
        overlayQAMessages = []
        clearAskedQuestion()
        isAutoAnswerOn = AppSettings.autoAnswerQuestions
        lastAutoAnswerAt = nil
        autoAnswerConversationID = nil
        overlayQAConversationID = UUID()
        partialMessageIDs.removeAll()
        lastFinalTranscriptAt.removeAll()
        pausedAt = nil
        accumulatedPausedDuration = 0

        guard aiService.isAvailable else {
            errorMessage = aiService.availabilityMessage
                ?? "Configure \(aiService.provider.label) in Settings before starting a meeting."
            return
        }

        guard await requestMicrophonePermission() else {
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

            if overlayDock == .floating, OverlayPanelController.shared.isFloatingVisible {
                // Started from a popped-out prompt: meetings always start in the notch.
                MainWindowController.shared.hideMainWindow()
                OverlayPanelController.shared.dockOverlay()
            } else {
                overlayDock = .notch
                // The main window pours up into the notch, which opens into the overlay.
                OverlayPanelController.shared.showAbsorbingMainWindow()
            }
            OverlayPanelController.shared.updateForPresentation(.expanded)

            // The share picker opens once the window is in the notch, with the notch panel as
            // its key window (`prepareForContentSharingPicker`). Opening it first left the
            // pointer wherever the picked window was, often another display, and the genie
            // was skipped. The window must be ordered out before the picker opens, not while
            // it's up, or the picker cancels itself.
            if AppSettings.captureMeetingAudioByDefault {
                await OverlayPanelController.shared.settleMainWindowIntoNotch()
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
        router.onMicBuffer = { buffer in
            recorder.write(buffer, from: .mic)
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
            finalizePartialMessage(for: .me)
            removeCaption(for: .me)
        }
    }

    /// When the last bookmark was made, so the overlay and notch can show it took.
    private(set) var lastBookmarkAt: Date?

    /// Marks this moment of the call (the bookmark in the overlay or notch, or its hot key),
    /// with what was being said, shown in the meeting's transcript.
    func addBookmark() {
        guard state == .recording || state == .paused, let session = currentSession else { return }
        let spoken = liveCaptions.last(where: { !$0.text.isEmpty })?.text
            ?? chatMessages.last(where: { $0.kind == .transcript && !$0.text.isEmpty })?.text
        session.addBookmark(context: spoken)
        lastBookmarkAt = .now
        noteRecordingActivity()
    }

    func pauseMeeting() async {
        guard state == .recording else { return }

        await audioCaptureService.pause()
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
        await transcriptionService.stop()
        await audioRecorder.finishRun()
        releaseHeldMicFinals()
        clearAskedQuestion()

        overlayPresentation = .hidden
        // The overlay pours back out into the main window. Reads the dock before it's reset.
        OverlayPanelController.shared.hideIntoMainWindow()
        overlayDock = .notch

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
        if isNotchDemoActive { return }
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
        activeQuestionImages = []
        isAwaitingAnswer = false
    }

    // MARK: - Context

    /// Files and folders the AI may read for the meeting being recorded, saved with it.
    var contextItems: [URL] {
        #if DEBUG
        if currentSession == nil, !notchDemoContext.isEmpty { return notchDemoContext }
        #endif
        return currentSession?.contextItems ?? []
    }

    func addContext() async {
        guard let session = currentSession else { return }
        noteRecordingActivity()
        let urls = await ContextPicker.pick()
        noteRecordingActivity()
        session.addContext(urls)
    }

    /// Files and folders dropped on the overlay or the notch.
    func addContext(_ urls: [URL]) {
        guard let session = currentSession, !urls.isEmpty else { return }
        session.addContext(urls)
        noteRecordingActivity()
    }

    func requestComposer() {
        composeRequest += 1
    }

    /// A drop on the floating overlay or the notch: images go with the next question, files and
    /// folders are attached to the meeting. Dropped while idle, it starts a recording first (with
    /// the usual share picker) and attaches to that. The question field opens, then the chips
    /// pop into it.
    func attachDropped(_ dropped: DroppedAttachments) async {
        guard !dropped.isEmpty else { return }
        if state == .idle {
            await startMeeting()
        }
        guard isMeetingActive else { return }
        requestComposer()
        try? await Task.sleep(for: .milliseconds(160))
        withAnimation(AttachmentMotion.pop) {
            pendingQuestionImages.append(contentsOf: dropped.images)
            addContext(dropped.contextItems)
        }
    }

    /// Whether a drop would be taken now: during a recording, or while idle (it starts one).
    var canTakeDrop: Bool {
        isMeetingActive || (state == .idle && !isStartingMeeting)
    }

    func removeContext(_ url: URL) {
        #if DEBUG
        notchDemoContext.removeAll { $0 == url }
        #endif
        currentSession?.removeContext(url)
        noteRecordingActivity()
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
        activeQuestionImages = []
        activeAnswer = messages.last?.kind == .assistantAnswer ? messages.last?.text : nil
        if overlayPresentation == .hidden {
            showOverlay()
        }
    }

    // MARK: - Questions asked of the user

    /// A question the other side just asked, offered in the overlay and the notch with an Answer
    /// button (or answered on its own in auto-answer mode). Its text is someone else's words:
    /// shown to the user, never put in the instruction to the AI.
    struct AskedQuestion: Equatable {
        let id: UUID
        var text: String
        let askedAt: Date
    }

    private(set) var askedQuestion: AskedQuestion?
    /// Answers each detected question without a click. Starts from the setting each meeting;
    /// the Auto chip flips it for this call.
    private(set) var isAutoAnswerOn = AppSettings.autoAnswerQuestions
    private var autoAnswerTask: Task<Void, Never>?
    private var askedQuestionExpiryTask: Task<Void, Never>?
    private var lastAutoAnswerAt: Date?
    /// The overlay conversation an automatic answer is being written into, so a newer question
    /// can replace it but never a question the user asked themselves.
    private var autoAnswerConversationID: UUID?
    /// Words the user has said since the question: answering it out loud clears the card.
    private var wordsSpokenSinceQuestion = 0

    private static let askedQuestionLifetime: TimeInterval = 60
    private static let answeredAloudWordCount = 20
    /// After the other side's last words, so a question still being said isn't answered half heard.
    private static let autoAnswerGrace: Duration = .milliseconds(1500)
    private static let autoAnswerMinimumInterval: TimeInterval = 10

    func setAutoAnswer(_ isOn: Bool) {
        isAutoAnswerOn = isOn
        noteRecordingActivity()
        if isOn { scheduleAutoAnswer() } else { autoAnswerTask?.cancel() }
    }

    private var isAutoAnswerInFlight: Bool {
        isAwaitingAnswer && autoAnswerConversationID == overlayQAConversationID
    }

    /// Whether the Answer button (or its hot key) can answer now: nothing else is being answered,
    /// except an automatic answer, which a newer question may replace.
    var canAnswerAskedQuestion: Bool {
        state == .recording || state == .paused ? (!isAwaitingAnswer || isAutoAnswerInFlight) : false
    }

    /// Answers the question the other side asked: the detected one, or else their last turn.
    /// The AI gets a fixed instruction pointing at the transcript; the question's words are
    /// only shown, because anyone on the call can say anything.
    func answerAskedQuestion(automatic: Bool = false) async {
        guard isMeetingActive, canAnswerAskedQuestion else { return }
        let quote = askedQuestion?.text
            ?? chatMessages.last(where: { $0.kind == .transcript && $0.sender == .other && !$0.text.isEmpty })?.text
        guard quote != nil || !automatic else { return }
        if isAwaitingAnswer {
            // Only an automatic answer gets here: the newer question wins.
            dismissActiveAnswer()
        }
        clearAskedQuestion()
        if overlayPresentation == .hidden {
            showOverlay()
        }
        if automatic { lastAutoAnswerAt = .now }
        let conversationID = overlayQAConversationID
        autoAnswerConversationID = automatic ? conversationID : nil
        await askQuestion(
            OverlayQuickPrompt.answerTheirQuestionLabel,
            instruction: OverlayQuickPrompt.answerTheirQuestion,
            shownAs: quote.map { "“\(Self.shortened($0))”" }
        )
    }

    func dismissAskedQuestion() {
        clearAskedQuestion()
    }

    private func clearAskedQuestion() {
        askedQuestion = nil
        autoAnswerTask?.cancel()
        askedQuestionExpiryTask?.cancel()
    }

    private static func shortened(_ text: String) -> String {
        text.count > 160 ? "…" + text.suffix(159) : text
    }

    /// Called with the other side's whole turn so far (finals merged within 3 s), after each final.
    private func noteOtherSpeakerTurn(_ turn: String) {
        if let question = QuestionDetector.question(in: turn) {
            if var asked = askedQuestion,
               question == asked.text || question.hasPrefix(asked.text) || asked.text.hasSuffix(question) {
                // The same question, maybe heard more of it.
                asked.text = question.count > asked.text.count ? question : asked.text
                askedQuestion = asked
            } else {
                askedQuestion = AskedQuestion(id: UUID(), text: question, askedAt: .now)
                wordsSpokenSinceQuestion = 0
                scheduleAskedQuestionExpiry()
            }
        }
        // More words from them push the auto answer back until they've finished.
        scheduleAutoAnswer()
    }

    private func noteOwnSpeech(_ text: String) {
        guard askedQuestion != nil else { return }
        wordsSpokenSinceQuestion += text.split(whereSeparator: \.isWhitespace).count
        if wordsSpokenSinceQuestion >= Self.answeredAloudWordCount {
            clearAskedQuestion()
        }
    }

    private func scheduleAskedQuestionExpiry() {
        askedQuestionExpiryTask?.cancel()
        guard let id = askedQuestion?.id else { return }
        askedQuestionExpiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.askedQuestionLifetime))
            guard let self, !Task.isCancelled, askedQuestion?.id == id else { return }
            clearAskedQuestion()
        }
    }

    private func scheduleAutoAnswer() {
        autoAnswerTask?.cancel()
        guard isAutoAnswerOn, let id = askedQuestion?.id else { return }
        autoAnswerTask = Task { [weak self] in
            try? await Task.sleep(for: Self.autoAnswerGrace)
            // Waits while they're still talking, a question the user asked is being answered,
            // or the last automatic answer was moments ago; the expiry ends the wait.
            while let self, !Task.isCancelled, askedQuestion?.id == id {
                let otherIsSpeaking = liveCaptions.contains { $0.speaker == .other && !$0.text.isEmpty }
                let tooSoon = lastAutoAnswerAt.map { Date.now.timeIntervalSince($0) < Self.autoAnswerMinimumInterval } ?? false
                // Hidden means the user put the overlay away: the card waits for them instead.
                if state == .recording, !otherIsSpeaking, !tooSoon, canAnswerAskedQuestion,
                   overlayPresentation != .hidden, !isCapturingScreen {
                    // Not awaited here: answering clears the card, which cancels this task,
                    // and that would cancel the AI request with it.
                    Task { await self.answerAskedQuestion(automatic: true) }
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    func askQuestion(
        _ text: String,
        images: [ChatImageAttachment] = [],
        instruction: String? = nil,
        shownAs: String? = nil
    ) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty, isMeetingActive else { return }
        noteRecordingActivity()

        let question = trimmed.isEmpty
            ? (images.count > 1
                ? "What can you tell me about these images?"
                : "What can you tell me about this image?")
            : trimmed
        if instruction == nil {
            autoAnswerConversationID = nil
        }

        let conversationID = overlayQAConversationID
        let conversationHistory = MeetingContextBuilder.conversationHistoryText(from: overlayQAMessages)
        let askedSession = currentSession
        let askedAt = Date.now
        let userMessage = ChatMessage(
            kind: .userQuestion,
            sender: .user,
            text: question,
            imageAttachments: images
        )
        chatMessages.append(userMessage)
        overlayQAMessages.append(userMessage)
        activeQuestion = shownAs ?? question
        activeQuestionImages = images
        activeAnswer = nil

        let context = askedSession?.existingContextItems ?? []
        let needsTools = !images.isEmpty || !context.isEmpty
        if needsTools, aiService.toolAgent == nil {
            let message = AIService.toolsUnavailableMessage(images: !images.isEmpty)
            errorMessage = message
            appendOverlayAnswer(message, conversationID: conversationID)
            return
        }

        guard aiService.isAvailable || needsTools else {
            let message = aiService.availabilityMessage
                ?? "Configure \(aiService.provider.label) in Settings before asking questions."
            errorMessage = message
            appendOverlayAnswer(message, conversationID: conversationID)
            return
        }

        isAwaitingAnswer = true

        do {
            let transcript = transcriptContext()
            let answer = try await aiService.answerQuestion(
                transcript: transcript,
                question: instruction ?? question,
                images: images,
                context: context,
                conversationHistory: conversationHistory,
                duringCall: true
            ) { [weak self] partial in
                // Shown as it's written; `isAwaitingAnswer` stays on until the final answer is saved.
                // Empty when a fallback AI takes over: back to "Thinking…".
                guard let self, conversationID == overlayQAConversationID, isAwaitingAnswer else { return }
                activeAnswer = partial.isEmpty ? nil : partial
            }
            // Saved even if the overlay chat was closed meanwhile, so it shows in the meeting's history.
            askedSession?.appendQAExchange(
                question: question,
                askedAt: askedAt,
                imageCount: images.count,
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

    /// Captures the display shared for meeting audio, opening the share picker first if there
    /// isn't one yet, or if the shared display isn't the screen the user is on. Failures are shown in the overlay chat and return nil.
    func captureScreenForQuestion() async -> ChatImageAttachment? {
        guard state == .recording, !isAwaitingAnswer, !isCapturingScreen else { return nil }
        isCapturingScreen = true
        defer { isCapturingScreen = false }
        noteRecordingActivity()

        // Read before any picker can move the pointer: the screen the user clicked from.
        let targetDisplayID = DisplayLocator.displayUnderPointer()

        if !audioCaptureService.canCaptureScreenshot {
            await enableSystemAudio()
            guard audioCaptureService.canCaptureScreenshot else {
                showScreenCaptureFailure("Choose a display in the share picker so Meets can capture your screen.")
                return nil
            }
        } else if let targetDisplayID,
                  let capturedDisplayID = audioCaptureService.capturedDisplayID,
                  capturedDisplayID != targetDisplayID {
            // The stream only covers the display picked for meeting audio, and another display
            // can't be captured without the picker's approval. Ask to switch it to this screen.
            isPickingSystemAudio = true
            prepareForContentSharingPicker()
            do {
                try await audioCaptureService.changeCapturedDisplayViaPicker()
            } catch {
                isPickingSystemAudio = false
                noteRecordingActivity()
                showScreenCaptureFailure(
                    "Meets can only capture the display shared for meeting audio. Choose this screen in the share picker to capture it."
                )
                return nil
            }
            isPickingSystemAudio = false
            noteRecordingActivity()
        }

        OverlayPanelController.shared.setHiddenForCapture(true)
        defer { OverlayPanelController.shared.setHiddenForCapture(false) }
        // Give the window server time to redraw without the overlay or the share picker.
        try? await Task.sleep(for: .milliseconds(150))

        do {
            let image = try await audioCaptureService.captureScreenshot()
            guard let attachment = ClipboardImageReader.attachment(from: image) else {
                showScreenCaptureFailure("Couldn't process the screenshot.")
                return nil
            }
            return attachment
        } catch {
            showScreenCaptureFailure("Couldn't capture your screen: \(error.localizedDescription)")
            return nil
        }
    }

    private func showScreenCaptureFailure(_ message: String) {
        let question = "Ask about my screen"
        let userMessage = ChatMessage(kind: .userQuestion, sender: .user, text: question)
        chatMessages.append(userMessage)
        overlayQAMessages.append(userMessage)
        activeQuestion = question
        activeQuestionImages = []
        activeAnswer = nil
        appendOverlayAnswer(message, conversationID: overlayQAConversationID)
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

        switch speaker {
        case .other:
            if let index = lastFinalizedTranscriptIndex(for: .other) {
                noteOtherSpeakerTurn(chatMessages[index].text)
            }
        case .me:
            noteOwnSpeech(text)
        }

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

    /// Stops the summary a stopping meeting is writing. The meeting is kept as it is, with its
    /// earlier summary if it had one; it can be summarized again from its page.
    func stopSummarizing() {
        summaryTask?.cancel()
    }

    private func generateSummary(for session: MeetingSession) async {
        guard let modelContext else { return }

        guard !MeetingContextBuilder.transcriptText(for: session).isEmpty else { return }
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
// MARK: - Notch demo

extension SessionManager {
    private static let notchDemoAnswer =
        "Confirm the scope out loud: \"So release one is sign-in and billing, and platform owns the migration.\" "
        + "Then ask who signs off on the billing cutover date, since nobody has claimed it yet."

    /// Puts the overlay into a scripted state without audio, the store or the AI tools, so the
    /// notch can be recorded and tuned. Driven by `NotchDemoDriver`.
    func debugApplyNotchDemo(_ step: String) {
        switch step {
        case "idle", "detected":
            notchDemoTask?.cancel()
            resetNotchDemoTranscript()
            state = .idle
            sessionStartedAt = nil
            errorMessage = nil
            detectedMeetingPrompt = step == "detected"
                ? DetectedMeeting(source: .otherApp(bundleID: "us.zoom.xos"), name: "Zoom", isConfirmedMeeting: true)
                : nil
            showOverlay()
        case "recording":
            notchDemoTask?.cancel()
            resetNotchDemoTranscript()
            detectedMeetingPrompt = nil
            state = .recording
            sessionStartedAt = Date().addingTimeInterval(-754)
            if overlayPresentation == .hidden {
                showOverlay()
            }
        case "speak":
            playNotchDemoSpeech(
                "Thanks everyone for joining. Before we get into the roadmap, can we agree on what ships in the first release and who owns the migration?",
                speaker: .other
            )
        case "speakMe":
            playNotchDemoSpeech(
                "I think the migration should stay with the platform team, and we keep the release scoped to sign-in and billing.",
                speaker: .me
            )
        case "final":
            notchDemoTask?.cancel()
            finalizeNotchDemoCaptions()
        case "question":
            // The card a question from the other side raises; "noQuestion" takes it away.
            askedQuestion = AskedQuestion(
                id: UUID(),
                text: "How long do you think the migration will take?",
                askedAt: .now
            )
        case "noQuestion":
            askedQuestion = nil
        case "ask":
            activeQuestion = OverlayQuickPrompt.whatToSay
            activeQuestionImages = []
            activeAnswer = nil
            isAwaitingAnswer = true
        case "answer":
            notchDemoTask?.cancel()
            isAwaitingAnswer = false
            activeAnswer = Self.notchDemoAnswer
        case "askAI":
            // The real AI path (fallback, streaming, live model) on a canned transcript. Nothing is
            // saved. Launch with `-claudeModel x -claudeLiveModel x` to make Claude fail.
            notchDemoTask?.cancel()
            activeQuestion = OverlayQuickPrompt.whatToSay
            activeAnswer = nil
            isAwaitingAnswer = true
            notchDemoTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let started = Date.now
                let answer: String
                do {
                    answer = try await aiService.answerQuestion(
                        transcript: "[Speaker] Can we agree on what ships in the first release and who owns the billing migration?\n[You] I think platform should own the migration.",
                        question: OverlayQuickPrompt.whatToSay,
                        duringCall: true
                    ) { [weak self] partial in
                        guard let self, isAwaitingAnswer else { return }
                        activeAnswer = partial.isEmpty ? nil : partial
                    }
                } catch {
                    answer = "Error: \(error.localizedDescription)"
                }
                NSLog("MeetlyDemo askAI %.2fs by %@: %@", Date.now.timeIntervalSince(started), aiService.lastAnsweredBy?.label ?? "none", answer)
                activeAnswer = answer
                isAwaitingAnswer = false
            }
        case "answerStream":
            // Writes the answer a few words at a time, at the pace Claude streams it, with
            // `isAwaitingAnswer` on until the end like a real streamed answer.
            notchDemoTask?.cancel()
            activeAnswer = nil
            isAwaitingAnswer = true
            let words = Self.notchDemoAnswer.split(separator: " ")
            notchDemoTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                for count in stride(from: 3, through: words.count + 2, by: 3) {
                    guard let self, !Task.isCancelled else { return }
                    activeAnswer = words.prefix(count).joined(separator: " ")
                    try? await Task.sleep(for: .milliseconds(70))
                }
                guard let self, !Task.isCancelled else { return }
                activeAnswer = Self.notchDemoAnswer
                isAwaitingAnswer = false
            }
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
        case "windowToNotch":
            // A meeting starting from the main window: it's sucked up into the notch.
            notchDemoTask?.cancel()
            resetNotchDemoTranscript()
            detectedMeetingPrompt = nil
            state = .recording
            sessionStartedAt = Date().addingTimeInterval(-754)
            overlayPresentation = .expanded
            overlayDock = .notch
            OverlayPanelController.shared.showAbsorbingMainWindow()
        case "notchToWindow":
            // The meeting stopping: the main window pours back out of the notch.
            notchDemoTask?.cancel()
            overlayPresentation = .hidden
            OverlayPanelController.shared.hideIntoMainWindow()
            overlayDock = .notch
            resetNotchDemoTranscript()
            state = .idle
            sessionStartedAt = nil
        case "windowDock":
            // The main window dropped on the notch, as if dragged there by its title bar.
            dockMainWindowIntoNotch()
        case "dropNear", "dropOver", "dropEnd":
            // A file dragged toward the notch, then over it, then away (no real drag).
            OverlayPanelController.shared.notch.debugDropStage =
                step == "dropNear" ? .near : step == "dropOver" ? .over : NotchModel.DropStage.none
        case "attach":
            // As if two files and a screenshot were dropped: the field opens with chips above it.
            let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            withAnimation(AttachmentMotion.pop) {
                notchDemoContext = [root.appending(path: "CLAUDE.md"), root.appending(path: "design")]
                if let icon = NSImage(named: NSImage.applicationIconName),
                   let cg = icon.cgImage(forProposedRect: nil, context: nil, hints: nil),
                   let image = ClipboardImageReader.attachment(from: cg) {
                    pendingQuestionImages = [image]
                }
            }
            requestComposer()
        case "detach":
            withAnimation(AttachmentMotion.pop) {
                notchDemoContext = []
                pendingQuestionImages = []
            }
        case "popOut":
            popOutOverlay()
        case "dock":
            dockOverlay()
        case "tearOff":
            // Pulled down and out of the notch, held a moment, let go: it comes out.
            OverlayPanelController.shared.notch.debugScriptedPull([
                (0, .zero), (0.7, CGSize(width: 80, height: 260)), (1.0, CGSize(width: 80, height: 260)),
            ])
        case "tearHold":
            // Held still right where the notch gave way, then pulled out: it must still be drawn.
            OverlayPanelController.shared.notch.debugScriptedPull([
                (0, .zero), (0.1, CGSize(width: 0, height: 28.2)), (0.75, CGSize(width: 0, height: 28.2)),
                (1.35, CGSize(width: 60, height: 260)), (1.6, CGSize(width: 60, height: 260)),
            ])
        case "tearFlick":
            // A quick flick down: it comes out with the throw.
            OverlayPanelController.shared.notch.debugScriptedPull([
                (0, .zero), (0.08, CGSize(width: 0, height: 70)),
            ])
        case "tearCancel":
            // Pulled a little, held, let go: it's swallowed back and the notch reopens.
            OverlayPanelController.shared.notch.debugScriptedPull([
                (0, .zero), (0.6, CGSize(width: 10, height: 75)), (1.0, CGSize(width: 10, height: 75)),
            ])
        case "tearBack":
            // Pulled partway, pushed back up, let go: it goes back in as it's pushed.
            OverlayPanelController.shared.notch.debugScriptedPull([
                (0, .zero), (0.5, CGSize(width: 0, height: 120)), (0.8, CGSize(width: 0, height: 120)),
                (1.3, CGSize(width: 0, height: 10)), (1.5, CGSize(width: 0, height: 10)),
            ])
        case "picker":
            // The real share-picker path a meeting start takes with the main window hidden, so
            // the overlay (here, the notch) has to be the picker's key window. Records nothing.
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
            notchDemoTask?.cancel()
            hideOverlay()
            resetNotchDemoTranscript()
            state = .idle
            sessionStartedAt = nil
        default:
            break
        }
    }

    private func playNotchDemoSpeech(_ text: String, speaker: ChatMessageSender) {
        notchDemoTask?.cancel()
        finalizeNotchDemoCaptions()
        notchDemoTask = Task { @MainActor [weak self] in
            let words = text.split(separator: " ")
            for count in 1...words.count {
                try? await Task.sleep(for: .milliseconds(170))
                guard let self, !Task.isCancelled else { return }
                self.showCaption(words.prefix(count).joined(separator: " "), for: speaker)
            }
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, !Task.isCancelled else { return }
            self.finalizeNotchDemoCaptions()
        }
    }

    private func finalizeNotchDemoCaptions() {
        for caption in liveCaptions {
            chatMessages.append(ChatMessage(kind: .transcript, sender: caption.speaker, text: caption.text))
        }
        liveCaptions = []
    }

    private func resetNotchDemoTranscript() {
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
