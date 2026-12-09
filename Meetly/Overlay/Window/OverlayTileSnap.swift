import AppKit

/// Dragging the floating overlay against the left or right edge of a display offers to tile it
/// there, like dragging a window to a screen edge: an outline of that half of the screen shows,
/// and letting go opens the meeting as its window (`OverlayDock.window`) filling it. The
/// floating panel itself can't be tiled (macOS and tiling tools only manage ordinary windows),
/// so it becomes one; from then on the system's tiling and window-manager shortcuts work on it.
@MainActor
final class OverlayTileSnap {
    enum Side { case left, right }

    /// The half being offered, while the pointer is against an edge.
    private(set) var target: NSRect?
    private var side: Side?
    private var preview: NSPanel?

    /// How close to the edge the pointer has to be, in points.
    private static let edgeSlop: CGFloat = 3
    /// Space around the outline, like the system's tiling preview.
    private static let inset: CGFloat = 6

    /// Call on every move of the drag. Returns true when it starts offering a tile.
    @discardableResult
    func update(pointer: CGPoint, below panel: NSWindow?) -> Bool {
        guard let (side, frame) = Self.tile(at: pointer) else {
            clear()
            return false
        }
        let isNew = side != self.side
        self.side = side
        target = frame
        show(frame, below: panel, animated: isNew)
        return isNew
    }

    func clear() {
        side = nil
        target = nil
        guard let preview, preview.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            preview.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                if self.side == nil { preview.orderOut(nil) }
            }
        })
    }

    /// The half of the display under `pointer` whose outer edge it's pressed against. An edge
    /// shared with another display doesn't count: the pointer just crosses it.
    private static func tile(at pointer: CGPoint) -> (Side, NSRect)? {
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) })
        else { return nil }
        let frame = screen.frame
        let side: Side
        let outside: CGPoint
        if pointer.x <= frame.minX + edgeSlop {
            side = .left
            outside = CGPoint(x: frame.minX - 4, y: pointer.y)
        } else if pointer.x >= frame.maxX - 1 - edgeSlop {
            side = .right
            outside = CGPoint(x: frame.maxX + 4, y: pointer.y)
        } else {
            return nil
        }
        if NSScreen.screens.contains(where: { $0 != screen && NSMouseInRect(outside, $0.frame, false) }) {
            return nil
        }
        let visible = screen.visibleFrame
        let half = (visible.width / 2).rounded(.down)
        let tile = NSRect(
            x: side == .left ? visible.minX : visible.maxX - half,
            y: visible.minY,
            width: half,
            height: visible.height
        )
        return (side, tile)
    }

    private func show(_ frame: NSRect, below panel: NSWindow?, animated: Bool) {
        let preview = self.preview ?? makePreview()
        self.preview = preview
        let outline = frame.insetBy(dx: Self.inset, dy: Self.inset)
        guard animated || !preview.isVisible else { return }
        if let panel {
            preview.level = panel.level
            preview.order(.below, relativeTo: panel.windowNumber)
        } else {
            preview.orderFront(nil)
        }
        // Grows out from the edge, like the system's preview.
        let start = NSRect(
            x: side == .left ? outline.minX : outline.maxX - outline.width * 0.85,
            y: outline.midY - outline.height * 0.45,
            width: outline.width * 0.85,
            height: outline.height * 0.9
        )
        preview.setFrame(start, display: false)
        preview.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            preview.animator().setFrame(outline, display: true)
            preview.animator().alphaValue = 1
        }
    }

    private func makePreview() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        ScreenShareExclusion.apply(to: panel)

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 12
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1
        effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
        effect.autoresizingMask = [.width, .height]
        panel.contentView = effect
        return panel
    }
}
