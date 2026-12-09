import SwiftUI

enum OverlayGlassStyle {
    static let cornerRadius: CGFloat = 14
    static let panelWidth: CGFloat = 420
    /// The window: the panel in the middle of a wider transparent canvas. Centered, so the
    /// canvas's middle is the panel's. It's wider than the panel because the AI chat used to open
    /// beside it; the empty sides take no clicks (pointer poll), and
    /// the window's position math is built on this width, so it stays.
    static let canvasWidth: CGFloat = panelWidth + 2 * 348
    /// The answer card's text grows to this, then scrolls inside the card (`OverlayAnswerCard`).
    static let answerMaxHeight: CGFloat = 220
    /// The captions under an answer, at most, so the card, captions and controls fit the canvas.
    static let contentMaxHeightUnderAnswer: CGFloat = 220
    static let panelMinHeight: CGFloat = 280
    static let panelAbsoluteMinHeight: CGFloat = 180
    static let panelIdleMinHeight: CGFloat = 150
    static let panelMaxHeight: CGFloat = 640
    static let panelFoldedHeight: CGFloat = 48
    static let panelMaxHeightWithPendingImage: CGFloat = panelMaxHeight + 200

    /// Content area while listening or waiting on an answer.
    static let contentMaxHeightListening: CGFloat = 80

    /// How far the invisible resize edges reach, half inside the panel and half outside it.
    static let resizeEdgeThickness: CGFloat = 8
    /// The floating panel's width range, dragged by its side edges. The widest still leaves the
    /// canvas room for the shadow.
    static let panelMinWidth: CGFloat = 360
    static let panelMaxWidth: CGFloat = 900
    static let contentMinResizeHeight: CGFloat = contentMaxHeightListening
    static let contentMaxResizeHeight: CGFloat = 480

    static let resizeDuration: TimeInterval = 0.28
    static let resizeAnimation: Animation = .easeInOut(duration: resizeDuration)
    /// Ignore sub-pixel / layout thrash before growing the panel.
    static let resizeThreshold: CGFloat = 1.5

    static func clampContentHeight(_ height: CGFloat) -> CGFloat {
        min(max(height, contentMinResizeHeight), contentMaxResizeHeight)
    }

    static func clampPanelWidth(_ width: CGFloat) -> CGFloat {
        min(max(width, panelMinWidth), panelMaxWidth).rounded()
    }

    /// Fixed dark fill so the panel stays consistent on light and colorful desktops.
    /// Opacity keeps a hint of translucency without Liquid Glass sampling the wallpaper.
    static let panelFill = Color(red: 0.09, green: 0.09, blue: 0.10).opacity(0.88)
    /// The "Solid black" background setting (`AppSettings.overlaySolidBackground`).
    static let solidPanelFill = Color.black

    static func background(cornerRadius: CGFloat = cornerRadius) -> some View {
        OverlayPanelBackground(cornerRadius: cornerRadius)
    }

    @ViewBuilder
    static func stroke(cornerRadius: CGFloat = cornerRadius) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
    }
}

/// The panel's fill, following the background setting as it changes.
private struct OverlayPanelBackground: View {
    let cornerRadius: CGFloat
    @AppStorage(AppSettings.overlaySolidBackgroundKey) private var isSolid = false

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(isSolid ? OverlayGlassStyle.solidPanelFill : OverlayGlassStyle.panelFill)
    }
}

extension View {
    func overlayGlassPanel(cornerRadius: CGFloat = OverlayGlassStyle.cornerRadius) -> some View {
        background {
            OverlayGlassStyle.background(cornerRadius: cornerRadius)
        }
        .overlay {
            OverlayGlassStyle.stroke(cornerRadius: cornerRadius)
        }
    }
}
