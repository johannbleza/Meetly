import SwiftUI

/// The meeting's recording under the transcript: play/pause, back and forward 15 s, a scrubber,
/// the time, and the playback speed.
struct MeetingAudioBar: View {
    let player: MeetingAudioPlayer

    @State private var scrubTime: TimeInterval?

    var body: some View {
        HStack(spacing: 10) {
            iconButton(player.isPlaying ? "pause.fill" : "play.fill", help: player.isPlaying ? "Pause" : "Play recording") {
                player.togglePlayback()
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            iconButton("gobackward.15", help: "Back 15 seconds") { player.skip(by: -15) }
            iconButton("goforward.15", help: "Forward 15 seconds") { player.skip(by: 15) }

            Text(Self.clock(scrubTime ?? player.currentTime))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(AppTheme.textSecondary)
                .frame(minWidth: 38, alignment: .trailing)

            Slider(
                value: Binding(
                    get: { scrubTime ?? player.currentTime },
                    set: { scrubTime = $0 }
                ),
                in: 0...max(player.duration, 0.1)
            ) { editing in
                if !editing, let scrubTime {
                    player.seek(to: scrubTime)
                    self.scrubTime = nil
                }
            }
            .controlSize(.small)
            .accessibilityLabel("Playback position")

            Text(Self.clock(player.duration))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(AppTheme.textSecondary)
                .frame(minWidth: 38, alignment: .leading)

            Menu {
                ForEach(MeetingAudioPlayer.rates, id: \.self) { rate in
                    Button {
                        player.setRate(rate)
                    } label: {
                        if rate == player.rate {
                            Label(Self.rateLabel(rate), systemImage: "checkmark")
                        } else {
                            Text(Self.rateLabel(rate))
                        }
                    }
                }
            } label: {
                Text(Self.rateLabel(player.rate))
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .frame(width: 40, height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(AppTheme.bgInput))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .clickableCursor()
            .help("Playback speed")
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AppTheme.bgSidebar))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AppTheme.border, lineWidth: 1))
        .foregroundStyle(AppTheme.textPrimary)
    }

    private func iconButton(_ systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .clickableCursor()
        .help(help)
        .accessibilityLabel(help)
    }

    static func clock(_ time: TimeInterval) -> String {
        MeetingMarkdownExporter.clockDuration(max(0, time))
    }

    static func rateLabel(_ rate: Float) -> String {
        rate == rate.rounded() ? "\(Int(rate))×" : "\(rate.formatted(.number.precision(.fractionLength(0...2))))×"
    }
}
