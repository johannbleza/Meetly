import AppKit
import SwiftUI

/// Which edges of the floating panel a resize zone drags.
struct OverlayResizeEdge: OptionSet, Hashable {
    let rawValue: Int
    static let left = OverlayResizeEdge(rawValue: 1 << 0)
    static let right = OverlayResizeEdge(rawValue: 1 << 1)
    static let bottom = OverlayResizeEdge(rawValue: 1 << 2)

    var cursor: NSCursor {
        let position: NSCursor.FrameResizePosition
        switch self {
        case [.left, .bottom]: position = .bottomLeft
        case [.right, .bottom]: position = .bottomRight
        case .left: position = .left
        case .right: position = .right
        default: position = .bottom
        }
        return NSCursor.frameResize(position: position, directions: .all)
    }
}

/// An invisible zone on the panel's edge that resizes it like a window's edge. Width changes
/// keep the window a fixed canvas: the panel widens around the canvas's middle, so the window
/// moves by half the change to hold the other edge still. Height is the transcript area's.
final class OverlayResizeEdgeView: NSView {
    var edge: OverlayResizeEdge = .bottom
    var currentSize: (() -> CGSize)?
    var onResize: ((_ width: CGFloat?, _ height: CGFloat?) -> Void)?
    /// A double-click on an edge puts the panel back to its default size.
    var onReset: (() -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func resetCursorRects() {
        discardCursorRects()
        addCursorRect(bounds, cursor: edge.cursor)
    }

    // Cursor rects only fire in the key window; the overlay usually isn't.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.cursorUpdate, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    override func cursorUpdate(with event: NSEvent) { edge.cursor.set() }
    override func mouseEntered(with event: NSEvent) { edge.cursor.set() }
    override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        edge.cursor.set()
        if event.clickCount == 2, let onReset {
            MainActor.assumeIsolated { onReset() }
            return
        }

        let start = currentSize?() ?? CGSize(width: OverlayGlassStyle.panelWidth, height: OverlayGlassStyle.contentMaxHeightListening)
        // Screen coordinates: the window moves under the pointer while the width changes.
        let startMouse = NSEvent.mouseLocation
        let startOriginX = window.frame.origin.x
        var lastWidth = start.width
        var lastHeight = start.height

        while true {
            guard let next = window.nextEvent(
                matching: [.leftMouseUp, .leftMouseDragged],
                until: .distantFuture,
                inMode: .eventTracking,
                dequeue: true
            ), next.type != .leftMouseUp else { break }

            edge.cursor.set()
            let mouse = NSEvent.mouseLocation
            let dx = mouse.x - startMouse.x
            var width: CGFloat?
            var height: CGFloat?
            if edge.contains(.right) {
                width = OverlayGlassStyle.clampPanelWidth(start.width + dx)
            } else if edge.contains(.left) {
                width = OverlayGlassStyle.clampPanelWidth(start.width - dx)
            }
            if edge.contains(.bottom) {
                height = OverlayGlassStyle.clampContentHeight(start.height + startMouse.y - mouse.y)
            }
            if width == lastWidth { width = nil }
            if height == lastHeight { height = nil }
            guard width != nil || height != nil else { continue }
            lastWidth = width ?? lastWidth
            lastHeight = height ?? lastHeight

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            MainActor.assumeIsolated {
                onResize?(width, height)
            }
            if let width {
                // Lay the wider panel out before moving the window, so they land in one frame.
                window.contentView?.layoutSubtreeIfNeeded()
                let shift = (width - start.width) / 2
                let x = edge.contains(.right) ? startOriginX + shift : startOriginX - shift
                window.setFrameOrigin(CGPoint(x: x.rounded(), y: window.frame.origin.y))
            }
            CATransaction.commit()
        }
    }
}

struct OverlayResizeEdgeZone: NSViewRepresentable {
    let edge: OverlayResizeEdge
    var currentSize: () -> CGSize
    var onResize: (_ width: CGFloat?, _ height: CGFloat?) -> Void
    var onReset: () -> Void

    func makeNSView(context: Context) -> OverlayResizeEdgeView {
        let view = OverlayResizeEdgeView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: OverlayResizeEdgeView, context: Context) {
        nsView.edge = edge
        nsView.currentSize = currentSize
        nsView.onResize = onResize
        nsView.onReset = onReset
        nsView.window?.invalidateCursorRects(for: nsView)
    }
}

extension View {
    /// Invisible resize zones along the panel's sides, bottom and bottom corners, reaching
    /// half outside the panel (the pointer poll takes the mouse a little past what's drawn).
    func overlayResizeEdges(
        isHeightResizable: Bool,
        currentSize: @escaping () -> CGSize,
        onResize: @escaping (_ width: CGFloat?, _ height: CGFloat?) -> Void,
        onReset: @escaping () -> Void
    ) -> some View {
        let t = OverlayGlassStyle.resizeEdgeThickness
        let corner: CGFloat = 14
        func zone(_ edge: OverlayResizeEdge) -> some View {
            OverlayResizeEdgeZone(edge: edge, currentSize: currentSize, onResize: onResize, onReset: onReset)
        }
        return overlay {
            ZStack {
                zone(.left)
                    .frame(width: t)
                    .padding(.vertical, corner)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .offset(x: -t / 2)
                zone(.right)
                    .frame(width: t)
                    .padding(.vertical, corner)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .offset(x: t / 2)
                if isHeightResizable {
                    zone(.bottom)
                        .frame(height: t)
                        .padding(.horizontal, corner)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .offset(y: t / 2)
                    zone([.left, .bottom])
                        .frame(width: corner, height: corner)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .offset(x: -t / 2, y: t / 2)
                    zone([.right, .bottom])
                        .frame(width: corner, height: corner)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .offset(x: t / 2, y: t / 2)
                }
            }
        }
    }
}
