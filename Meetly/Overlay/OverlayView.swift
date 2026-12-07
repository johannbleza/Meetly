import AppKit
import SwiftUI

struct OverlayView: View {
    @Bindable var sessionManager: SessionManager
    /// Set by `OverlayPanelController` for the tear-off and dock animations.
    @Environment(OverlayMotion.self) private var motion: OverlayMotion?
    @State private var questionText = ""
    @State private var isShowingSettings = false
    /// Something is being dragged over the panel.
    @State private var isDropTargeted = false
    /// The question field stays folded into the "Ask" chip until clicked, like the notch.
    @State private var isComposing = false
    @State private var isFollowingLive = true
    @State private var scrollDistanceFromBottom: CGFloat = 0
    @State private var preferredContentHeight = OverlayGlassStyle.clampContentHeight(
        CGFloat(AppSettings.overlayContentHeight)
    )
    /// The transcript panel's drawn height, which the chat beside it matches.
    @State private var meetingPanelHeight: CGFloat = 0
    @State private var sidebarHeight: CGFloat = 0

    private static let liveSubtitleID = "live-subtitle"
    private static let scrollBottomThreshold: CGFloat = 20

    private var hasQuestionContext: Bool {
        !sessionManager.overlayQAMessages.isEmpty
            || sessionManager.activeAnswer != nil
            || sessionManager.isAwaitingAnswer
            || sessionManager.activeQuestion != nil
    }

    /// The chat opens beside the panel, so the transcript stays in view under an answer.
    private var showsSidebar: Bool {
        hasQuestionContext && !isFolded
    }

    private var sidebarEdge: HorizontalEdge {
        motion?.sidebarEdge ?? .trailing
    }

    /// The transcript area's height, as the user last dragged it.
    private var scrollAreaHeight: CGFloat {
        OverlayGlassStyle.clampContentHeight(preferredContentHeight)
    }

    /// What's drawn across the canvas, for the genie: the panel in the middle, and the chat on
    /// one side of it when it's open. Padded for the shadow.
    private var drawnSpan: ClosedRange<CGFloat> {
        let inset = (OverlayGlassStyle.canvasWidth - OverlayGlassStyle.panelWidth) / 2
        var left = inset
        var right = inset + OverlayGlassStyle.panelWidth
        if showsSidebar, sessionManager.isMeetingActive || motion?.holdsMeetingLayout == true {
            let room = OverlayGlassStyle.sidebarGap + OverlayGlassStyle.sidebarWidth
            if sidebarEdge == .trailing { right += room } else { left -= room }
        }
        return (left - 20)...(right + 20)
    }

    private var isFolded: Bool {
        sessionManager.overlayPresentation == .folded
    }

    var body: some View {
        Group {
            if sessionManager.isMeetingActive || motion?.holdsMeetingLayout == true {
                meetingOverlay
            } else {
                idleOverlay
            }
        }
        .onChange(of: drawnSpan, initial: true) { _, span in
            motion?.drawnX = span
        }
    }

    /// Same prompt as the notch's idle state, on the floating panel. The whole panel drags it.
    private var idleOverlay: some View {
        OverlayIdlePrompt(sessionManager: sessionManager)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background {
                OverlayWindowDragRegion()
            }
            .frame(width: OverlayGlassStyle.panelWidth)
            .fixedSize(horizontal: false, vertical: true)
            .overlayGlassPanel(cornerRadius: Self.idleCornerRadius)
            .modifier(dropTarget(cornerRadius: Self.idleCornerRadius))
            .overlayMotionChrome(motion, cornerRadius: Self.idleCornerRadius)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { motion?.panelHeight = $0 }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                motion?.hitRects = ["panel": frame]
            }
            .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// Rounder than the meeting panel, like the bottom of the notch it came out of.
    private static let idleCornerRadius: CGFloat = 20

    private var meetingOverlay: some View {
        VStack(spacing: 0) {
            OverlayMeetingToolbar(
                sessionManager: sessionManager,
                isShowingSettings: $isShowingSettings,
                isFolded: isFolded,
                onShowHistory: openComposerForFollowUp
            )

            // Outside the foldable area so the countdown stays visible when folded.
            if let deadline = sessionManager.autoStopDeadline {
                autoStopBanner(deadline: deadline, reason: "Call ended.") {
                    sessionManager.keepRecordingAfterCallEnded()
                }
            } else if let deadline = sessionManager.idleStopDeadline {
                autoStopBanner(deadline: deadline, reason: "No speech heard.") {
                    sessionManager.keepRecordingDespiteSilence()
                }
            }

            VStack(spacing: 0) {
                Divider().opacity(0.25)
                contentArea
                Divider().opacity(0.15)
                askedQuestionRow
                // Once a chat is open, the question field moves into it, beside the panel.
                if isComposing, !hasQuestionContext {
                    questionInputBar
                        .padding(.top, 2)
                        .layoutPriority(1)
                        .transition(.opacity)
                } else {
                    actionRow
                        .transition(.opacity)
                }

                if !isFolded {
                    OverlayResizeHandle(
                        currentHeight: { scrollAreaHeight },
                        onHeightChange: { newHeight in
                            preferredContentHeight = newHeight
                            AppSettings.overlayContentHeight = Double(newHeight)
                        }
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: OverlayGlassStyle.resizeHandleHeight)
                    .contentShape(Rectangle())
                }
            }
            .frame(maxHeight: isFolded ? 0 : nil, alignment: .top)
            .clipped()
            .allowsHitTesting(!isFolded)
        }
        .frame(width: OverlayGlassStyle.panelWidth, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .overlayGlassPanel()
        .modifier(dropTarget(cornerRadius: OverlayGlassStyle.cornerRadius))
        .overlayMotionChrome(motion)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { meetingPanelHeight = $0 }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            motion?.hitRects["panel"] = frame
        }
        .overlay(alignment: .topTrailing) { chatDrawer(on: .trailing) }
        .overlay(alignment: .topLeading) { chatDrawer(on: .leading) }
        .onChange(of: max(meetingPanelHeight, showsSidebar ? sidebarHeight : 0), initial: true) { _, height in
            motion?.panelHeight = height
        }
        .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            OverlayPanelController.shared.setImagePasteHandler { [sessionManager] in
                guard !sessionManager.isAwaitingAnswer, sessionManager.isMeetingActive else { return }
                let attachments = ClipboardImageReader.readImages()
                guard !attachments.isEmpty else { return }
                withAnimation(AttachmentMotion.pop) {
                    sessionManager.pendingQuestionImages.append(contentsOf: attachments)
                    isComposing = true
                }
            }
        }
        .onChange(of: sessionManager.composeRequest) {
            if !isComposing { questionText = "" }
            withAnimation(OverlayGlassStyle.resizeAnimation) { isComposing = true }
        }
        .animation(OverlayGlassStyle.resizeAnimation, value: isFolded)
        .animation(OverlayGlassStyle.resizeAnimation, value: isComposing)
        .animation(OverlayPhysics.Springs.content, value: showsSidebar)
        .animation(OverlayPhysics.Springs.content, value: sidebarEdge)
        .animation(OverlayGlassStyle.resizeAnimation, value: scrollAreaHeight)
        .animation(OverlayGlassStyle.resizeAnimation, value: sessionManager.pendingQuestionImages.map(\.id))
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
            pendingImages: $sessionManager.pendingQuestionImages,
            isDisabled: !sessionManager.isMeetingActive,
            isSendBlocked: sessionManager.isAwaitingAnswer,
            contextItems: sessionManager.contextItems,
            onAddContext: { Task { await sessionManager.addContext() } },
            onRemoveContext: sessionManager.removeContext,
            onCancel: cancelComposing,
            focusOnAppear: true
        ) { question, images in
            // The field stays open for follow-ups until it's cancelled or the chat is closed.
            Task { await sessionManager.askQuestion(question, images: images) }
        }
    }

    /// The chat beside the panel, on `edge`: one drawer per side, so moving the panel to the
    /// other edge of the screen slides the chat back in on one side and out on the other.
    private func chatDrawer(on edge: HorizontalEdge) -> some View {
        OverlayChatDrawer(edge: edge, isOpen: showsSidebar && sidebarEdge == edge) {
            OverlayChatSidebar(
                sessionManager: sessionManager,
                minHeight: meetingPanelHeight,
                isComposing: isComposing,
                onClose: {
                    sessionManager.dismissActiveAnswer()
                    cancelComposing()
                },
                onFollowUp: openComposerForFollowUp
            ) {
                questionInputBar
            }
            .padding(edge == .trailing ? .leading : .trailing, OverlayGlassStyle.sidebarGap)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sidebarHeight = $0 }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                motion?.hitRects["sidebar"] = frame
            }
            .onDisappear { motion?.hitRects["sidebar"] = nil }
        }
        // Beside the panel, not over it: its inner edge on the panel's edge.
        .alignmentGuide(edge == .trailing ? .trailing : .leading) { dimensions in
            edge == .trailing ? dimensions[.leading] : dimensions[.trailing]
        }
    }

    private var finalizedTranscriptMessages: [ChatMessage] {
        sessionManager.chatMessages.filter { $0.kind == .transcript && !$0.isPartial }
    }

    /// The transcript, always: the AI chat is in its own panel beside this one.
    private func contentStack(liveSubtitleID: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !finalizedTranscriptMessages.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(finalizedTranscriptMessages) { message in
                        Text("[\(message.sender.label)] \(message.text)")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .id(message.id)
                    }
                }
            } else if !sessionManager.transcriptHistory.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(sessionManager.transcriptHistory.enumerated()), id: \.offset) { index, line in
                        Text(line)
                            .font(.callout)
                            .foregroundStyle(.secondary)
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
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Text(caption.text)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary.opacity(0.85))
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
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var contentArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                contentStack(liveSubtitleID: Self.liveSubtitleID)
            }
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
                    .padding(8)
                }
            }
        }
        .frame(height: scrollAreaHeight)
        .layoutPriority(0)
    }

    private func scrollToLiveIfFollowing(proxy: ScrollViewProxy) {
        guard isFollowingLive else { return }
        // Not animated: captions update too often, and overlapping scrolls make the text shake.
        proxy.scrollTo(Self.liveSubtitleID, anchor: .bottom)
    }

    /// Same chips, in the same order, as the notch's quick actions.
    private var actionRow: some View {
        HStack(spacing: 5) {
            actionButton("Ask", icon: "text.bubble") {
                questionText = ""
                withAnimation(OverlayGlassStyle.resizeAnimation) { isComposing = true }
            }
            actionButton("What to say", icon: "text.quote") {
                askQuickPrompt(OverlayQuickPrompt.whatToSay)
            }
            actionButton("Recap", icon: "arrow.clockwise") {
                askQuickPrompt(OverlayQuickPrompt.recap)
            }
            actionButton("Screen", icon: "camera.viewfinder", action: askAboutScreen)
                .disabled(sessionManager.state != .recording || sessionManager.isCapturingScreen)
                .help("Screenshot your shared display and ask AI about it")
            BookmarkChip(sessionManager: sessionManager, onNotch: false)
            AutoAnswerChip(sessionManager: sessionManager, onNotch: false)
            Spacer(minLength: 0)
        }
        // Six chips only just fit the panel's width: kept tight so no label wraps.
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 12)
    }

    /// A question the other side just asked, above the chips or the question field.
    @ViewBuilder
    private var askedQuestionRow: some View {
        if let asked = sessionManager.askedQuestion {
            AskedQuestionCard(sessionManager: sessionManager, question: asked)
                .padding(.horizontal, 12)
                .padding(.top, 10)
        }
    }

    /// Asks right away and opens the question field, so a follow-up can be typed under the answer.
    private func askQuickPrompt(_ prompt: String) {
        openComposerForFollowUp()
        Task { await sessionManager.askQuestion(prompt) }
    }

    private func openComposerForFollowUp() {
        questionText = ""
        withAnimation(OverlayGlassStyle.resizeAnimation) { isComposing = true }
    }

    private func cancelComposing() {
        questionText = ""
        sessionManager.pendingQuestionImages = []
        withAnimation(OverlayGlassStyle.resizeAnimation) { isComposing = false }
    }

    private var canTakeDrop: Bool {
        sessionManager.canTakeDrop && !(sessionManager.isMeetingActive && isFolded)
    }

    private func dropTarget(cornerRadius: CGFloat) -> OverlayDropTarget {
        OverlayDropTarget(
            isTargeted: dropTargetBinding,
            cornerRadius: cornerRadius,
            startsMeeting: !sessionManager.isMeetingActive,
            onDrop: handleDrop
        )
    }

    /// Only lights up for drops it will take.
    private var dropTargetBinding: Binding<Bool> {
        Binding(
            get: { isDropTargeted },
            set: { isDropTargeted = $0 && canTakeDrop }
        )
    }

    /// Images go with the next question, like a paste; files and folders are attached to the meeting.
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard canTakeDrop else { return false }
        Task {
            let dropped = await DroppedAttachments.load(from: providers)
            guard !dropped.isEmpty else { return }
            if sessionManager.isMeetingActive {
                OverlayPanelController.shared.activateForInput()
            }
            await sessionManager.attachDropped(dropped)
        }
        return true
    }

    /// Sends right away, using anything already typed or pasted in the input bar.
    private func askAboutScreen() {
        Task {
            guard let screenshot = await sessionManager.captureScreenForQuestion() else { return }
            let typed = questionText.trimmingCharacters(in: .whitespacesAndNewlines)
            let question = typed.isEmpty ? OverlayQuickPrompt.screen : typed
            let images = sessionManager.pendingQuestionImages + [screenshot]
            questionText = ""
            sessionManager.pendingQuestionImages = []
            // Opened only now: the capture and the share picker want the panel left alone.
            openComposerForFollowUp()
            await sessionManager.askQuestion(question, images: images)
        }
    }

    private func actionButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(.quaternary.opacity(0.6), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(NotchPressStyle())
        .disabled(sessionManager.isAwaitingAnswer || !sessionManager.isMeetingActive)
    }
}

/// The floating overlay's drop target: the panel leans toward the drag a little, like a Dock
/// icon taking a drop, and shows the same tray as the notch.
private struct OverlayDropTarget: ViewModifier {
    @Binding var isTargeted: Bool
    let cornerRadius: CGFloat
    let startsMeeting: Bool
    let onDrop: ([NSItemProvider]) -> Bool

    func body(content: Content) -> some View {
        content
            .overlay {
                if isTargeted {
                    AttachmentDropHighlight(cornerRadius: cornerRadius, startsMeeting: startsMeeting)
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                }
            }
            .scaleEffect(isTargeted ? 1.015 : 1, anchor: .top)
            .animation(AttachmentMotion.target, value: isTargeted)
            .onDrop(of: DroppedAttachments.acceptedTypes, isTargeted: $isTargeted, perform: onDrop)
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
