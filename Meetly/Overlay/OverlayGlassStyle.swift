import SwiftUI

enum OverlayGlassStyle {
    static let cornerRadius: CGFloat = 14
    static let panelWidth: CGFloat = 420
    /// The AI chat opens beside the panel, so it never covers the transcript.
    static let sidebarWidth: CGFloat = 340
    static let sidebarGap: CGFloat = 8
    /// The window: the panel in the middle, with room for the chat on either side of it (it
    /// opens on whichever side has room on screen). Centered, so the canvas's middle is the
    /// panel's.
    static let canvasWidth: CGFloat = panelWidth + 2 * (sidebarGap + sidebarWidth)
    /// The tallest the chat grows to before it scrolls.
    static let sidebarMaxHeight: CGFloat = 520
    static let panelMinHeight: CGFloat = 280
    static let panelAbsoluteMinHeight: CGFloat = 180
    static let panelIdleMinHeight: CGFloat = 150
    static let panelMaxHeight: CGFloat = 640
    static let panelFoldedHeight: CGFloat = 48
    static let panelMaxHeightWithPendingImage: CGFloat = panelMaxHeight + 200

    /// Content area while listening or waiting on an answer.
    static let contentMaxHeightListening: CGFloat = 80

    static let resizeHandleHeight: CGFloat = 14
    static let contentMinResizeHeight: CGFloat = contentMaxHeightListening
    static let contentMaxResizeHeight: CGFloat = 480

    static let resizeDuration: TimeInterval = 0.28
    static let resizeAnimation: Animation = .easeInOut(duration: resizeDuration)
    /// Ignore sub-pixel / layout thrash before growing the panel.
    static let resizeThreshold: CGFloat = 1.5

    static func clampContentHeight(_ height: CGFloat) -> CGFloat {
        min(max(height, contentMinResizeHeight), contentMaxResizeHeight)
    }

    /// Fixed dark fill so the panel stays consistent on light and colorful desktops.
    /// Opacity keeps a hint of translucency without Liquid Glass sampling the wallpaper.
    static let panelFill = Color(red: 0.09, green: 0.09, blue: 0.10).opacity(0.88)

    @ViewBuilder
    static func background(cornerRadius: CGFloat = cornerRadius) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(panelFill)
    }

    @ViewBuilder
    static func stroke(cornerRadius: CGFloat = cornerRadius) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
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
