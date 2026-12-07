import SwiftUI

/// The floating overlay's AI chat, in its own panel beside the transcript so an answer never
/// covers the captions. Slides out from under the panel's edge (`OverlayChatDrawer`).
struct OverlayChatSidebar<Composer: View>: View {
    var sessionManager: SessionManager
    /// The transcript panel's height: the chat is at least as tall, so the two line up.
    let minHeight: CGFloat
    let isComposing: Bool
    let onClose: () -> Void
    let onFollowUp: () -> Void
    @ViewBuilder let composer: () -> Composer

    @State private var threadHeight: CGFloat = 0
    @State private var headerHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0

    /// Everything but the thread, dividers included.
    private var chromeHeight: CGFloat { headerHeight + footerHeight + 2 }

    private static var answerID: String { "sidebar-answer" }

    /// Earlier questions and answers; the latest question and its answer show below them.
    private var priorMessages: [ChatMessage] {
        let messages = sessionManager.overlayQAMessages
        return Array(messages.dropLast(sessionManager.isAwaitingAnswer ? 1 : 2))
    }

    private var scrollHeight: CGFloat {
        let lower = max(minHeight - chromeHeight, 60)
        let upper = max(OverlayGlassStyle.sidebarMaxHeight - chromeHeight, lower)
        return min(max(threadHeight, lower), upper)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            Divider().opacity(0.25)
            thread
            Divider().opacity(0.15)
            footer
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
        }
        .frame(width: OverlayGlassStyle.sidebarWidth)
        .overlayGlassPanel()
        .animation(OverlayGlassStyle.resizeAnimation, value: scrollHeight)
        .animation(OverlayGlassStyle.resizeAnimation, value: isComposing)
    }

    private var header: some View {
        HStack(spacing: 7) {
            Image(systemName: "sparkles")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("Ask AI")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help("Close chat")
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
    }

    private var thread: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(priorMessages) { message in
                        if message.kind == .userQuestion {
                            questionBubble(message.text, images: message.imageAttachments)
                        } else {
                            answerText(message.text, isCurrent: false)
                        }
                    }
                    if let question = sessionManager.activeQuestion {
                        questionBubble(question, images: sessionManager.activeQuestionImages)
                    }
                    // A streamed answer shows as it's written, while the question still awaits it.
                    if sessionManager.isAwaitingAnswer, sessionManager.activeAnswer == nil {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Thinking…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                        .id(Self.answerID)
                    } else if let answer = sessionManager.activeAnswer {
                        answerText(answer, isCurrent: true)
                            .id(Self.answerID)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if abs(height - threadHeight) > OverlayGlassStyle.resizeThreshold {
                        threadHeight = height
                    }
                }
            }
            .frame(height: scrollHeight)
            .onChange(of: sessionManager.isAwaitingAnswer) { _, awaiting in
                if awaiting { scrollToAnswer(proxy) }
            }
            // Once per answer: a streamed answer changes every few words, and overlapping
            // animated scrolls make the text shake.
            .onChange(of: sessionManager.activeAnswer == nil) { _, isNil in
                if !isNil { scrollToAnswer(proxy) }
            }
            .onAppear { scrollToAnswer(proxy) }
        }
    }

    @ViewBuilder
    private var footer: some View {
        if isComposing {
            composer()
                .transition(.opacity)
        } else {
            Button(action: onFollowUp) {
                HStack(spacing: 7) {
                    Image(systemName: "text.bubble")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Ask a follow-up…")
                        .font(.system(size: 12))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 11)
                .frame(height: 28)
                .background(.quaternary.opacity(0.5), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(NotchPressStyle())
            .disabled(!sessionManager.isMeetingActive)
            .padding(12)
            .transition(.opacity)
        }
    }

    private func questionBubble(_ text: String, images: [ChatImageAttachment]) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !images.isEmpty {
                HStack(spacing: 6) {
                    ForEach(images) { image in
                        ChatImageAttachmentPreview(attachment: image, style: .banner)
                    }
                }
            }
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .textSelection(.enabled)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 36)
    }

    private func answerText(_ text: String, isCurrent: Bool) -> some View {
        Text(text)
            .font(isCurrent ? .body : .callout)
            .foregroundStyle(isCurrent ? .primary : .secondary)
            .lineSpacing(2)
            .multilineTextAlignment(.leading)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func scrollToAnswer(_ proxy: ScrollViewProxy) {
        // Wait a beat for the answer view to join the scroll hierarchy.
        DispatchQueue.main.async {
            withAnimation(OverlayGlassStyle.resizeAnimation) {
                proxy.scrollTo(Self.answerID, anchor: .top)
            }
        }
    }
}

/// Holds the chat beside the panel on one side. Clipped at the panel's edge, so the chat slides
/// out from under the panel instead of fading in.
struct OverlayChatDrawer<Content: View>: View {
    let edge: HorizontalEdge
    let isOpen: Bool
    @ViewBuilder let content: () -> Content

    /// Kept while it slides away, so the clip doesn't collapse under it.
    @State private var height: CGFloat = 0

    private var travel: CGFloat {
        OverlayGlassStyle.sidebarWidth + OverlayGlassStyle.sidebarGap
    }

    var body: some View {
        ZStack(alignment: edge == .trailing ? .topTrailing : .topLeading) {
            if isOpen {
                content()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                    // All the way under the panel, gap included.
                    .transition(.offset(x: edge == .trailing ? -travel : travel))
            }
        }
        .frame(
            width: OverlayGlassStyle.sidebarWidth + OverlayGlassStyle.sidebarGap,
            height: height,
            alignment: edge == .trailing ? .topTrailing : .topLeading
        )
        .clipped()
        .allowsHitTesting(isOpen)
    }
}
