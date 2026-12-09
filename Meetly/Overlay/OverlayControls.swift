import SwiftUI

extension ChatMessageSender {
    /// A speaker's name color in the overlay transcripts.
    var tagColor: Color {
        switch self {
        case .me, .user:
            Color(red: 0.45, green: 0.72, blue: 1.0)
        case .other:
            Color(red: 0.5, green: 0.9, blue: 0.68)
        case .assistant:
            Color(red: 0.8, green: 0.65, blue: 1.0)
        }
    }
}

/// Presses shrink a touch with a spring, so the overlay's buttons feel like one material.
struct OverlayPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension View {
    /// The pointing hand over an overlay control.
    func overlayControl() -> some View {
        pointerStyle(.link)
    }
}
