import AppKit
import SwiftUI

/// Rewrites the latest answer in the overlay chat. The instruction is fixed: the answer reaches
/// the AI as conversation history, never spliced into the instruction (it came from a transcript).
enum AnswerReshape: CaseIterable, Identifiable {
    case shorter
    case bullets
    case longer

    var id: Self { self }

    var title: String {
        switch self {
        case .shorter: "Shorter"
        case .bullets: "Bullets"
        case .longer: "Longer"
        }
    }

    /// Shown in the chat and saved with the meeting's questions.
    var label: String {
        switch self {
        case .shorter: "Make it shorter"
        case .bullets: "Make it bullet points"
        case .longer: "Make it longer"
        }
    }

    var instruction: String {
        switch self {
        case .shorter:
            "Rewrite your last answer in this conversation much shorter: one or two sentences, same meaning. Reply with only the rewritten answer."
        case .bullets:
            "Rewrite your last answer in this conversation as three to five short bullet points, each starting with \"• \". Reply with only the bullets."
        case .longer:
            "Rewrite your last answer in this conversation with more detail: a fuller answer with a concrete supporting point or example. Reply with only the rewritten answer."
        }
    }
}

/// The AI's latest help, at the top of the overlay, in its own graphite
/// card: the question it answers on one line, the answer in large type under it, and chips that rewrite it. Earlier
/// answers in this chat are a page back (‹ 2 / 4 ›), so the chat never needs a panel of its own.
struct OverlayAnswerCard: View {
    var sessionManager: SessionManager
    /// The answer grows with its text up to this, then scrolls inside the card, so a long
    /// answer never pushes the panel past its canvas.
    let maxAnswerHeight: CGFloat
    let onClose: () -> Void
    /// Larger in the meeting window, which reads like a chat.
    var answerFontSize: CGFloat? = nil

    @AppStorage(AppSettings.overlayTextScaleKey) private var textScale = 1.0

    /// Nil follows the latest answer.
    @State private var page: Int?
    @State private var answerHeight: CGFloat = 0
    @State private var pushEdge: Edge = .bottom

    private struct Exchange: Equatable {
        var question: String
        var answer: String?
    }

    /// The chat as question/answer pairs, oldest first. The last one shows the live question
    /// (a quote, for an answer to their question) and the answer as it streams.
    private var exchanges: [Exchange] {
        var result: [Exchange] = []
        for message in sessionManager.overlayQAMessages {
            switch message.kind {
            case .userQuestion:
                result.append(Exchange(question: message.text, answer: nil))
            case .assistantAnswer:
                if result.isEmpty || result[result.count - 1].answer != nil {
                    result.append(Exchange(question: "", answer: message.text))
                } else {
                    result[result.count - 1].answer = message.text
                }
            case .transcript:
                break
            }
        }
        if result.isEmpty {
            result.append(Exchange(question: "", answer: nil))
        }
        let last = result.count - 1
        if let question = sessionManager.activeQuestion {
            result[last].question = question
        }
        if let answer = sessionManager.activeAnswer {
            result[last].answer = answer
        }
        return result
    }

    var body: some View {
        let exchanges = self.exchanges
        let index = min(page ?? exchanges.count - 1, exchanges.count - 1)
        let isLatest = index == exchanges.count - 1
        let exchange = exchanges[index]
        let isThinking = isLatest && sessionManager.isAwaitingAnswer && exchange.answer == nil

        VStack(alignment: .leading, spacing: 8) {
            header(question: exchange.question, index: index, count: exchanges.count)
            ZStack(alignment: .topLeading) {
                Group {
                    if isThinking {
                        thinking
                    } else {
                        answerBody(exchange.answer ?? "")
                    }
                }
                .id(index)
                .transition(.push(from: pushEdge))
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .clipped()
            if !isThinking {
                chips(answer: exchange.answer ?? "", canReshape: isLatest && !sessionManager.isAwaitingAnswer)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 9)
        .padding(.bottom, 10)
        .background(cardFill, in: cardShape)
        .overlay { cardShape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5) }
        .animation(.spring(duration: 0.4, bounce: 0.08), value: index)
        .animation(.spring(duration: 0.4, bounce: 0.08), value: isThinking)
        .onChange(of: exchanges.count) { oldCount, newCount in
            // A new question: back to the latest, rolling in from below.
            pushEdge = .bottom
            if newCount != oldCount { page = nil }
        }
    }

    // MARK: - Parts

    private func header(question: String, index: Int, count: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
            Text(question.isEmpty ? "Answer" : question)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(secondaryInk)
                .lineLimit(1)
                .truncationMode(.head)
                .help(question)
            Spacer(minLength: 6)
            if count > 1 {
                pager(index: index, count: count)
            }
            iconButton("xmark", help: "Close the answer", action: onClose)
        }
        .frame(height: 20)
    }

    private func pager(index: Int, count: Int) -> some View {
        HStack(spacing: 0) {
            iconButton("chevron.left", help: "Earlier answer") {
                pushEdge = .leading
                page = max(index - 1, 0)
            }
            .disabled(index == 0)
            Text("\(index + 1) / \(count)")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(secondaryInk)
                .contentTransition(.numericText())
            iconButton("chevron.right", help: "Later answer") {
                pushEdge = .trailing
                let next = index + 1
                page = next >= count - 1 ? nil : next
            }
            .disabled(index >= count - 1)
        }
    }

    private var thinking: some View {
        HStack(spacing: 8) {
            Image(systemName: "ellipsis.bubble")
                .font(.system(size: 14, weight: .semibold))
                .symbolEffect(.variableColor.iterative.reversing, options: .repeating)
            Text("Thinking…")
                .font(answerFont)
        }
        .foregroundStyle(secondaryInk)
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func answerBody(_ text: String) -> some View {
        let label = Text(PlainAnswerText.clean(text))
            .font(answerFont)
            .foregroundStyle(primaryInk)
            .lineSpacing(3)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if abs(height - answerHeight) > OverlayGlassStyle.resizeThreshold {
                    answerHeight = height
                }
            }
        ScrollView {
            label.textSelection(.enabled)
        }
        .scrollIndicators(answerHeight > maxAnswerHeight ? .automatic : .never)
        .frame(height: min(max(answerHeight, 20), maxAnswerHeight))
    }

    private func chips(answer: String, canReshape: Bool) -> some View {
        HStack(spacing: 6) {
            if canReshape {
                ForEach(AnswerReshape.allCases) { reshape in
                    Button(reshape.title) {
                        Task { await sessionManager.reshapeAnswer(reshape) }
                    }
                    .buttonStyle(AssistChipStyle())
                    .disabled(!sessionManager.isMeetingActive)
                    .help(reshape.label)
                    .clickableCursor()
                }
            }
            Spacer(minLength: 0)
            CopyAnswerButton(text: PlainAnswerText.clean(answer))
        }
    }

    private func iconButton(_ systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(secondaryInk)
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(OverlayPressStyle())
        .overlayControl()
        .help(help)
    }

    // MARK: - Style

    private var answerFont: Font {
        let scale = min(max(textScale, AppSettings.overlayTextScaleRange.lowerBound), AppSettings.overlayTextScaleRange.upperBound)
        return .system(size: (answerFontSize ?? 15) * CGFloat(scale), weight: .regular)
    }
    private var primaryInk: Color { .primary }
    private var secondaryInk: Color { .secondary }

    // A raised graphite card, lighter than the panel, so the transcript under it never reads
    // as more of the answer.
    private var cardShape: RoundedRectangle { RoundedRectangle(cornerRadius: 12, style: .continuous) }
    private var cardFill: LinearGradient {
        LinearGradient(
            colors: [.white.opacity(0.085), .white.opacity(0.05)],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

/// Copies the answer, then shows a check for a moment.
private struct CopyAnswerButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.4))
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 14)
        }
        .buttonStyle(AssistChipStyle())
        .disabled(text.isEmpty)
        .help(copied ? "Copied" : "Copy the answer")
        .clickableCursor()
    }
}

/// The controls under the captions, the same in the floating overlay and the meeting window: one bar.
/// The folded question field takes the width (a click opens the real field), Recap is a quiet
/// icon inside it, and the one filled button at the end is What to say
/// (⌘↵ while the overlay has focus).
struct AssistBar: View {
    var sessionManager: SessionManager
    let onAsk: () -> Void
    let onRecap: () -> Void

    /// The bar's height.
    static let height: CGFloat = 32

    var body: some View {
        HStack(spacing: 2) {
            Button(action: onAsk) {
                HStack(spacing: 7) {
                    Image(systemName: "text.bubble")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Ask anything…")
                        .font(.system(size: 12.5))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(OverlayPressStyle())
            .foregroundStyle(Color.secondary)
            .disabled(!sessionManager.isMeetingActive)
            .help("Ask about the conversation")
            .clickableCursor()

            AssistBarIcon(systemImage: "text.line.3.summary", action: onRecap)
                .disabled(sessionManager.isAwaitingAnswer || !sessionManager.isMeetingActive)
                .help("Recap the conversation so far")
                .accessibilityLabel("Recap")

            Rectangle()
                .fill(Color.primary.opacity(0.14))
                .frame(width: 1, height: 16)
                .padding(.horizontal, 4)

            Button {
                Task { await sessionManager.helpMeNow() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "text.quote")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("What to say")
                }
            }
            .buttonStyle(AssistChipStyle(isProminent: true))
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!sessionManager.canHelpMeNow)
            .help("Suggest what to say next (⌘↵)")
            .clickableCursor()
        }
        .padding(.trailing, 3)
        .frame(height: Self.height)
        .background(Color.primary.opacity(0.07), in: Capsule())
    }
}

/// A quiet icon inside the assist bar: no fill until hovered.
private struct AssistBarIcon: View {
    let systemImage: String
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ink.opacity(isEnabled ? (isHovered ? 1 : 0.7) : 0.3))
                .frame(width: 28, height: 26)
                .background(ink.opacity(isHovered && isEnabled ? 0.1 : 0), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(OverlayPressStyle())
        .overlayControl()
        .onHover { isHovered = $0 }
        .clickableCursor()
    }

    private var ink: Color { .primary }
}

/// A small capsule on the overlay's glass. The prominent one is filled.
struct AssistChipStyle: ButtonStyle {
    var isProminent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: isProminent ? .semibold : .medium))
            .lineLimit(1)
            .foregroundStyle(ink.opacity(isEnabled ? 1 : 0.4))
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(fill.opacity(isEnabled ? 1 : 0.5), in: Capsule())
            .contentShape(Capsule())
            .overlayControl()
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

    private var ink: Color {
        if isProminent { return .black }
        return .primary
    }

    private var fill: Color {
        if isProminent { return .white.opacity(0.92) }
        return .white.opacity(0.08)
    }
}
