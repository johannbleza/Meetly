import AppKit
import SwiftUI

private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Lets the first click act on a button, so the overlay works without first becoming active
/// while the user is in their call.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The overlay, in whichever form it's in: the floating panel, or the meeting window it opens
/// as when it's tiled (`OverlayDock.window`). Routes show/hide to the right window.
@MainActor
final class OverlayPanelController {
    static let shared = OverlayPanelController()

    let motion = OverlayMotion()

    private var panel: KeyablePanel?
    private weak var sessionManager: SessionManager?
    private var presentation: OverlayPresentation = .hidden

    /// Glides the floating panel to rest after it's let go or flung.
    private var windowAnimator: WindowSpringAnimator?
    /// Where the floating overlay last came to rest during this run.
    private var lastFloatingOrigin: CGPoint?
    /// Where the pointer holds the panel (from its top-left) while carrying it out of the
    /// meeting window.
    private let windowGrabOffset = CGPoint(x: OverlayGlassStyle.canvasWidth / 2, y: 18)
    /// Offers to tile the meeting window to a half of the screen while the floating panel is
    /// dragged against its left or right edge.
    private let tileSnap = OverlayTileSnap()

    /// The window is a fixed-size transparent canvas; SwiftUI draws the dark
    /// panel (at whatever size the content needs) top-anchored inside it. The
    /// window itself never resizes, so the UI can never be clipped by it.
    private static let canvasHeight: CGFloat = OverlayGlassStyle.panelMaxHeightWithPendingImage
    /// Wider than the panel, which sits in its middle (see `OverlayGlassStyle.canvasWidth`).
    private static let canvasWidth: CGFloat = OverlayGlassStyle.canvasWidth
    /// The drawn panel's width (the user can widen the meeting panel by its sides).
    private var drawnPanelWidth: CGFloat {
        guard let span = motion.drawnX else { return OverlayGlassStyle.panelWidth }
        return span.upperBound - span.lowerBound - 40
    }
    /// Lets clicks through the canvas wherever nothing is drawn (`pointerTick`).
    private var pointerTimer: Timer?

    private init() {}

    private var dock: OverlayDock {
        sessionManager?.overlayDock ?? .floating
    }

    /// The meeting assistant as an ordinary window (`OverlayDock.window`).
    private let meetingWindow = MeetingWindowController.shared

    var isFloatingVisible: Bool {
        panel?.isVisible == true
    }

    func configure(sessionManager: SessionManager) {
        self.sessionManager = sessionManager
        meetingWindow.configure(sessionManager: sessionManager)
        GlobalHotKeys.shared.configure(sessionManager: sessionManager)
        rebuildPanelIfNeeded()
        #if DEBUG
        OverlayDemoDriver.shared.startIfRequested(sessionManager: sessionManager)
        E2EDriver.shared.startIfRequested(sessionManager: sessionManager)
        #endif
    }

    /// Opens on the display under the pointer when it was hidden, or when `followingPointer`
    /// asks to bring it over from another display.
    func show(followingPointer: Bool = false) {
        if followingPointer || presentation == .hidden {
            moveToActiveScreen()
        }
        presentation = .expanded
        switch dock {
        case .floating:
            meetingWindow.hide()
            showFloating()
        case .window:
            hideFloating()
            meetingWindow.show()
        }
    }

    func hide() {
        presentation = .hidden
        hideFloating()
        meetingWindow.hide()
    }

    func activateForInput() {
        if dock == .window {
            meetingWindow.show()
            return
        }
        if let panel {
            panel.makeKeyAndOrderFront(nil)
            ScreenShareExclusion.apply(to: panel)
        }
    }

    /// Gives `SCContentSharingPicker` the key window it needs, in whichever form the overlay is
    /// in: without one it silently cancels.
    func presentKeyWindowForPicker() {
        if dock == .window {
            meetingWindow.show()
            return
        }
        if !isFloatingVisible {
            moveToActiveScreen()
        }
        showFloating()
        activateForInput()
    }

    func updateForPresentation(_ presentation: OverlayPresentation, maxExpandedHeight: CGFloat? = nil) {
        // Fold/expand is purely a SwiftUI animation; the window never resizes.
        self.presentation = presentation
    }

    /// A meeting starting: the overlay opens floating, on the display under the pointer, where
    /// it last floated there (or at the top of the screen).
    func startFloating() {
        meetingWindow.hide()
        sessionManager?.setOverlayDock(.floating)
        moveToActiveScreen()
        presentation = .expanded
        showFloating()
    }

    /// A meeting stopping: the overlay goes away and the main window comes back.
    func returnToMainWindow() {
        presentation = .hidden
        tileSnap.clear()
        meetingWindow.hide()
        hideFloating()
        MainWindowController.shared.showMainWindow()
    }

    // MARK: - Dragging the floating overlay (called by OverlayWindowDragRegionView)

    func floatingDragBegan() {
        windowAnimator?.stop()
        tileSnap.clear()
    }

    /// Call after the panel has moved: against a screen's left or right edge, it offers to
    /// tile the meeting there as a window.
    func floatingDragMoved() {
        if dock != .floating || sessionManager?.isMeetingActive != true {
            tileSnap.clear()
        } else if tileSnap.update(pointer: NSEvent.mouseLocation, below: panel) {
            OverlayPhysics.haptic(.alignment)
        }
    }

    /// Tiles if let go against a screen edge; otherwise lets it glide to a stop on screen.
    func floatingDragEnded(velocity: CGVector) {
        guard let panel else { return }
        if let tile = tileSnap.target {
            tileSnap.clear()
            lastFloatingOrigin = panel.frame.origin
            sessionManager?.openOverlayAsWindow(frame: tile)
            return
        }
        tileSnap.clear()
        settle(velocity: velocity)
    }

    private func settle(velocity: CGVector) {
        guard let panel else { return }
        let current = panel.frame.origin
        let isFling = velocity.magnitude > 500
        let target = restingOrigin(from: current, velocity: velocity)
        lastFloatingOrigin = target
        guard isFling || hypot(target.x - current.x, target.y - current.y) > 0.5 else { return }
        animator()?.animate(
            to: target,
            initialVelocity: isFling ? velocity : .zero,
            spring: OverlayPhysics.Springs.windowFling
        )
    }

    /// Where a panel let go at `origin` comes to rest: carried on by a fling, kept on screen.
    private func restingOrigin(from origin: CGPoint, velocity: CGVector) -> CGPoint {
        var target = origin
        if velocity.magnitude > 500 {
            target.x += OverlayPhysics.project(velocity.dx)
            target.y += OverlayPhysics.project(velocity.dy)
        }
        return clampedOrigin(target)
    }

    /// Keeps the panel's top edge, where the toolbar is, on screen and under the menu bar.
    private func clampedOrigin(_ origin: CGPoint) -> CGPoint {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.screens.first else { return origin }
        let visible = screen.visibleFrame
        // The panel, not the canvas, stays on screen.
        let panelWidth = drawnPanelWidth
        let panelInset = (Self.canvasWidth - panelWidth) / 2
        let panelLeft = min(
            max(origin.x + panelInset, visible.minX + 8),
            visible.maxX - panelWidth - 8
        )
        let x = panelLeft - panelInset
        let top = min(max(origin.y + Self.canvasHeight, visible.minY + 160), visible.maxY - 8)
        return CGPoint(x: x.rounded(), y: (top - Self.canvasHeight).rounded())
    }

    // MARK: - Floating panel

    private func showFloating() {
        rebuildPanelIfNeeded()
        guard let panel else { return }
        if !panel.isVisible {
            windowAnimator?.stop()
            panel.setFrameOrigin(lastFloatingOrigin ?? defaultFloatingOrigin())
        }
        panel.alphaValue = 1
        panel.ignoresMouseEvents = false
        startPointerTracking()
        ScreenShareExclusion.apply(to: panel)
        panel.orderFrontRegardless()
    }

    private func hideFloating() {
        stopPointerTracking()
        windowAnimator?.stop()
        panel?.orderOut(nil)
    }

    private func animator() -> WindowSpringAnimator? {
        if windowAnimator == nil, let panel {
            windowAnimator = WindowSpringAnimator(window: panel)
        }
        return windowAnimator
    }

    // MARK: - The meeting window

    /// Opens the meeting in its own window, in `frame` when it's given (tiled to half the
    /// screen by dragging the overlay to an edge).
    func openAsWindow(frame: NSRect? = nil) {
        tileSnap.clear()
        presentation = .expanded
        sessionManager?.setOverlayDock(.window)
        hideFloating()
        meetingWindow.show(frame: frame)
    }

    /// The meeting window goes back to the floating overlay, where it last floated.
    func floatFromWindow() {
        presentation = .expanded
        meetingWindow.hide()
        sessionManager?.setOverlayDock(.floating)
        windowAnimator?.stop()
        if let panel {
            panel.setFrameOrigin(lastFloatingOrigin ?? defaultFloatingOrigin())
        }
        showFloating()
    }

    var isMeetingWindowVisible: Bool { meetingWindow.isVisible }

    /// The meeting window was dragged by its title bar away from where it was: it turns back
    /// into the floating overlay under the pointer, held by its toolbar, and the same drag
    /// carries it on (`carryFloatingFromWindow`, `releaseFloatingFromWindow`). Carried to a
    /// screen edge it tiles as a window again.
    func beginFloatingFromWindowDrag() {
        presentation = .expanded
        rebuildPanelIfNeeded()
        guard let panel else { return }
        windowAnimator?.stop()
        sessionManager?.setOverlayDock(.floating)
        panel.setFrameOrigin(origin(forPointer: NSEvent.mouseLocation))
        showFloating()
        floatingDragBegan()
    }

    func carryFloatingFromWindow() {
        guard let panel, dock == .floating else { return }
        panel.setFrameOrigin(origin(forPointer: NSEvent.mouseLocation))
        floatingDragMoved()
    }

    func releaseFloatingFromWindow(velocity: CGVector) {
        guard dock == .floating else { return }
        floatingDragEnded(velocity: velocity)
    }

    private func origin(forPointer mouse: CGPoint) -> CGPoint {
        CGPoint(
            x: mouse.x - windowGrabOffset.x,
            y: mouse.y + windowGrabOffset.y - Self.canvasHeight
        )
    }

    #if DEBUG
    func debugToggleMeetingWindowFullScreen() {
        meetingWindow.toggleFullScreen()
    }
    #endif

    // MARK: - Displays

    /// Whether the overlay is on the display under the pointer (true when nothing is showing).
    /// The meeting window stays wherever the user put it, so it always counts.
    var isOnActiveScreen: Bool {
        if dock == .window { return true }
        guard let screen = Self.activeScreen(), let panel, panel.isVisible else { return true }
        return screen.frame.contains(Self.topCenter(ofCanvasAt: panel.frame.origin))
    }

    /// The display the user is working on: the one under the pointer.
    static func activeScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    /// Moves the floating panel to the display under the pointer. It keeps its spot if it's
    /// already there.
    private func moveToActiveScreen() {
        guard dock == .floating, let screen = Self.activeScreen() else { return }
        let isPanelVisible = panel?.isVisible == true
        let current = isPanelVisible ? panel?.frame.origin : lastFloatingOrigin
        if let current, screen.frame.contains(Self.topCenter(ofCanvasAt: current)) { return }
        let origin = defaultFloatingOrigin(on: screen)
        lastFloatingOrigin = origin
        if isPanelVisible, let panel {
            windowAnimator?.stop()
            panel.setFrameOrigin(origin)
        }
    }

    // MARK: - Clicks through the canvas

    /// The window is a transparent canvas much bigger than the panel, and a transparent window
    /// still takes the clicks on it. So it takes the mouse only while the pointer is over
    /// something drawn.
    private func startPointerTracking() {
        guard pointerTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pointerTimer = timer
    }

    private func stopPointerTracking() {
        pointerTimer?.invalidate()
        pointerTimer = nil
    }

    private func pointerTick() {
        guard let panel, panel.isVisible else { return }
        let mouse = NSEvent.mouseLocation
        let frame = panel.frame
        let point = CGPoint(x: mouse.x - frame.minX, y: frame.maxY - mouse.y)
        let isOverDrawn = motion.hitRects.values.contains { $0.insetBy(dx: -4, dy: -4).contains(point) }
        // A press that started on the panel keeps the mouse until it's released: dragging the
        // resize handle or the panel carries the pointer off what's drawn.
        let isHoldingPress = NSEvent.pressedMouseButtons & 1 != 0 && !panel.ignoresMouseEvents
        let ignoresMouse = !(isOverDrawn || isHoldingPress)
        if panel.ignoresMouseEvents != ignoresMouse {
            panel.ignoresMouseEvents = ignoresMouse
        }
    }

    /// The top middle of the drawn panel, which decides what display it's on.
    private static func topCenter(ofCanvasAt origin: CGPoint) -> CGPoint {
        CGPoint(x: origin.x + canvasWidth / 2, y: origin.y + canvasHeight - 1)
    }

    /// Centered at the top of the display, just under the menu bar.
    private func defaultFloatingOrigin(on screen: NSScreen? = nil) -> CGPoint {
        guard let screen = screen ?? Self.activeScreen() else { return .zero }
        let visible = screen.visibleFrame
        let top = visible.maxY - 24
        return CGPoint(
            x: (visible.midX - Self.canvasWidth / 2).rounded(),
            y: top - Self.canvasHeight
        )
    }

    private func rebuildPanelIfNeeded() {
        guard panel == nil, let sessionManager else { return }

        let contentView = OverlayView(sessionManager: sessionManager)
            .frame(width: Self.canvasWidth)
            .environment(motion)
            .preferredColorScheme(.dark)

        let hostingView = FirstMouseHostingView(rootView: contentView)
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        // The window is a fixed-size canvas; SwiftUI sizes the visible panel.
        hostingView.sizingOptions = []

        let panel = KeyablePanel(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: Self.canvasWidth,
                height: Self.canvasHeight
            ),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Disabled so the bottom resize handle can receive drags. Move via the toolbar drag region.
        panel.isMovableByWindowBackground = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        // Keep the overlay on the dark variant regardless of system appearance.
        panel.appearance = NSAppearance(named: .darkAqua)
        let rootView = NSView()
        rootView.wantsLayer = true
        rootView.clipsToBounds = true
        panel.contentView = rootView
        rootView.addSubview(hostingView)

        if let contentView = panel.contentView {
            NSLayoutConstraint.activate([
                hostingView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                hostingView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                hostingView.topAnchor.constraint(equalTo: contentView.topAnchor),
                hostingView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            ])
        }

        ScreenShareExclusion.apply(to: panel)
        panel.setFrameOrigin(defaultFloatingOrigin())
        self.panel = panel
    }
}
