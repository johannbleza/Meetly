import SwiftUI

/// The overlay's ⚙ popover: one line per setting (background, text size, hiding from screen
/// share), then Reset to defaults.
struct OverlaySettingsView: View {
    @Bindable var sessionManager: SessionManager
    @AppStorage(AppSettings.overlaySolidBackgroundKey) private var solidBackground = false
    @AppStorage(AppSettings.overlayTextScaleKey) private var textScale = 1.0
    @State private var hideFromScreenShare = AppSettings.hideFromScreenShare

    private static let step = 0.1

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !sessionManager.isAIAvailable {
                Label(
                    sessionManager.aiAvailabilityMessage ?? "Apple Intelligence is unavailable.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 6)
            }

            row("Background") {
                HStack(spacing: 8) {
                    BackgroundSwatch(isSolid: false, isSelected: !solidBackground) { solidBackground = false }
                    BackgroundSwatch(isSolid: true, isSelected: solidBackground) { solidBackground = true }
                }
            }

            row("Text size") {
                HStack(spacing: 0) {
                    stepButton(fontSize: 10, help: "Smaller text", delta: -Self.step)
                    Text("\(Int((clampedScale * 100).rounded()))%")
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 40)
                    stepButton(fontSize: 15, help: "Larger text", delta: Self.step)
                }
                .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            row("Hide from screen share") {
                Toggle("", isOn: $hideFromScreenShare)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                    .help("Keeps the overlay hidden from Zoom, Google Meet and other screen sharing apps")
                    .onChange(of: hideFromScreenShare) { _, newValue in
                        AppSettings.hideFromScreenShare = newValue
                        ScreenShareExclusion.applyToAllWindows()
                    }
            }

            Divider().padding(.vertical, 4)

            Button("Reset to defaults") {
                sessionManager.resetOverlayAppearance()
            }
            .buttonStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .help("Translucent background, 100% text and the overlay's default size")
            .clickableCursor()
        }
        .font(.system(size: 12.5))
        .padding(12)
        .frame(width: 272)
        .onAppear {
            // The popover is a window of its own, created just now; keep it out of screen shares too.
            DispatchQueue.main.async { ScreenShareExclusion.applyToAllWindows() }
        }
    }

    private var clampedScale: Double {
        min(max(textScale, AppSettings.overlayTextScaleRange.lowerBound), AppSettings.overlayTextScaleRange.upperBound)
    }

    private func row<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 10) {
            Text(title)
            Spacer(minLength: 8)
            control()
        }
        .frame(minHeight: 30)
    }

    private func stepButton(fontSize: CGFloat, help: String, delta: Double) -> some View {
        let next = ((clampedScale + delta) * 10).rounded() / 10
        let range = AppSettings.overlayTextScaleRange
        return Button {
            textScale = min(max(next, range.lowerBound), range.upperBound)
        } label: {
            Text("A")
                .font(.system(size: fontSize, weight: .medium))
                .frame(width: 28, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(next < range.lowerBound - 0.001 || next > range.upperBound + 0.001)
        .help(help)
        .accessibilityLabel(help)
        .clickableCursor()
    }
}

/// A round swatch for the overlay's fill: translucent (a tinted, see-through dot) or solid black.
private struct BackgroundSwatch: View {
    let isSolid: Bool
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(isSolid
                    ? AnyShapeStyle(Color.black)
                    : AnyShapeStyle(LinearGradient(
                        colors: [Color(red: 0.47, green: 0.55, blue: 0.75).opacity(0.6),
                                 Color(red: 0.78, green: 0.55, blue: 0.35).opacity(0.6)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )))
                .frame(width: 20, height: 20)
                .overlay(Circle().strokeBorder(.white.opacity(0.3), lineWidth: 0.5))
                .padding(2)
                .overlay(Circle().strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(isSolid ? "Solid black" : "Translucent")
        .accessibilityLabel(isSolid ? "Solid black background" : "Translucent background")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .clickableCursor()
    }
}

#Preview {
    OverlaySettingsView(sessionManager: SessionManager())
        .padding()
}
