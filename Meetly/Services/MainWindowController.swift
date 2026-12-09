import AppKit

@MainActor
final class MainWindowController {
    static let shared = MainWindowController()
    /// The main window's scene (`MeetlyApp`).
    static let windowID = "main"

    /// Opens a new main window. Handed over by the menu bar label, the one view that exists when
    /// no window does (`MenuBarIconLabel`).
    var openWindow: (@MainActor () -> Void)?

    private weak var mainWindow: NSWindow?
    private var windowDelegate: MainWindowCloseDelegate?
    /// Asked SwiftUI for a window that hasn't registered yet: don't ask for a second one.
    private var isOpeningWindow = false

    private init() {}

    var window: NSWindow? {
        mainWindow
    }

    var isMainWindowVisible: Bool {
        mainWindow?.isVisible ?? false
    }

    func isMainWindow(_ window: NSWindow?) -> Bool {
        guard let window, let mainWindow else { return false }
        return window === mainWindow
    }

    func register(_ window: NSWindow) {
        guard !(window is NSPanel) else { return }
        mainWindow = window
        isOpeningWindow = false
        ScreenShareExclusion.apply(to: window)

        let delegate = MainWindowCloseDelegate()
        windowDelegate = delegate
        window.delegate = delegate
    }

    /// Launched at login: Meets starts in the menu bar. AppKit opens no new window for a login
    /// launch, but it restores the ones left open at logout ("Reopen windows when logging back
    /// in"), before `applicationDidFinishLaunching` and before they register here. They go back
    /// out at once and without the close animation, so the restored window is never seen.
    func startHidden() {
        for window in NSApp.windows where window.isVisible && window.styleMask.contains(.titled) && !(window is NSPanel) {
            let animation = window.animationBehavior
            window.animationBehavior = .none
            window.orderOut(nil)
            window.animationBehavior = animation
        }
    }

    func hideMainWindow() {
        mainWindow?.orderOut(nil)
    }

    func showMainWindow() {
        guard let mainWindow else {
            // There's none yet: a login launch makes none, and a restore can come back without it.
            if !isOpeningWindow, let openWindow {
                isOpeningWindow = true
                openWindow()
            }
            NSApplication.shared.activate(ignoringOtherApps: true)
            return
        }
        mainWindow.makeKeyAndOrderFront(nil)
        ScreenShareExclusion.apply(to: mainWindow)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

private final class MainWindowCloseDelegate: NSObject, NSWindowDelegate {
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }
}
