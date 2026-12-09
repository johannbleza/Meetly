import AppKit
import SwiftUI

/// The overlay's question field: an AppKit field, so Return sends, Escape cancels and it can take
/// focus in a non-activating panel.
struct OverlayTextField: NSViewRepresentable {
    @Binding var text: String
    var isDisabled: Bool
    var onSubmit: () -> Void
    var onFocus: () -> Void
    var onCancel: (() -> Void)? = nil
    /// Takes keyboard focus as soon as it appears (the composer opens from a click on "Ask").
    var focusOnAppear = false

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 12.5)
        field.placeholderString = "Ask about the conversation…"
        field.lineBreakMode = .byTruncatingTail
        field.cell?.truncatesLastVisibleLine = true
        field.delegate = context.coordinator
        if focusOnAppear {
            DispatchQueue.main.async { [onFocus] in
                onFocus()
                field.window?.makeFirstResponder(field)
            }
        }
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        nsView.isEnabled = !isDisabled
        context.coordinator.onSubmit = onSubmit
        context.coordinator.onFocus = onFocus
        context.coordinator.onCancel = onCancel
        context.coordinator.onTextChange = { text = $0 }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onTextChange: { text = $0 }, onSubmit: onSubmit, onFocus: onFocus)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var onTextChange: (String) -> Void
        var onSubmit: () -> Void
        var onFocus: () -> Void
        var onCancel: (() -> Void)?

        init(
            onTextChange: @escaping (String) -> Void,
            onSubmit: @escaping () -> Void,
            onFocus: @escaping () -> Void
        ) {
            self.onTextChange = onTextChange
            self.onSubmit = onSubmit
            self.onFocus = onFocus
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            onTextChange(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)), let onCancel {
                onCancel()
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                onSubmit()
                return true
            }
            return false
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            onFocus()
        }
    }
}
