import SwiftUI

/// The "ready to record" prompt shown before a meeting in the floating overlay, on one line:
/// a status glyph, what's going on, and the buttons.
struct OverlayIdlePrompt: View {
    var sessionManager: SessionManager

    private var detected: DetectedMeeting? {
        sessionManager.detectedMeetingPrompt
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                glyph

                title
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    // Clicks on the text fall through to whatever drags the overlay underneath.
                    .allowsHitTesting(false)

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    if detected != nil {
                        Button {
                            sessionManager.dismissDetectedMeeting()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10.5, weight: .bold))
                        }
                        .buttonStyle(OverlayIdleButtonStyle(isProminent: false, isIcon: true))
                        .help("Not now")
                        .accessibilityLabel("Not now")
                    }
                    Button {
                        Task { await sessionManager.startMeeting() }
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(.red)
                                .frame(width: 7, height: 7)
                            Text("Record")
                        }
                    }
                    .buttonStyle(OverlayIdleButtonStyle(isProminent: true))
                    .help("Start recording")
                }
                // The buttons keep their size; the title beside them truncates instead.
                .fixedSize()
            }

            if let errorMessage = sessionManager.errorMessage {
                Text(errorMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.red.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var title: Text {
        guard let line = detected?.promptLine else {
            return Text("Ready to record").foregroundStyle(.white)
        }
        let name = Text(line.name).foregroundStyle(.white)
        guard let detail = line.detail else { return name }
        return Text("\(name) \(Text(detail).foregroundStyle(.white.opacity(0.55)).fontWeight(.medium))")
    }

    private var glyph: some View {
        Image(systemName: detected == nil ? "waveform" : detected?.startsAt != nil ? "calendar" : "phone.fill")
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(.white.opacity(0.85))
            .frame(width: 26, height: 26)
            .background(.white.opacity(0.1), in: Circle())
            .allowsHitTesting(false)
    }
}

/// White pill for the main action, quiet translucent pill for the secondary one.
struct OverlayIdleButtonStyle: ButtonStyle {
    let isProminent: Bool
    /// A round button holding just an icon.
    var isIcon = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(isProminent ? Color.black : Color.white.opacity(0.85))
            .padding(.horizontal, isIcon ? 0 : 13)
            .frame(width: isIcon ? 28 : nil, height: 28)
            .background(
                isProminent ? Color.white : Color.white.opacity(0.1),
                in: Capsule()
            )
            .contentShape(Capsule())
            .overlayControl()
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
