import SwiftUI

/// Visual state of the floating overlay while it's handled near the notch. The window itself
/// moves on `WindowSpringAnimator` and docks or detaches through the genie
/// (`WindowGenieController`); this only changes how the panel inside it looks.
@MainActor
@Observable
final class OverlayMotion {
    var opacity: Double = 1
    /// 0 far from the notch, 1 close enough that releasing docks it.
    var dockReadiness: CGFloat = 0
    /// The drawn panel's height (the window is a taller transparent canvas), measured by the
    /// view, so the genie funnels only what shows. Nothing draws from it.
    @ObservationIgnored var panelHeight: CGFloat = 0
    /// The drawn span across the canvas (the panel, and the chat beside it when it's open),
    /// measured by the view, so the genie narrows only what shows.
    @ObservationIgnored var drawnX: ClosedRange<CGFloat>?
    /// Which side of the panel the chat opens on: the one with room on screen, chosen by
    /// `OverlayPanelController` as the panel moves.
    var sidebarEdge: HorizontalEdge = .trailing
    /// What's drawn, in the window's top-left coordinates (the panel, the chat beside it),
    /// measured by the view. The rest of the canvas lets clicks through to what's under it.
    @ObservationIgnored var hitRects: [String: CGRect] = [:]
    /// Keeps the meeting panel drawn after the meeting stops, while it's sucked into the notch,
    /// instead of it turning into the idle prompt on its way in.
    var holdsMeetingLayout = false

    func reset() {
        opacity = 1
        dockReadiness = 0
        holdsMeetingLayout = false
    }
}

private struct OverlayMotionEffect: ViewModifier {
    let motion: OverlayMotion?

    func body(content: Content) -> some View {
        if let motion {
            content
                .scaleEffect(1 - 0.03 * motion.dockReadiness, anchor: .top)
                .opacity(motion.opacity)
        } else {
            content
        }
    }
}

extension View {
    /// Applies the floating overlay's dock motion to the whole canvas.
    func overlayMotion(_ motion: OverlayMotion?) -> some View {
        modifier(OverlayMotionEffect(motion: motion))
    }

    /// Outlines the panel as it's carried close enough to the notch to dock.
    func overlayMotionChrome(_ motion: OverlayMotion?, cornerRadius: CGFloat = OverlayGlassStyle.cornerRadius) -> some View {
        overlay {
            if let motion {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(.white.opacity(0.55 * motion.dockReadiness), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
    }
}
