import SwiftUI

struct OverlayInputBar: View {
    @Binding var text: String
    let isDisabled: Bool
    /// Blocks sending (an answer is on its way) but keeps the field editable and focused,
    /// so a follow-up can be typed meanwhile.
    var isSendBlocked = false
    /// Shows a close button and handles Escape when set.
    var onCancel: (() -> Void)? = nil
    var focusOnAppear = false
    let onSend: (String) -> Void

    /// The same capsule as the folded `AssistBar` it opens from (height, fill, icon, type and
    /// padding), so opening the field doesn't change the bar's size.
    var body: some View {
        HStack(spacing: 2) {
            HStack(spacing: 7) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.secondary)
                OverlayTextField(
                    text: $text,
                    isDisabled: isDisabled,
                    onSubmit: sendIfPossible,
                    onFocus: {
                        OverlayPanelController.shared.activateForInput()
                    },
                    onCancel: onCancel,
                    focusOnAppear: focusOnAppear
                )
            }
            .padding(.leading, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Button(action: sendIfPossible) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(canSend ? Color.black : Color.primary.opacity(0.4))
                    .frame(width: 26, height: 26)
                    .background(canSend ? Color.white : Color.primary.opacity(0.1), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(OverlayPressStyle())
            .disabled(!canSend)
            .help("Ask (Return)")
            .accessibilityLabel("Ask")
            .clickableCursor()

            if let onCancel {
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.7))
                        .frame(width: 28, height: 26)
                        .contentShape(Capsule())
                }
                .buttonStyle(OverlayPressStyle())
                .help("Cancel")
                .accessibilityLabel("Cancel")
                .clickableCursor()
            }
        }
        .padding(.trailing, 3)
        .frame(height: AssistBar.height)
        .background(Color.primary.opacity(0.07), in: Capsule())
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 12)
    }

    private var canSend: Bool {
        !isDisabled && !isSendBlocked && !question.isEmpty
    }

    private var question: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func sendIfPossible() {
        guard !isDisabled, !isSendBlocked, !question.isEmpty else { return }
        let question = question
        text = ""
        onSend(question)
    }
}

#Preview {
    OverlayInputBar(text: .constant(""), isDisabled: false, onSend: { _ in })
        .frame(width: 400)
        .padding()
        .overlayGlassPanel()
}
