import AppKit
import SwiftUI

struct OverlayInputBar: View {
    @Binding var text: String
    @Binding var pendingImages: [ChatImageAttachment]
    let isDisabled: Bool
    /// Blocks sending (an answer is on its way) but keeps the field editable and focused,
    /// so a follow-up can be typed meanwhile.
    var isSendBlocked = false
    /// Files and folders the AI may read; the paperclip beside the send button shows when `onAddContext` is set.
    var contextItems: [URL] = []
    var onAddContext: (() -> Void)?
    var onRemoveContext: ((URL) -> Void)?
    /// Shows a close button and handles Escape when set.
    var onCancel: (() -> Void)? = nil
    var focusOnAppear = false
    let onSend: (String, [ChatImageAttachment]) -> Void

    private var shownContextItems: [URL] {
        onAddContext == nil ? [] : contextItems
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Its own row above the field, as in the notch.
            if !AttachmentTray.isEmpty(contextItems: shownContextItems, images: pendingImages) {
                AttachmentTray(
                    contextItems: shownContextItems,
                    images: $pendingImages,
                    style: .floating,
                    onRemoveContext: { onRemoveContext?($0) }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            inputRow
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .padding(.top, 8)
        .animation(AttachmentMotion.pop, value: pendingImages.map(\.id))
        .animation(AttachmentMotion.pop, value: contextItems)
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                PasteAwareOverlayTextField(
                    text: $text,
                    isDisabled: isDisabled,
                    onImagePaste: { attachments in
                        withAnimation(AttachmentMotion.pop) {
                            pendingImages.append(contentsOf: attachments)
                        }
                    },
                    onSubmit: sendIfPossible,
                    onFocus: {
                        OverlayPanelController.shared.activateForInput()
                    },
                    onCancel: onCancel,
                    focusOnAppear: focusOnAppear
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            }
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
            }

            if let onAddContext {
                AddContextButton(
                    items: contextItems,
                    style: .floating,
                    showsItems: false,
                    onAdd: onAddContext,
                    onRemove: { onRemoveContext?($0) }
                )
                .disabled(isDisabled)
                .padding(.bottom, 4)
            }

            Button(action: sendIfPossible) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .disabled(isDisabled || isSendBlocked || !canSend)
            .padding(.bottom, 4)

            if let onCancel {
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("Cancel")
                .padding(.bottom, 7)
            }
        }
    }

    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingImages.isEmpty
    }

    private func sendIfPossible() {
        guard !isDisabled, !isSendBlocked, canSend else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let question = trimmed.isEmpty ? defaultImageQuestion : trimmed
        let images = pendingImages
        text = ""
        pendingImages = []
        onSend(question, images)
    }

    private var defaultImageQuestion: String {
        pendingImages.count > 1
            ? "What can you tell me about these images?"
            : "What can you tell me about this image?"
    }
}

#Preview {
    OverlayInputBar(
        text: .constant(""),
        pendingImages: .constant([]),
        isDisabled: false,
        onSend: { _, _ in }
    )
    .frame(width: 400)
    .padding()
    .overlayGlassPanel()
}
