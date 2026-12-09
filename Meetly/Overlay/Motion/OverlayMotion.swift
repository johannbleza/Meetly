import SwiftUI

/// What the floating overlay's view measures for its window (`OverlayPanelController`), and the
/// width the user dragged it to.
@MainActor
@Observable
final class OverlayMotion {
    /// The drawn span across the canvas (the panel), measured by the view, so the window keeps
    /// the panel, not the canvas, on screen.
    @ObservationIgnored var drawnX: ClosedRange<CGFloat>?
    /// What's drawn, in the window's top-left coordinates (the panel),
    /// measured by the view. The rest of the canvas lets clicks through to what's under it.
    @ObservationIgnored var hitRects: [String: CGRect] = [:]
    /// The meeting panel's width, dragged by its side edges (`OverlayResizeEdges`). The window
    /// stays the same fixed canvas: the panel widens around its middle and the window moves by
    /// half the change, so the edge that isn't dragged holds still.
    var panelWidth = OverlayGlassStyle.clampPanelWidth(CGFloat(AppSettings.overlayWidth))
}
