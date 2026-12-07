import SwiftUI

struct NotchTranscriptLine: Identifiable, Equatable {
    let id: String
    let sender: ChatMessageSender
    let text: String
    let isLive: Bool
}

/// Earlier lines dimmed on top, the newest line below in a fixed two-line box. The box never
/// changes height as a caption grows, and earlier lines only add height until the slots fill,
/// so the notch holds still while people talk instead of wobbling with every sentence.
struct NotchCaptionStack: View {
    let lines: [NotchTranscriptLine]
    let previousLineSlots: Int

    var body: some View {
        let latest = lines.last
        let previous = Array(lines.dropLast().suffix(previousLineSlots))

        VStack(alignment: .leading, spacing: 5) {
            ForEach(previous) { line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    NotchSpeakerTag(sender: line.sender, isDimmed: true)
                    Text(line.text)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.42))
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let latest {
                    NotchSpeakerTag(sender: latest.sender)
                }
                NotchTeleprompterText(
                    text: latest?.text ?? "Listening…",
                    isPlaceholder: latest == nil
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The whole transcript in a scroll view, newest at the bottom, for when the notch is dragged open.
struct NotchTranscriptHistory: View {
    let lines: [NotchTranscriptLine]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 7) {
                ForEach(lines) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        NotchSpeakerTag(sender: line.sender)
                        Text(line.text)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white.opacity(line.isLive ? 0.96 : 0.78))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .id(line.id)
                }
            }
            .padding(.vertical, 2)
        }
        .defaultScrollAnchor(.bottom)
        .scrollIndicators(.automatic)
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.06)], startPoint: .top, endPoint: .bottom)
        }
    }
}

/// Shows the end of a growing caption: new words push older ones up and out of view.
struct NotchTeleprompterText: View {
    let text: String
    var isPlaceholder = false

    @State private var textHeight: CGFloat = 0
    private let boxHeight: CGFloat = 36

    private var isOverflowing: Bool {
        textHeight > boxHeight + 1
    }

    var body: some View {
        Text(text)
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(.white.opacity(isPlaceholder ? 0.4 : 0.96))
            .lineSpacing(1)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                textHeight = height
            }
            .frame(height: boxHeight, alignment: isOverflowing ? .bottom : .top)
            .clipped()
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: isOverflowing ? .clear : .black, location: 0),
                        .init(color: .black, location: isOverflowing ? 0.3 : 0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
    }
}

struct NotchSpeakerTag: View {
    let sender: ChatMessageSender
    var isDimmed = false

    var body: some View {
        // Names can be long ("Speaker", or one the user typed): one line, cut short.
        Text(sender.label)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color.opacity(isDimmed ? 0.55 : 1))
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(width: 46, alignment: .leading)
    }

    private var color: Color {
        switch sender {
        case .me, .user:
            Color(red: 0.45, green: 0.72, blue: 1.0)
        case .other:
            Color(red: 0.5, green: 0.9, blue: 0.68)
        case .assistant:
            Color(red: 0.8, green: 0.65, blue: 1.0)
        }
    }
}

struct NotchStatusGlyph: View {
    var sessionManager: SessionManager

    var body: some View {
        Group {
            if sessionManager.state == .paused {
                Image(systemName: "pause.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.yellow)
            } else if sessionManager.isMicrophoneMuted {
                Image(systemName: "mic.slash.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.orange)
            } else {
                Image(systemName: "circle.fill")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.red)
                    .symbolEffect(.pulse, options: .repeating)
            }
        }
        .frame(width: 12)
    }
}

struct NotchElapsedTime: View {
    var sessionManager: SessionManager

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            Text(MeetingTimeFormatting.elapsed(sessionManager.sessionElapsedTime))
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.75))
        }
    }
}

struct NotchIconButton: View {
    let systemImage: String
    let help: String
    var tint: Color = .white
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint.opacity(0.9))
                .frame(width: 26, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchPressStyle())
        .notchControl()
        .help(help)
    }
}

struct NotchChip: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(isEnabled ? 0.88 : 0.35))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(.white.opacity(0.1), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(NotchPressStyle())
        .notchControl()
    }
}

/// Presses shrink a touch with a spring, so buttons feel like part of the same material.
struct NotchPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct NotchCapsuleButtonStyle: ButtonStyle {
    let isProminent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            // The notch is always dark, so its ink button is white.
            .foregroundStyle(isProminent ? Color.black : Color.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                isProminent ? Color.white.opacity(0.92) : Color.white.opacity(0.12),
                in: Capsule()
            )
            .contentShape(Capsule())
            .notchControl()
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct NotchCountdownRow: View {
    let deadline: Date
    let reason: String
    let onKeepRecording: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let secondsLeft = max(0, Int(deadline.timeIntervalSince(context.date).rounded(.up)))
                Text("\(reason) Stopping in \(secondsLeft)s")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.7))
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
            Button("Keep recording", action: onKeepRecording)
                .buttonStyle(NotchCapsuleButtonStyle(isProminent: false))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// An answer that grows with its text up to a cap, then scrolls.
/// Earlier turns of the overlay chat above the current answer: questions dim, answers brighter,
/// scrolled to the newest and capped so a long history doesn't push the answer down.
struct NotchChatHistory: View {
    let messages: [ChatMessage]

    @State private var contentHeight: CGFloat = 0
    private let maxHeight: CGFloat = 150

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(messages) { message in
                    let isQuestion = message.kind == .userQuestion
                    Text(message.text)
                        .font(.system(size: isQuestion ? 11.5 : 12))
                        .foregroundStyle(.white.opacity(isQuestion ? 0.5 : 0.75))
                        .lineSpacing(2)
                        .frame(maxWidth: .infinity, alignment: isQuestion ? .trailing : .leading)
                        .multilineTextAlignment(isQuestion ? .trailing : .leading)
                }
                Rectangle()
                    .fill(.white.opacity(0.1))
                    .frame(height: 1)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .defaultScrollAnchor(.bottom)
        .scrollIndicators(.never)
        .frame(height: min(contentHeight, maxHeight))
    }
}

struct NotchAnswerText: View {
    let text: String

    @State private var textHeight: CGFloat = 0
    private let maxHeight: CGFloat = 260

    var body: some View {
        ScrollView {
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.95))
                .lineSpacing(2.5)
                // Not selectable: a drag on the answer pulls the notch off into the floating
                // overlay (which keeps the answer, selectable there) instead of selecting text.
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    textHeight = height
                }
        }
        .scrollIndicators(.automatic)
        .frame(height: min(max(textHeight, 18), maxHeight))
        .animation(OverlayPhysics.Springs.collapse, value: min(textHeight, maxHeight))
    }
}

/// Lets the notch's pointer poll know a control is here, so it shows the pointing hand
/// instead of the drag hand. Works without a `NotchModel` (e.g. in the floating overlay).
private struct NotchControlFrame: ViewModifier {
    @Environment(NotchModel.self) private var model: NotchModel?
    @State private var id = UUID().uuidString

    func body(content: Content) -> some View {
        content
            .pointerStyle(.link)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                model?.controlFrames[id] = frame
            }
            .onDisappear { model?.controlFrames[id] = nil }
    }
}

extension View {
    func notchControl() -> some View {
        modifier(NotchControlFrame())
    }
}

/// Bookmarks this moment of the call. The same button in the notch and the floating overlay:
/// icon only, so the chip row keeps its width, and it fills for a moment once marked.
struct BookmarkChip: View {
    let sessionManager: SessionManager
    /// The notch draws on black; the floating overlay on its glass.
    var onNotch = true
    @State private var justMarked = false

    var body: some View {
        Button {
            sessionManager.addBookmark()
        } label: {
            Image(systemName: justMarked ? "bookmark.fill" : "bookmark")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(justMarked ? AppTheme.accent : (onNotch ? .white.opacity(0.88) : .primary))
                .frame(width: 14)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(onNotch ? AnyShapeStyle(.white.opacity(0.1)) : AnyShapeStyle(.quaternary.opacity(0.6)), in: Capsule())
                .contentShape(Capsule())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(NotchPressStyle())
        .notchControl()
        .disabled(!(sessionManager.state == .recording || sessionManager.state == .paused))
        .help(justMarked ? "Bookmarked" : "Bookmark this moment")
        .accessibilityLabel("Bookmark this moment")
        .task(id: sessionManager.lastBookmarkAt) {
            // The chip is made again on every hover: only a bookmark made just now flashes.
            guard let markedAt = sessionManager.lastBookmarkAt else { return }
            let remaining = 1.6 - Date.now.timeIntervalSince(markedAt)
            guard remaining > 0 else { return }
            justMarked = true
            try? await Task.sleep(for: .seconds(remaining))
            justMarked = false
        }
    }
}

/// A question the other side just asked, with a button that answers it, so nothing has to be
/// typed when the user is put on the spot. The same card in the notch and the floating overlay
/// (both always dark). One line tall, so the notch doesn't wobble as the question grows.
struct AskedQuestionCard: View {
    let sessionManager: SessionManager
    let question: SessionManager.AskedQuestion

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "questionmark.bubble")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AppTheme.accent)
            Text("“\(question.text)”")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.8))
                .lineLimit(1)
                .truncationMode(.head)
                .help(question.text)
            Spacer(minLength: 4)
            // Also in auto-answer mode, which may still be waiting for them to finish.
            Button("Answer") {
                Task { await sessionManager.answerAskedQuestion() }
            }
            .buttonStyle(NotchCapsuleButtonStyle(isProminent: true))
            .disabled(!sessionManager.canAnswerAskedQuestion)
            .help("Write an answer you can read out")
            NotchIconButton(systemImage: "xmark", help: "Not a question for me") {
                sessionManager.dismissAskedQuestion()
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}

/// Turns auto-answer on or off for this call: icon only, like the bookmark, lit while on.
struct AutoAnswerChip: View {
    let sessionManager: SessionManager
    /// The notch draws on black; the floating overlay on its glass.
    var onNotch = true

    var body: some View {
        let isOn = sessionManager.isAutoAnswerOn
        Button {
            sessionManager.setAutoAnswer(!isOn)
        } label: {
            Image(systemName: "sparkles")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isOn ? AppTheme.accent : (onNotch ? .white.opacity(0.88) : .primary))
                .frame(width: 14)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    isOn
                        ? AnyShapeStyle(AppTheme.accent.opacity(0.22))
                        : (onNotch ? AnyShapeStyle(.white.opacity(0.1)) : AnyShapeStyle(.quaternary.opacity(0.6))),
                    in: Capsule()
                )
                .contentShape(Capsule())
        }
        .buttonStyle(NotchPressStyle())
        .notchControl()
        .disabled(!sessionManager.isMeetingActive)
        .help(isOn ? "Auto-answer is on: questions you're asked are answered as they come" : "Answer questions you're asked automatically")
        .accessibilityLabel("Auto-answer questions")
        .accessibilityValue(isOn ? "On" : "Off")
    }
}
