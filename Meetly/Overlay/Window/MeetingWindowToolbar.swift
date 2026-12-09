import SwiftUI

/// The meeting window's title-bar items (real `NSToolbarItem`s: SwiftUI drawn under a title
/// bar doesn't get clicks), the same as the floating overlay's toolbar. On the left, beside the
/// traffic lights, the recording status and time; no meeting title.
struct MeetingWindowTitle: View {
    var sessionManager: SessionManager

    var body: some View {
        OverlayStatusIndicator(sessionManager: sessionManager, showsLabel: true)
            .padding(.horizontal, 6)
            .preferredColorScheme(.dark)
    }
}

/// On the right, the overlay's icons: back to the floating overlay, history, Stop and settings.
/// Pausing is in the menu bar and the hot key; the red close button turns it back into the floating overlay.
struct MeetingWindowControls: View {
    @Bindable var sessionManager: SessionManager
    @State private var isShowingSettings = false

    var body: some View {
        HStack(spacing: 2) {
            OverlayToolbarIconButton(systemImage: "pip", help: "Back to the floating overlay") {
                sessionManager.floatOverlayFromWindow()
            }
            OverlayToolbarIconButton(systemImage: "clock.arrow.circlepath", help: "Chat history") {
                sessionManager.showChatHistory()
                sessionManager.requestComposer()
            }
            .disabled(!sessionManager.hasChatHistory || sessionManager.isAwaitingAnswer)
            OverlayToolbarIconButton(systemImage: "stop.fill", help: "Stop meeting", tint: .red) {
                Task { await sessionManager.stopMeeting() }
            }
            .disabled(!sessionManager.isMeetingActive)
            OverlaySettingsButton(sessionManager: sessionManager, isShowingSettings: $isShowingSettings)
        }
        .padding(.horizontal, 6)
        .preferredColorScheme(.dark)
    }
}
