import AppKit
import SwiftUI

private struct OverlayContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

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
    @State private var measuredAnswerHeight: CGFloat = 0
    @State private var preferredContentHeight = OverlayGlassStyle.clampContentHeight(
        CGFloat(AppSettings.overlayContentHeight)
    )
    /// After a manual drag, keep the chosen height even if an answer would auto-grow.
    @State private var suppressAnswerAutoGrow = false

    private static let liveSubtitleID = "live-subtitle"
    private static let activeAnswerID = "active-answer"
    private static let scrollBottomThreshold: CGFloat = 20

    private var hasQuestionContext: Bool {
        !sessionManager.overlayQAMessages.isEmpty
            || sessionManager.activeAnswer != nil
            || sessionManager.isAwaitingAnswer
            || sessionManager.activeQuestion != nil
    }

    /// Completed Q&A from earlier in this overlay chat (latest question stays in the banner).
    private var priorConversationMessages: [ChatMessage] {
        let messages = sessionManager.overlayQAMessages
        if sessionManager.isAwaitingAnswer {
            return Array(messages.dropLast())
        }
        return Array(messages.dropLast(2))
    }

    /// User-resized baseline; answers can grow above it unless the user has dragged.
    private var scrollAreaHeight: CGFloat {
        let preferred = OverlayGlassStyle.clampContentHeight(preferredContentHeight)
        guard sessionManager.activeAnswer != nil, !suppressAnswerAutoGrow else {
            return preferred
        }
        return max(preferred, OverlayGlassStyle.answerContentHeight(measured: measuredAnswerHeight))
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
                if let question = sessionManager.activeQuestion {
                    questionBanner(question)
                    Divider().opacity(0.15)
                }
                contentArea
                Divider().opacity(0.15)
                askedQuestionRow
                if isComposing {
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
                            suppressAnswerAutoGrow = true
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
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { motion?.panelHeight = $0 }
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
        .onChange(of: sessionManager.activeAnswer) { _, answer in
            if answer == nil {
                measuredAnswerHeight = 0
            }
            // New or cleared answer: restore persisted size and allow auto-grow again.
            suppressAnswerAutoGrow = false
            preferredContentHeight = OverlayGlassStyle.clampContentHeight(
                CGFloat(AppSettings.overlayContentHeight)
            )
        }
        .animation(OverlayGlassStyle.resizeAnimation, value: isFolded)
        .animation(OverlayGlassStyle.resizeAnimation, value: isComposing)
        .animation(OverlayGlassStyle.resizeAnimation, value: hasQuestionContext)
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

    private func questionBanner(_ question: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if !sessionManager.activeQuestionImages.isEmpty {
                HStack(spacing: 6) {
                    ForEach(sessionManager.activeQuestionImages) { image in
                        ChatImageAttachmentPreview(attachment: image, style: .banner)
                    }
                }
            }

            Text(question)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.quaternary.opacity(0.5), in: Capsule())

            Spacer(minLength: 0)

            Button {
                sessionManager.dismissActiveAnswer()
                cancelComposing()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help("Close chat")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var priorConversation: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(priorConversationMessages) { message in
                VStack(alignment: .leading, spacing: 3) {
                    Text(message.sender.label)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.tertiary)

                    if !message.imageAttachments.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(message.imageAttachments) { image in
                                ChatImageAttachmentPreview(attachment: image, style: .banner)
                            }
                        }
                    }

                    Text(message.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .textSelection(.enabled)
                }
            }

            Divider().opacity(0.2)
        }
    }

    private var finalizedTranscriptMessages: [ChatMessage] {
        sessionManager.chatMessages.filter { $0.kind == .transcript && !$0.isPartial }
    }

    private func contentStack(liveSubtitleID: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if sessionManager.activeAnswer == nil, !sessionManager.isAwaitingAnswer {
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
            }

            Group {
                if hasQuestionContext {
                    VStack(alignment: .leading, spacing: 12) {
                        if !priorConversationMessages.isEmpty {
                            priorConversation
                        }

                        // A streamed answer shows as it's written, while the question is still awaiting it.
                        if sessionManager.isAwaitingAnswer, sessionManager.activeAnswer == nil {
                            HStack(spacing: 10) {
                                ProgressView()
                                    .controlSize(.regular)
                                Text("Thinking…")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 4)
                            .id(Self.activeAnswerID)
                        } else if let answer = sessionManager.activeAnswer {
                            HStack(alignment: .top, spacing: 8) {
                                Text(answer)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineSpacing(2)
                                    .multilineTextAlignment(.leading)
                                    .textSelection(.enabled)
                                Spacer(minLength: 0)
                            }
                            .id(Self.activeAnswerID)
                        }
                    }
                    .background {
                        // Size from the Q&A thread so live captions don't jitter the panel.
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: OverlayContentHeightKey.self,
                                value: proxy.size.height + 24 // content vertical padding
                            )
                        }
                    }
                }

                if !sessionManager.liveCaptions.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        if sessionManager.activeAnswer != nil || sessionManager.isAwaitingAnswer {
                            Divider().opacity(0.2)
                                .padding(.vertical, 4)
                        }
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
                } else if sessionManager.activeAnswer == nil, !sessionManager.isAwaitingAnswer {
                    if sessionManager.state == .paused {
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
            .onPreferenceChange(OverlayContentHeightKey.self) { height in
                updateMeasuredAnswerHeight(height)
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
            .onChange(of: sessionManager.isAwaitingAnswer) { _, awaiting in
                if awaiting {
                    scrollToAnswer(proxy: proxy)
                }
            }
            .onChange(of: sessionManager.activeAnswer) { old, answer in
                if answer != nil {
                    // Once per answer: a streamed answer changes every few words, and overlapping
                    // animated scrolls make the text shake.
                    if old == nil {
                        scrollToAnswer(proxy: proxy)
                    }
                } else if !sessionManager.isAwaitingAnswer {
                    resumeFollowingLive(proxy: proxy)
                }
            }
            .onChange(of: sessionManager.overlayQAMessages.count) { _, _ in
                if sessionManager.isAwaitingAnswer || sessionManager.activeAnswer != nil {
                    scrollToAnswer(proxy: proxy)
                }
            }
            .onChange(of: measuredAnswerHeight) { _, height in
                // Re-anchor after the panel grows so the answer stays in view.
                guard height > 0, sessionManager.activeAnswer != nil else { return }
                scrollToAnswer(proxy: proxy)
            }
            .overlay(alignment: .bottomTrailing) {
                if !isFollowingLive, sessionManager.activeAnswer == nil {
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

    private func updateMeasuredAnswerHeight(_ height: CGFloat) {
        guard sessionManager.activeAnswer != nil,
              height.isFinite,
              height > 0,
              abs(height - measuredAnswerHeight) > OverlayGlassStyle.resizeThreshold
        else { return }
        measuredAnswerHeight = height
    }

    private func scrollToAnswer(proxy: ScrollViewProxy) {
        // Wait a beat for the answer view to join the scroll hierarchy.
        DispatchQueue.main.async {
            withAnimation(OverlayGlassStyle.resizeAnimation) {
                proxy.scrollTo(Self.activeAnswerID, anchor: .top)
            }
        }
    }

    private func resumeFollowingLive(proxy: ScrollViewProxy) {
        isFollowingLive = true
        // Wait for transcript / live subtitle to re-enter the hierarchy after dismiss.
        DispatchQueue.main.async {
            withAnimation(OverlayGlassStyle.resizeAnimation) {
                proxy.scrollTo(Self.liveSubtitleID, anchor: .bottom)
            }
        }
    }

    private func scrollToLiveIfFollowing(proxy: ScrollViewProxy) {
        guard isFollowingLive, sessionManager.activeAnswer == nil else { return }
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
