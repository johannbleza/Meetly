import AppKit
import SwiftUI

struct OverlayView: View {
    @Bindable var sessionManager: SessionManager
    /// Drawn in the meeting window (`MeetingWindowController`): the same pieces in one column
    /// that fills a real window, instead of the floating panel.
    var isWindow = false
    /// Set by `OverlayPanelController`: what the window needs measured, and the panel width.
    @Environment(OverlayMotion.self) private var motion: OverlayMotion?
    @State private var questionText = ""
    @State private var isShowingSettings = false
    /// Something is being dragged over the panel.
    /// The question field stays folded into the "Ask" chip until clicked.
    @State private var isComposing = false
    @State private var isFollowingLive = true
    @State private var scrollDistanceFromBottom: CGFloat = 0
    @AppStorage(AppSettings.overlayTextScaleKey) private var textScale = 1.0
    @State private var preferredContentHeight = OverlayGlassStyle.clampContentHeight(
        CGFloat(AppSettings.overlayContentHeight)
    )

    private static let liveSubtitleID = "live-subtitle"
    private static let scrollBottomThreshold: CGFloat = 20

    private var hasQuestionContext: Bool {
        !sessionManager.overlayQAMessages.isEmpty
            || sessionManager.activeAnswer != nil
            || sessionManager.isAwaitingAnswer
            || sessionManager.activeQuestion != nil
    }

    /// The answer card leads the panel (answer first), above the captions.
    private var showsAnswerCard: Bool {
        hasQuestionContext && !isFolded
    }

    /// The transcript area's height, as the user last dragged it. Held lower under an answer,
    /// so the card, the captions and the controls still fit the window's fixed canvas.
    private var scrollAreaHeight: CGFloat {
        let height = OverlayGlassStyle.clampContentHeight(preferredContentHeight)
        return showsAnswerCard ? min(height, OverlayGlassStyle.contentMaxHeightUnderAnswer) : height
    }

    private var showsMeetingLayout: Bool {
        sessionManager.isMeetingActive
    }

    /// The meeting panel's width, as the user last dragged its sides. The idle prompt keeps
    /// the default width.
    private var meetingPanelWidth: CGFloat {
        motion?.panelWidth ?? OverlayGlassStyle.panelWidth
    }

    /// What's drawn across the canvas: the panel in the middle. Padded for the shadow.
    private var drawnSpan: ClosedRange<CGFloat> {
        let width = showsMeetingLayout ? meetingPanelWidth : OverlayGlassStyle.panelWidth
        let inset = (OverlayGlassStyle.canvasWidth - width) / 2
        return (inset - 20)...(inset + width + 20)
    }

    private var isFolded: Bool {
        sessionManager.overlayPresentation == .folded
    }

    var body: some View {
        Group {
            if isWindow {
                windowLayout
            } else if showsMeetingLayout {
                meetingOverlay
            } else {
                idleOverlay
            }
        }
        .onChange(of: drawnSpan, initial: true) { _, span in
            motion?.drawnX = span
        }
    }

    /// The prompt before a meeting. The whole panel drags it.
    private var idleOverlay: some View {
        OverlayIdlePrompt(sessionManager: sessionManager)
            .padding(.leading, 14)
            .padding(.trailing, 10)
            .padding(.vertical, 10)
            .background {
                OverlayWindowDragRegion()
            }
            .frame(width: OverlayGlassStyle.panelWidth)
            .fixedSize(horizontal: false, vertical: true)
            .overlayGlassPanel(cornerRadius: Self.idleCornerRadius)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                motion?.hitRects = ["panel": frame]
            }
            .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// Rounder than the meeting panel.
    private static let idleCornerRadius: CGFloat = 18

    private var meetingOverlay: some View {
        VStack(spacing: 0) {
            OverlayMeetingToolbar(
                sessionManager: sessionManager,
                isShowingSettings: $isShowingSettings,
                isFolded: isFolded,
                onShowHistory: openComposerForFollowUp,
                onResetSize: resetPanelSize
            )

            // Outside the foldable area so the countdown stays visible when folded.
            stopBanners

            VStack(spacing: 0) {
                Divider().opacity(0.25)
                // Answer first: the AI's latest help leads, the captions follow under it.
                if showsAnswerCard {
                    // Its own raised card, so the transcript under it never reads as more answer.
                    OverlayAnswerCard(
                        sessionManager: sessionManager,
                        maxAnswerHeight: OverlayGlassStyle.answerMaxHeight,
                        onClose: closeAnswer
                    )
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .padding(.bottom, 2)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                contentArea
                    .frame(height: scrollAreaHeight)
                // One bar; clicking its field opens the question field in its place, which stays
                // open for follow-ups until it's cancelled.
                if isComposing {
                    questionInputBar
                        .layoutPriority(1)
                        .transition(.opacity)
                } else {
                    assistBar
                        .transition(.opacity)
                }
            }
            .frame(maxHeight: isFolded ? 0 : nil, alignment: .top)
            .clipped()
            .allowsHitTesting(!isFolded)
        }
        .frame(width: meetingPanelWidth, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .overlayGlassPanel()
        // Resized like a window, by its sides, bottom and bottom corners; no visible handle.
        .overlayResizeEdges(
            isHeightResizable: !isFolded,
            currentSize: { CGSize(width: meetingPanelWidth, height: scrollAreaHeight) },
            onResize: resizePanel,
            onReset: resetPanelSize
        )
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            motion?.hitRects = ["panel": frame]
        }
        .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: sessionManager.composeRequest) {
            if !isComposing { questionText = "" }
            withAnimation(OverlayGlassStyle.resizeAnimation) { isComposing = true }
        }
        .onChange(of: sessionManager.overlaySizeResetRequest) { resetPanelSize() }
        .animation(OverlayGlassStyle.resizeAnimation, value: isFolded)
        .animation(OverlayGlassStyle.resizeAnimation, value: isComposing)
        .animation(OverlayPhysics.Springs.content, value: showsAnswerCard)
        .animation(OverlayGlassStyle.resizeAnimation, value: scrollAreaHeight)
    }

    /// The meeting window: the toolbar beside the traffic lights, then the overlay's column
    /// (answer card, transcript, ask bar) at a readable width, centered, filling the height.
    /// Never folds; the transcript takes whatever height is left.
    private var windowLayout: some View {
        // The toolbar is the window's own (`MeetingWindowController`); this starts under it.
        VStack(spacing: 0) {
            Divider().opacity(0.25)
            stopBanners
            VStack(spacing: 0) {
                if hasQuestionContext {
                    OverlayAnswerCard(
                        sessionManager: sessionManager,
                        maxAnswerHeight: MeetingWindowStyle.answerMaxHeight,
                        onClose: closeAnswer,
                        answerFontSize: MeetingWindowStyle.answerFontSize
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, 14)
                    .padding(.bottom, 2)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                contentArea
                    .frame(maxHeight: .infinity)
                if isComposing {
                    questionInputBar
                        .layoutPriority(1)
                        .transition(.opacity)
                } else {
                    assistBar
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: MeetingWindowStyle.columnMaxWidth)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: MeetingWindowStyle.background).ignoresSafeArea())
        .onChange(of: sessionManager.composeRequest) {
            if !isComposing { questionText = "" }
            withAnimation(OverlayGlassStyle.resizeAnimation) { isComposing = true }
        }
        .animation(OverlayGlassStyle.resizeAnimation, value: isComposing)
        .animation(OverlayPhysics.Springs.content, value: hasQuestionContext)
    }

    @ViewBuilder
    private var stopBanners: some View {
        if let deadline = sessionManager.autoStopDeadline {
            autoStopBanner(deadline: deadline, reason: "Call ended.") {
                sessionManager.keepRecordingAfterCallEnded()
            }
        } else if let deadline = sessionManager.idleStopDeadline {
            autoStopBanner(deadline: deadline, reason: "No speech heard.") {
                sessionManager.keepRecordingDespiteSilence()
            }
        }
    }

    private func autoStopBanner(
        deadline: Date,
        reason: String,
        onKeepRecording: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let secondsLeft = max(0, Int(deadline.timeIntervalSince(context.date).rounded(.up)))
                Text("\(reason) Stopping in \(secondsLeft)s")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Spacer(minLength: 0)

            Button("Keep recording", action: onKeepRecording)
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var questionInputBar: some View {
        OverlayInputBar(
            text: $questionText,
            isDisabled: !sessionManager.isMeetingActive,
            isSendBlocked: sessionManager.isAwaitingAnswer,
            onCancel: cancelComposing,
            focusOnAppear: true
        ) { question in
            // The field stays open for follow-ups until it's cancelled or the chat is closed.
            Task { await sessionManager.askQuestion(question) }
        }
    }

    private var finalizedTranscriptMessages: [ChatMessage] {
        sessionManager.chatMessages.filter { $0.kind == .transcript && !$0.isPartial }
    }

    /// The settings' text size, kept in range whatever is stored.
    private var scale: CGFloat {
        CGFloat(min(max(textScale, AppSettings.overlayTextScaleRange.lowerBound), AppSettings.overlayTextScaleRange.upperBound))
    }
    private var transcriptFontSize: CGFloat { (isWindow ? MeetingWindowStyle.transcriptFontSize : 13.5) * scale }
    private var speakerFontSize: CGFloat { (isWindow ? MeetingWindowStyle.speakerFontSize : 11) * scale }
    private var liveCaptionFontSize: CGFloat { (isWindow ? MeetingWindowStyle.liveCaptionFontSize : 16) * scale }

    /// The transcript, always: the AI's answer is in its card above it.
    private func contentStack(liveSubtitleID: String) -> some View {
        VStack(alignment: .leading, spacing: isWindow ? 16 : 12) {
            if !finalizedTranscriptMessages.isEmpty {
                VStack(alignment: .leading, spacing: isWindow ? 12 : 8) {
                    ForEach(finalizedTranscriptMessages) { message in
                        // A small muted name, and quieter text than the answer card above.
                        Text("\(Text(message.sender.label).font(.system(size: speakerFontSize, weight: .semibold)).foregroundStyle(message.sender.tagColor))  \(message.text)")
                            .font(.system(size: transcriptFontSize))
                            .lineSpacing(isWindow ? 3 : 1.5)
                            .foregroundStyle(.primary.opacity(0.72))
                            .multilineTextAlignment(.leading)
                            .id(message.id)
                    }
                }
            } else if !sessionManager.transcriptHistory.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(sessionManager.transcriptHistory.enumerated()), id: \.offset) { index, line in
                        Text(line)
                            .font(.system(size: transcriptFontSize))
                            .lineSpacing(1.5)
                            .foregroundStyle(.primary.opacity(0.72))
                            .multilineTextAlignment(.leading)
                            .id("transcript-history-\(index)")
                    }
                }
            }

            Group {
                if !sessionManager.liveCaptions.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(sessionManager.liveCaptions) { caption in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(caption.speaker.label)
                                    .font(.system(size: speakerFontSize, weight: .semibold))
                                    .foregroundStyle(caption.speaker.tagColor)
                                Text(caption.text)
                                    .font(.system(size: liveCaptionFontSize, weight: .medium))
                                    .lineSpacing(isWindow ? 3 : 1.5)
                                    .foregroundStyle(.primary.opacity(0.95))
                                    .multilineTextAlignment(.leading)
                            }
                        }
                    }
                    .transaction { $0.animation = nil }
                    .id(liveSubtitleID)
                } else if sessionManager.state == .paused {
                    Text("Paused")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .id(liveSubtitleID)
                } else if !finalizedTranscriptMessages.isEmpty {
                    // No "Listening…" between utterances: it would flicker on every pause.
                    Color.clear
                        .frame(height: 1)
                        .id(liveSubtitleID)
                } else {
                    Text("Listening…")
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                        .id(liveSubtitleID)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, isWindow ? 22 : 14)
        .padding(.vertical, 12)
    }

    private var contentArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                contentStack(liveSubtitleID: Self.liveSubtitleID)
            }
            // The meeting window is tall: a short transcript sits on the ask bar, like a chat,
            // instead of hanging from the top over an empty gap.
            .defaultScrollAnchor(isWindow ? .bottom : nil, for: .alignment)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentSize.height
                    - geometry.contentOffset.y
                    - geometry.containerSize.height
            } action: { _, distanceFromBottom in
                scrollDistanceFromBottom = distanceFromBottom
            }
            .onScrollPhaseChange { _, newPhase in
                let isUserScrolling = newPhase == .interacting || newPhase == .decelerating
                let isAtBottom = scrollDistanceFromBottom <= Self.scrollBottomThreshold
                if isUserScrolling, !isAtBottom {
                    isFollowingLive = false
                }
            }
            .onChange(of: sessionManager.liveCaptions) { _, _ in
                scrollToLiveIfFollowing(proxy: proxy)
            }
            .onChange(of: finalizedTranscriptMessages.count) { _, _ in
                scrollToLiveIfFollowing(proxy: proxy)
            }
            .onAppear { scrollToLiveIfFollowing(proxy: proxy) }
            .overlay(alignment: .bottomTrailing) {
                if !isFollowingLive {
                    Button {
                        isFollowingLive = true
                        withAnimation(OverlayGlassStyle.resizeAnimation) {
                            proxy.scrollTo(Self.liveSubtitleID, anchor: .bottom)
                        }
                    } label: {
                        Label("Jump to live", systemImage: "arrow.down")
                            .font(.caption2)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    // Clear of the scroll bar along the trailing edge.
                    .padding(.bottom, 8)
                    .padding(.trailing, 20)
                }
            }
        }
        .layoutPriority(0)
    }

    private func scrollToLiveIfFollowing(proxy: ScrollViewProxy) {
        guard isFollowingLive else { return }
        // Not animated: captions update too often, and overlapping scrolls make the text shake.
        proxy.scrollTo(Self.liveSubtitleID, anchor: .bottom)
    }

    /// The field, the quick actions and "help me now" in one bar.
    private var assistBar: some View {
        AssistBar(
            sessionManager: sessionManager,
            onAsk: openComposerForFollowUp,
            onRecap: { Task { await sessionManager.askQuestion(OverlayQuickPrompt.recap) } }
        )
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 12)
    }

    private func resizePanel(width: CGFloat?, height: CGFloat?) {
        if let width {
            motion?.panelWidth = width
            AppSettings.overlayWidth = Double(width)
        }
        if let height {
            preferredContentHeight = height
            AppSettings.overlayContentHeight = Double(height)
        }
    }

    /// Back to the default size, around the panel's middle, the way a double-click on a
    /// window's title bar zooms it.
    private func resetPanelSize() {
        withAnimation(OverlayPhysics.Springs.content) {
            motion?.panelWidth = OverlayGlassStyle.panelWidth
            preferredContentHeight = OverlayGlassStyle.contentMaxHeightListening
        }
        AppSettings.overlayWidth = Double(OverlayGlassStyle.panelWidth)
        AppSettings.overlayContentHeight = Double(OverlayGlassStyle.contentMaxHeightListening)
    }

    private func closeAnswer() {
        sessionManager.dismissActiveAnswer()
        cancelComposing()
    }

    private func openComposerForFollowUp() {
        questionText = ""
        withAnimation(OverlayGlassStyle.resizeAnimation) { isComposing = true }
    }

    private func cancelComposing() {
        questionText = ""
        withAnimation(OverlayGlassStyle.resizeAnimation) { isComposing = false }
    }

}

#Preview {
    OverlayView(sessionManager: SessionManager())
        .padding(40)
        .background {
            Image(systemName: "photo")
                .resizable()
                .scaledToFill()
                .opacity(0.3)
        }
}
