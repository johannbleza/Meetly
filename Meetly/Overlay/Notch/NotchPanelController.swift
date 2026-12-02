import AppKit
import OSLog
import SwiftUI

/// Borderless panel that sits over the notch, above the menu bar.
private final class NotchPanel: NSPanel {
    // Only made key on purpose, for the share picker (`makeKeyForPicker`). It has no text
    // fields, so `becomesKeyOnlyIfNeeded` keeps ordinary clicks from taking focus.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// ⌘V with an image on the clipboard, while the question field is open.
    var onImagePaste: (() -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command),
           event.charactersIgnoringModifiers?.lowercased() == "v",
           onImagePaste?() == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// The notch lives in the menu-bar strip, which AppKit would otherwise push windows out of.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Callbacks for the overlay being pulled out of the notch. Once the pull gives way, the overlay
/// controller pulls the floating overlay out of the notch under the pointer (`NotchTearOff`) and
/// keeps moving it for the rest of the drag. Points are AppKit screen coordinates.
@MainActor
protocol NotchPanelControllerDelegate: AnyObject {
    /// The pull gave way: the overlay starts coming out of the notch under `mouse`.
    func notchPullGaveWay(at mouse: CGPoint)
    /// `pull`: how far the pointer is below where the pull started.
    func notchPullMoved(to mouse: CGPoint, pull: CGFloat)
    /// `velocity` is in points per second, y up.
    func notchPullEnded(at mouse: CGPoint, pull: CGFloat, velocity: CGVector)
}

/// Shows the overlay as a shape growing out of the notch.
///
/// The panel is a fixed transparent canvas (`NotchMetrics.canvasSize`), and SwiftUI draws the
/// notch at whatever size the content needs. Because the canvas covers part of the menu bar,
/// the panel ignores the mouse everywhere except over the drawn shape; a pointer poll decides
/// which, rather than relying on clicks passing through transparent pixels.
@MainActor
final class NotchPanelController {
    let model: NotchModel
    weak var delegate: NotchPanelControllerDelegate?

    private var panel: NotchPanel?
    private weak var sessionManager: SessionManager?
    private var pointerTimer: Timer?
    private var hoverCandidateSince: TimeInterval?
    private var outsideSince: TimeInterval?
    private var isTrackingDrag = false
    /// The pull gave way: the rest of the drag belongs to the overlay coming out of the notch.
    private var hasGivenWay = false
    /// A DEBUG scripted pull is playing: no mouse button is down, and that's fine.
    private var isScriptedPull = false
    /// Screen point where the current pull started.
    private var dragStart: CGPoint?
    private var dragVelocity = VelocityTracker()
    private var orderOutTask: Task<Void, Never>?
    private var presentTask: Task<Void, Never>?
    private var screenObserver: NSObjectProtocol?

    /// How far the hovered notch can be dragged open before more drag starts pulling it off.
    static let maxHistoryHeight: CGFloat = 320
    private var historyAtDragStart: CGFloat = 0
    private var growsHistory = false
    /// The next drag came from the bottom pill: it resizes instead of pulling the notch off.
    private var isResizeDrag = false
    /// The screen the notch was last docked on, kept across display changes while it exists.
    private var preferredScreenFrame: CGRect?
    private let hoverDwell: TimeInterval = 0.12
    private let hoverExitDelay: TimeInterval = 0.3
    /// The cursor the pointer poll last set, so leaving the notch restores the arrow once.
    private var shownCursor: NSCursor?
    /// The drag pasteboard's change count while no button is down. A change during a press
    /// means a drag started, in any app.
    private var dragPasteboardBaseline = NSPasteboard(name: .drag).changeCount
    /// A file or image is being dragged somewhere on screen.
    private var isFileDragActive = false
    private static let logger = Logger(subsystem: "johann.Meetly", category: "NotchDrop")
    #if DEBUG
    /// Set by the demo's `drop*` steps in place of a real drag.
    var debugDropStage: NotchModel.DropStage?
    #endif
    /// How close a dragged file has to come before the notch opens a little toward it.
    private let dropApproachDistance: CGFloat = 150

    init() {
        let metrics = NotchMetrics.current() ?? NotchMetrics(
            screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            notchSize: CGSize(width: 180, height: 24),
            hasHardwareNotch: false
        )
        model = NotchModel(metrics: metrics)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshMetrics()
            }
        }
    }

    func configure(sessionManager: SessionManager) {
        self.sessionManager = sessionManager
    }

    var isVisible: Bool {
        panel?.isVisible == true
    }

    var metrics: NotchMetrics {
        model.metrics
    }

    // MARK: - Presenting

    /// Grows the notch out of the hardware notch (or fades in a virtual one).
    func present() {
        buildPanelIfNeeded()
        guard let panel else { return }
        cancelOrderOut()
        model.phase = .docked

        guard !panel.isVisible || !model.isPresented else { return }
        if !panel.isVisible {
            model.isPresented = false
            model.reach = 0
            model.pull = .zero
            panel.alphaValue = 1
            ScreenShareExclusion.apply(to: panel)
            panel.orderFrontRegardless()
            startPointerTracking()
        }
        // Let one frame draw at notch size so the growth is visible.
        presentTask?.cancel()
        presentTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard let self, !Task.isCancelled, self.model.phase == .docked else { return }
            withAnimation(OverlayPhysics.Springs.expand) {
                self.model.isPresented = true
            }
        }
    }

    /// Shrinks back into the notch, then orders the panel out.
    func dismiss() {
        presentTask?.cancel()
        guard let panel, panel.isVisible else { return }
        withAnimation(OverlayPhysics.Springs.collapse) {
            model.isPresented = false
            model.isHovering = false
            model.isComposing = false
            model.historyHeight = 0
            model.reach = 0
        }
        scheduleOrderOut(after: 0.45)
    }

    func setHiddenForCapture(_ isHidden: Bool) {
        panel?.alphaValue = isHidden ? 0 : 1
    }

    /// `SCContentSharingPicker` needs a key window or it cancels silently.
    func makeKeyForPicker() {
        present()
        panel?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Typing a question

    /// Opens the question field. The panel is non-activating, so it takes keyboard focus
    /// without pulling the call app out of the foreground.
    func beginComposing() {
        guard let panel else { return }
        model.isComposing = true
        model.isHovering = true
        panel.makeKey()
    }

    func endComposing() {
        model.isComposing = false
        panel?.resignKey()
    }

    // MARK: - Docking the floating overlay back in

    /// The floating overlay is being dragged nearby: reach toward it (0...1).
    func setReach(_ reach: CGFloat) {
        let reach = min(max(reach, 0), 1)
        if reach > 0 {
            buildPanelIfNeeded()
            guard let panel else { return }
            cancelOrderOut()
            if !panel.isVisible {
                model.isPresented = false
                model.phase = .receptive
                panel.alphaValue = 1
                ScreenShareExclusion.apply(to: panel)
                panel.orderFrontRegardless()
                startPointerTracking()
            } else if model.phase != .docked {
                model.phase = .receptive
            }
        }
        // Reaching or letting go always counts, however small: a reach that eased down to a
        // hair above 0 and then let go would otherwise never order the panel back out.
        guard abs(model.reach - reach) > 0.005 || (reach == 0) != (model.reach == 0) else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
            model.reach = reach
        }
        if reach == 0, model.phase == .receptive {
            scheduleOrderOut(after: 0.4)
        }
    }

    /// Orders the notch in, ready to reach for a window about to be sucked into it, so its
    /// first layout and draw don't land mid-genie and stall it.
    func prepareToReceive() {
        buildPanelIfNeeded()
        guard let panel, !panel.isVisible else { return }
        cancelOrderOut()
        model.isPresented = false
        model.phase = .receptive
        model.reach = 0
        panel.alphaValue = 1
        ScreenShareExclusion.apply(to: panel)
        panel.orderFrontRegardless()
        startPointerTracking()
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
    }

    // MARK: - The main window's genie

    /// Where the main window's genie funnels into (CoreGraphics global space): a mouth a little
    /// narrower than the notch, just inside its bottom edge, so the notch hides it.
    func genieTarget() -> GenieTarget {
        let body = restingBody()
        let canvas = panel?.frame ?? model.metrics.canvasFrame
        let primaryHeight = NSScreen.screens.first?.frame.height ?? canvas.maxY
        let notchBottom = canvas.maxY - body.maxY
        return GenieTarget(
            centerX: canvas.minX + body.midX,
            y: primaryHeight - notchBottom - 4,
            width: max(model.metrics.notchSize.width - 40, 60)
        )
    }

    /// A window (the main window, or the floating overlay) pours back out of the notch: shrink
    /// to a notch reaching for it, which lets go (`setReach`) as the window comes out.
    func beginPouringOut() {
        buildPanelIfNeeded()
        guard let panel else { return }
        cancelOrderOut()
        presentTask?.cancel()
        if !panel.isVisible {
            model.isPresented = false
            model.reach = 0
            model.pull = .zero
            panel.alphaValue = 1
            ScreenShareExclusion.apply(to: panel)
            panel.orderFrontRegardless()
            startPointerTracking()
        }
        model.phase = .receptive
        withAnimation(OverlayPhysics.Springs.collapse) {
            model.isPresented = false
            model.isHovering = false
            model.isComposing = false
            model.historyHeight = 0
            model.reach = 1
        }
    }

    /// A window has been sucked in: the notch gulps and opens with a wobble.
    func absorb() {
        buildPanelIfNeeded()
        guard let panel else { return }
        cancelOrderOut()
        presentTask?.cancel()
        if !panel.isVisible {
            panel.alphaValue = 1
            ScreenShareExclusion.apply(to: panel)
            panel.orderFrontRegardless()
            startPointerTracking()
        }
        model.phase = .docked
        OverlayPhysics.haptic(.alignment)
        withAnimation(.spring(response: 0.16, dampingFraction: 0.9)) {
            model.absorbPulse = 1
            model.reach = 0
        }
        withAnimation(OverlayPhysics.Springs.gulp) {
            model.isPresented = true
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(110))
            withAnimation(OverlayPhysics.Springs.gulp) {
                self?.model.absorbPulse = 0
            }
        }
    }

    /// The hardware notch (or where the virtual one sits), in window coordinates.
    private func restingBody() -> CGRect {
        let notch = model.metrics.notchSize
        return CGRect(
            x: NotchMetrics.canvasSize.width / 2 - notch.width / 2 + 6,
            y: 0,
            width: notch.width - 12,
            height: notch.height
        )
    }

    // MARK: - Pulling the overlay out

    /// The overlay left the notch without a drag (or is being shown floating): just retract.
    func retractForFloating() {
        guard isVisible else { return }
        model.phase = .detached
        withAnimation(OverlayPhysics.Springs.collapse) {
            model.isPresented = false
            model.isHovering = false
            model.isComposing = false
            model.historyHeight = 0
            model.pull = .zero
        }
        scheduleOrderOut(after: 0.5)
    }

    // MARK: - Pulling (called by the notch view's drag gesture)

    /// Works in screen coordinates from `NSEvent.mouseLocation`, because the drag keeps
    /// steering the floating overlay long after it leaves this panel.
    func pullChanged(translation: CGSize, resizing: Bool = false) {
        trackPull(to: NSEvent.mouseLocation, translation: translation, resizing: resizing)
    }

    /// `translation` is the gesture's own (y down), used once to recover where the pull began.
    private func trackPull(to mouse: CGPoint, translation: CGSize, resizing: Bool) {
        if dragStart == nil {
            let start = CGPoint(x: mouse.x - translation.width, y: mouse.y + translation.height)
            dragStart = start
            isResizeDrag = resizing
            dragVelocity.reset()
            dragVelocity.add(start)
            isTrackingDrag = true
            hasGivenWay = false
            panel?.ignoresMouseEvents = false
            growsHistory = isResizeDrag && model.canGrowHistory
            historyAtDragStart = model.historyHeight
        }
        guard let start = dragStart else { return }
        dragVelocity.add(mouse)
        dragChanged(
            translation: CGSize(width: mouse.x - start.x, height: start.y - mouse.y),
            mouse: mouse
        )
    }

    /// The bottom pill's drag: same tracking as a pull, but it only changes the height.
    func resizeChanged(translation: CGSize) {
        pullChanged(translation: translation, resizing: true)
    }

    func resizeEnded() {
        pullEnded()
    }

    func pullEnded() {
        endPull(at: NSEvent.mouseLocation)
    }

    private func endPull(at mouse: CGPoint) {
        guard let start = dragStart else { return }
        dragVelocity.add(mouse)
        dragStart = nil
        dragEnded(
            translation: CGSize(width: mouse.x - start.x, height: start.y - mouse.y),
            mouse: mouse,
            velocity: dragVelocity.velocity()
        )
    }

    /// `translation` is in points with down and right positive.
    private func dragChanged(translation: CGSize, mouse: CGPoint) {
        if hasGivenWay {
            delegate?.notchPullMoved(to: mouse, pull: translation.height)
            return
        }
        guard canTearOff else { return }

        // Dragging the bottom pill only resizes; it never pulls the notch off.
        if isResizeDrag {
            guard growsHistory else { return }
            let wanted = historyAtDragStart + translation.height
            let maxHeight = Self.maxHistoryHeight
            // A tight spring instead of no animation: drag events arrive unevenly, and the
            // spring smooths them into one continuous motion at the display's refresh rate.
            withAnimation(OverlayPhysics.Springs.track) {
                if wanted < 0 {
                    model.historyHeight = -OverlayPhysics.rubberband(-wanted, limit: 14)
                } else if wanted > maxHeight {
                    model.historyHeight = maxHeight + OverlayPhysics.rubberband(wanted - maxHeight, limit: 30)
                } else {
                    model.historyHeight = wanted
                }
            }
            return
        }
        if updatePull(translation) {
            giveWay(at: mouse)
        }
    }

    /// Stretches the notch for a pull of `translation` (down and right positive).
    /// Returns true once it's far enough to give way.
    @discardableResult
    private func updatePull(_ translation: CGSize) -> Bool {
        if translation.height >= NotchTearOff.giveWay {
            return true
        }
        let down = max(translation.height, 0)
        let up = min(translation.height, 0)
        // The notch only gives a little, then the overlay starts coming out of it.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            model.pull = CGSize(
                width: OverlayPhysics.rubberband(translation.width, limit: 18),
                height: OverlayPhysics.rubberband(down, limit: 18, coefficient: 0.6)
                    + OverlayPhysics.rubberband(up, limit: 10)
            )
        }
        return false
    }

    /// `velocity` is in AppKit screen coordinates (y up).
    private func dragEnded(translation: CGSize, mouse: CGPoint, velocity: CGVector) {
        defer {
            isTrackingDrag = false
            hasGivenWay = false
        }

        if hasGivenWay {
            delegate?.notchPullEnded(at: mouse, pull: translation.height, velocity: velocity)
            return
        }
        let downVelocity = -velocity.dy
        if isResizeDrag {
            isResizeDrag = false
            guard growsHistory else { return }
            // Too small to be useful: close it again. Otherwise it stays where it was let go.
            let settled: CGFloat = model.historyHeight < 40 ? 0 : min(model.historyHeight, Self.maxHistoryHeight)
            withAnimation(OverlayPhysics.Springs.snapBack(displacement: model.historyHeight - settled, velocity: downVelocity)) {
                model.historyHeight = settled
            }
            return
        }
        // A flick so quick the drag never reported the give-way: it still comes out.
        if canTearOff, translation.height >= NotchTearOff.giveWay, downVelocity >= NotchTearOff.flickVelocity {
            giveWay(at: mouse)
            delegate?.notchPullEnded(at: mouse, pull: translation.height, velocity: velocity)
            return
        }

        withAnimation(OverlayPhysics.Springs.snapBack(displacement: model.pull.height, velocity: downVelocity)) {
            model.pull = .zero
        }
    }

    private var canTearOff: Bool {
        model.phase == .docked && model.isPresented
    }

    /// The pull gives way: the notch closes into one reaching for the funnel the floating
    /// overlay is pulled out of (`setReach` lets it go, `absorb` takes it back).
    private func giveWay(at mouse: CGPoint) {
        hasGivenWay = true
        OverlayPhysics.haptic(.levelChange)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            model.pull = .zero
        }
        beginPouringOut()
        delegate?.notchPullGaveWay(at: mouse)
    }

    #if DEBUG
    private var scriptedPullTask: Task<Void, Never>?

    /// Plays a pull as if the pointer dragged the notch from its middle along `path` (seconds
    /// from the start, offsets in points with down and right positive), then lets go. For
    /// recording the tear-off without a mouse (`SessionManager.debugApplyNotchDemo`).
    func debugScriptedPull(_ path: [(time: Double, offset: CGSize)]) {
        guard let last = path.last, isVisible else { return }
        scriptedPullTask?.cancel()
        let shape = screenRect(forWindowRect: model.shapeFrame)
        let origin = shape.isEmpty
            ? CGPoint(x: model.metrics.centerX, y: model.metrics.screenFrame.maxY - model.metrics.notchSize.height / 2)
            : CGPoint(x: shape.midX, y: shape.midY)
        func point(at time: Double) -> (mouse: CGPoint, offset: CGSize) {
            var offset = last.offset
            for (from, to) in zip(path, path.dropFirst()) where time <= to.time {
                let t = to.time > from.time ? (time - from.time) / (to.time - from.time) : 1
                let progress = CGFloat(min(max(t, 0), 1))
                offset = CGSize(
                    width: from.offset.width + (to.offset.width - from.offset.width) * progress,
                    height: from.offset.height + (to.offset.height - from.offset.height) * progress
                )
                break
            }
            return (CGPoint(x: origin.x + offset.width, y: origin.y - offset.height), offset)
        }
        isScriptedPull = true
        scriptedPullTask = Task { @MainActor [weak self] in
            let began = CACurrentMediaTime()
            while let self, !Task.isCancelled {
                let time = min(CACurrentMediaTime() - began, last.time)
                let sample = point(at: time)
                self.trackPull(to: sample.mouse, translation: sample.offset, resizing: false)
                if time >= last.time {
                    self.endPull(at: sample.mouse)
                    break
                }
                try? await Task.sleep(for: .milliseconds(8))
            }
            self?.isScriptedPull = false
        }
    }
    #endif

    // MARK: - Panel

    private func buildPanelIfNeeded() {
        guard panel == nil, let sessionManager else { return }

        let rootView = NotchOverlayView(sessionManager: sessionManager, model: model, controller: self)
            .environment(model)
            .frame(width: NotchMetrics.canvasSize.width, height: NotchMetrics.canvasSize.height)
            .preferredColorScheme(.dark)

        let hostingView = FirstMouseHostingView(rootView: rootView)
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(origin: .zero, size: NotchMetrics.canvasSize)
        hostingView.autoresizingMask = [.width, .height]

        let panel = NotchPanel(
            contentRect: model.metrics.canvasFrame,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = hostingView
        panel.setFrame(model.metrics.canvasFrame, display: false)
        ScreenShareExclusion.apply(to: panel)
        panel.onImagePaste = { [weak self, weak sessionManager] in
            guard let self, let sessionManager, self.model.isComposing, sessionManager.isMeetingActive else {
                return false
            }
            let images = ClipboardImageReader.readImages()
            guard !images.isEmpty else { return false }
            withAnimation(AttachmentMotion.pop) {
                sessionManager.pendingQuestionImages.append(contentsOf: images)
            }
            return true
        }
        self.panel = panel
    }

    /// Moves the notch to another display's notch (real or virtual). Only while it isn't showing
    /// content there, e.g. when the floating overlay is being carried toward another screen.
    func move(to metrics: NotchMetrics) {
        guard metrics != model.metrics else { return }
        preferredScreenFrame = metrics.screenFrame
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            model.reach = 0
            model.metrics = metrics
        }
        panel?.setFrame(metrics.canvasFrame, display: true)
    }

    /// Moves the notch to another display even while it's showing: it closes at once, and the
    /// next `present()` grows it out of the new display's notch.
    func relocate(to metrics: NotchMetrics) {
        guard metrics != model.metrics else { return }
        presentTask?.cancel()
        if model.isComposing {
            endComposing()
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            model.isPresented = false
            model.isHovering = false
            model.historyHeight = 0
            model.pull = .zero
        }
        move(to: metrics)
    }

    private func refreshMetrics() {
        let preferred = preferredScreenFrame.flatMap { frame in
            NSScreen.screens.first(where: { $0.frame == frame }).map(NotchMetrics.metrics(for:))
        }
        guard let metrics = preferred ?? NotchMetrics.current(), metrics != model.metrics else { return }
        model.metrics = metrics
        panel?.setFrame(metrics.canvasFrame, display: true)
    }

    private func scheduleOrderOut(after delay: TimeInterval) {
        orderOutTask?.cancel()
        orderOutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            // Ordering out mid-drag would strand the drag's event loop.
            while self.isTrackingDrag {
                try? await Task.sleep(for: .milliseconds(50))
                if Task.isCancelled { return }
            }
            guard !self.model.isPresented, self.model.reach == 0 else { return }
            self.panel?.orderOut(nil)
            self.stopPointerTracking()
            self.model.isHovering = false
            self.model.phase = .docked
        }
    }

    private func cancelOrderOut() {
        orderOutTask?.cancel()
        orderOutTask = nil
    }

    // MARK: - Pointer

    private func startPointerTracking() {
        guard pointerTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pointerTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pointerTimer = timer
    }

    private func stopPointerTracking() {
        pointerTimer?.invalidate()
        pointerTimer = nil
        hoverCandidateSince = nil
        outsideSince = nil
        panel?.ignoresMouseEvents = true
        restoreCursor()
    }

    private func pointerTick() {
        guard let panel, panel.isVisible else { return }
        // A gesture can be cancelled without an end callback; don't stay stuck mid-pull.
        if isTrackingDrag, NSEvent.pressedMouseButtons & 1 == 0, !isScriptedPull {
            pullEnded()
        }
        let mouse = NSEvent.mouseLocation
        let isInside = model.isPresented && model.phase == .docked && hitRect().contains(mouse)

        // A file dragged from another app: the notch opens into a drop tray. Taking the mouse
        // only over the drawn shape lets the drag reach the SwiftUI drop target there, and
        // the hover state and cursor stay out of it.
        if updateFileDrag(mouse: mouse) {
            let ignoresMouse = !isInside
            if panel.ignoresMouseEvents != ignoresMouse {
                panel.ignoresMouseEvents = ignoresMouse
            }
            hoverCandidateSince = nil
            outsideSince = nil
            return
        }

        // A press that started on the notch keeps the mouse until it's released: a fast pull
        // carries the pointer off the notch before the drag gesture reports its first change,
        // and letting go of the mouse then would hand the rest of the drag to whatever is below.
        let isHoldingPress = NSEvent.pressedMouseButtons & 1 != 0 && !panel.ignoresMouseEvents
        let ignoresMouse = !(isInside || isTrackingDrag || isHoldingPress)
        if panel.ignoresMouseEvents != ignoresMouse {
            panel.ignoresMouseEvents = ignoresMouse
        }
        updateCursor(mouse: mouse, isInside: isInside)

        let now = ProcessInfo.processInfo.systemUptime
        if isInside {
            outsideSince = nil
            guard !model.isHovering else { return }
            if let since = hoverCandidateSince {
                if now - since >= hoverDwell {
                    model.isHovering = true
                }
            } else {
                hoverCandidateSince = now
            }
        } else {
            hoverCandidateSince = nil
            guard model.isHovering, !isTrackingDrag, !model.isComposing, !model.isShowingSettings else { return }
            if let since = outsideSince {
                if now - since >= hoverExitDelay {
                    withAnimation(OverlayPhysics.Springs.collapse) {
                        if !model.isShowingAnswer {
                            model.historyHeight = 0
                        }
                        model.isHovering = false
                    }
                    outsideSince = nil
                }
            } else {
                outsideSince = now
            }
        }
    }

    // MARK: - Dropping files

    /// Spots a file or image being dragged anywhere on screen and opens the drop tray as it
    /// nears the notch. Returns whether a file drag is under way.
    private func updateFileDrag(mouse: CGPoint) -> Bool {
        #if DEBUG
        if let debugDropStage {
            if debugDropStage != model.dropStage {
                withAnimation(debugDropStage == .none ? OverlayPhysics.Springs.collapse : OverlayPhysics.Springs.expand) {
                    model.dropStage = debugDropStage
                }
            }
            if debugDropStage == .none { self.debugDropStage = nil }
            return false
        }
        #endif
        let pasteboard = NSPasteboard(name: .drag)
        if NSEvent.pressedMouseButtons & 1 == 0 {
            dragPasteboardBaseline = pasteboard.changeCount
            isFileDragActive = false
        } else if !isFileDragActive, !isTrackingDrag, pasteboard.changeCount != dragPasteboardBaseline {
            // Type names only: reading the data itself can be refused for another app's drag.
            let types = pasteboard.types ?? []
            isFileDragActive = DroppedAttachments.canAccept(pasteboardTypes: types)
            dragPasteboardBaseline = pasteboard.changeCount
            let typeList = types.map(\.rawValue).joined(separator: ",")
            Self.logger.notice("Drag started: accepted=\(self.isFileDragActive, privacy: .public) presented=\(self.model.isPresented, privacy: .public) docked=\(self.model.phase == .docked, privacy: .public) canTakeDrop=\(self.sessionManager?.canTakeDrop == true, privacy: .public) types=\(typeList, privacy: .public)")
        }

        var stage = NotchModel.DropStage.none
        if isFileDragActive, model.isPresented, model.phase == .docked,
           sessionManager?.canTakeDrop == true {
            let rect = hitRect()
            if rect.contains(mouse) {
                stage = .over
            } else if rect.insetBy(dx: -dropApproachDistance, dy: -dropApproachDistance).contains(mouse) {
                stage = .near
            }
        }
        if stage != model.dropStage {
            withAnimation(stage == .none ? OverlayPhysics.Springs.collapse : OverlayPhysics.Springs.expand) {
                model.dropStage = stage
            }
        }
        return isFileDragActive
    }

    // MARK: - Cursor

    /// The panel flips `ignoresMouseEvents` and is rarely key, so cursor rects and SwiftUI
    /// hover pushes don't stick; the poll sets the cursor itself. Buttons keep their own.
    private func updateCursor(mouse: CGPoint, isInside: Bool) {
        let cursor: NSCursor?
        if isTrackingDrag {
            cursor = isResizeDrag ? .resizeUpDown : .closedHand
        } else if isInside {
            if contains(model.grabberFrame, mouse, padding: 4) {
                cursor = model.canGrowHistory ? .resizeUpDown : .openHand
            } else if model.controlFrames.values.contains(where: { contains($0, mouse, padding: 0) }) {
                shownCursor = nil
                return
            } else {
                cursor = canTearOff ? .openHand : .arrow
            }
        } else {
            restoreCursor()
            return
        }
        // Set every tick while over the notch: AppKit resets to the arrow on mouse moves.
        cursor?.set()
        shownCursor = cursor
    }

    private func restoreCursor() {
        guard let shown = shownCursor else { return }
        shownCursor = nil
        if shown != .arrow { NSCursor.arrow.set() }
    }

    private func contains(_ windowRect: CGRect, _ point: CGPoint, padding: CGFloat) -> Bool {
        guard !windowRect.isEmpty else { return false }
        return screenRect(forWindowRect: windowRect).insetBy(dx: -padding, dy: -padding).contains(point)
    }

    /// The drawn notch in screen coordinates, padded a little so edges are easy to hit.
    private func hitRect() -> CGRect {
        var rect = screenRect(forWindowRect: model.shapeFrame)
        if rect.isEmpty {
            let notch = model.metrics.notchSize
            rect = CGRect(
                x: model.metrics.centerX - notch.width / 2,
                y: model.metrics.screenFrame.maxY - notch.height,
                width: notch.width,
                height: notch.height
            )
        }
        return rect.insetBy(dx: -8, dy: -6)
    }

    /// Converts a frame from SwiftUI's top-left window space into AppKit screen space.
    private func screenRect(forWindowRect rect: CGRect) -> CGRect {
        guard !rect.isEmpty else { return .zero }
        let canvas = panel?.frame ?? model.metrics.canvasFrame
        return CGRect(
            x: canvas.minX + rect.minX,
            y: canvas.maxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }
}
