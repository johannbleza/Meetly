import AppKit
import SwiftUI

/// The meeting assistant as an ordinary window: the same answer card, transcript and ask bar
/// as the floating overlay, in one column, in a titled window the user can resize, tile next
/// to their call or take full screen (`OverlayDock.window`). Unlike the overlay panels it's a
/// normal-level window on one Space, because macOS only tiles and full-screens those.
@MainActor
final class MeetingWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    static let shared = MeetingWindowController()

    private(set) var window: NSWindow?
    private weak var sessionManager: SessionManager?
    /// Ordered out once it has left full screen (`hide()` while it was full screen).
    private var hidesAfterFullScreen = false
    /// A title-bar drag of the window (`trackDrags`): where it started, and whether it has
    /// already turned into the floating overlay.
    private var drag: (startMouse: CGPoint, startFrame: NSRect, isFloating: Bool, tracker: VelocityTracker)?
    private var moveObserver: NSObjectProtocol?
    private var dragMonitor: Any?
    /// Follows the pointer once the window has become the floating overlay. Polled, because
    /// the WindowServer's drag of the hidden window isn't guaranteed to keep sending events.
    private var carryTimer: Timer?
    /// How far the window is dragged before it becomes the floating overlay.
    private static let floatDistance: CGFloat = 24

    /// Narrow enough to tile a third of a laptop screen, wide enough to keep every control in
    /// the toolbar (the title gives way first).
    static let minSize = NSSize(width: 460, height: 420)
    private static let defaultSize = NSSize(width: 560, height: 760)
    private static let autosaveName = "MeetsMeetingWindow"

    func configure(sessionManager: SessionManager) {
        self.sessionManager = sessionManager
    }

    var isVisible: Bool {
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized
    }

    var isFullScreen: Bool {
        window?.styleMask.contains(.fullScreen) == true
    }

    /// Shows it where it last was, or in `frame` (tiled to a half of the screen).
    func show(frame: NSRect? = nil) {
        hidesAfterFullScreen = false
        let window = window ?? makeWindow()
        if let frame, !isFullScreen {
            window.setFrame(frame, display: false)
        }
        ScreenShareExclusion.apply(to: window)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.alphaValue = 1
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func hide() {
        guard let window, window.isVisible else { return }
        if isFullScreen {
            // Ordered out while full screen, it would leave an empty Space behind.
            hidesAfterFullScreen = true
            window.toggleFullScreen(nil)
            return
        }
        window.orderOut(nil)
    }

    func toggleFullScreen() {
        window?.toggleFullScreen(nil)
    }

    #if DEBUG
    /// Demo step `windowNarrow`: the smallest window, to check the toolbar.
    func debugShowNarrow() {
        show()
        window?.setContentSize(Self.minSize)
    }
    #endif

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Meets"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary, .managed]
        window.contentMinSize = Self.minSize
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = MeetingWindowStyle.background
        window.delegate = self
        window.tabbingMode = .disallowed
        let toolbar = NSToolbar(identifier: "MeetsMeetingWindow")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        if let sessionManager {
            let content = OverlayView(sessionManager: sessionManager, isWindow: true)
                .preferredColorScheme(.dark)
            window.contentView = NSHostingView(rootView: content)
        }

        // Reopens where the user last left it (tiled beside their call, say).
        if !window.setFrameUsingName(Self.autosaveName) {
            if let screen = NSScreen.main {
                let visible = screen.visibleFrame
                window.setFrame(
                    NSRect(
                        x: visible.maxX - Self.defaultSize.width - 24,
                        y: visible.maxY - Self.defaultSize.height - 24,
                        width: Self.defaultSize.width,
                        height: min(Self.defaultSize.height, visible.height - 48)
                    ),
                    display: false
                )
            }
        }
        window.setFrameAutosaveName(Self.autosaveName)
        self.window = window
        trackDrags(of: window)
        return window
    }

    // MARK: - Dragging it out

    /// Window mode is only for tiling: dragging the window by its title bar turns it back into
    /// the floating overlay, which the same drag carries on. The WindowServer moves the window,
    /// but the app still gets `willMove` as it starts (never for a move made in code), and every
    /// dragged event and the mouse-up through a local monitor (as `MainWindowController` does).
    private func trackDrags(of window: NSWindow) {
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willMoveNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, NSEvent.pressedMouseButtons & 1 != 0, !self.isFullScreen else { return }
                var tracker = VelocityTracker()
                tracker.add(NSEvent.mouseLocation)
                self.drag = (NSEvent.mouseLocation, window.frame, false, tracker)
            }
        }
        dragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.windowDragEvent(event)
            }
            return event
        }
    }

    private func windowDragEvent(_ event: NSEvent) {
        // Once it's the floating overlay, `carryTick` follows the pointer instead.
        guard var drag, !drag.isFloating, let window else { return }
        let mouse = NSEvent.mouseLocation
        drag.tracker.add(mouse)
        if event.type == .leftMouseUp || NSEvent.pressedMouseButtons & 1 == 0 {
            self.drag = nil
            return
        }
        guard hypot(mouse.x - drag.startMouse.x, mouse.y - drag.startMouse.y) >= Self.floatDistance,
              sessionManager?.isMeetingActive == true
        else {
            self.drag = drag
            return
        }
        // Hidden but still ordered in, so the WindowServer's drag (and its events) carry on.
        drag.isFloating = true
        self.drag = drag
        window.alphaValue = 0
        OverlayPanelController.shared.beginFloatingFromWindowDrag()
        carryTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.carryTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        carryTimer = timer
    }

    private func carryTick() {
        guard var drag, drag.isFloating, let window else {
            carryTimer?.invalidate()
            carryTimer = nil
            return
        }
        let overlay = OverlayPanelController.shared
        drag.tracker.add(NSEvent.mouseLocation)
        self.drag = drag
        guard NSEvent.pressedMouseButtons & 1 == 0 else {
            overlay.carryFloatingFromWindow()
            return
        }
        carryTimer?.invalidate()
        carryTimer = nil
        self.drag = nil
        // Put back where it was (so it reopens there), out of sight.
        window.orderOut(nil)
        window.setFrame(drag.startFrame, display: false)
        window.alphaValue = 1
        overlay.releaseFloatingFromWindow(velocity: drag.tracker.velocity())
    }

    // MARK: - NSToolbarDelegate

    private static let titleItem = NSToolbarItem.Identifier("meetingTitle")
    private static let controlsItem = NSToolbarItem.Identifier("meetingControls")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.titleItem, .flexibleSpace, Self.controlsItem]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let sessionManager else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.isBordered = false
        switch itemIdentifier {
        case Self.titleItem:
            item.view = NSHostingView(rootView: MeetingWindowTitle(sessionManager: sessionManager))
            item.label = "Meeting"
            // On a narrow window the status gives way first; the controls (and Stop) stay.
            item.visibilityPriority = .low
        case Self.controlsItem:
            item.view = NSHostingView(rootView: MeetingWindowControls(sessionManager: sessionManager))
            item.label = "Controls"
            item.visibilityPriority = .high
        default:
            return nil
        }
        return item
    }

    // MARK: - NSWindowDelegate

    /// The red button turns it back into the floating overlay; it never stops the recording.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sessionManager?.floatOverlayFromWindow()
        return false
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        guard hidesAfterFullScreen else { return }
        hidesAfterFullScreen = false
        window?.orderOut(nil)
    }
}

enum MeetingWindowStyle {
    static let background = NSColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1)
    /// The column fills an ordinary window, and stays readable on a wide or full-screen one,
    /// centered in it.
    static let columnMaxWidth: CGFloat = 1000
    /// Type sizes, larger than the floating overlay's: the window reads like an AI chat.
    static let transcriptFontSize: CGFloat = 16
    static let speakerFontSize: CGFloat = 12.5
    static let liveCaptionFontSize: CGFloat = 20
    static let answerFontSize: CGFloat = 17.5
    /// A long answer scrolls inside the card past this.
    static let answerMaxHeight: CGFloat = 340
}
