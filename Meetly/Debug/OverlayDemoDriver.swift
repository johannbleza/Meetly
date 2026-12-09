#if DEBUG
import Foundation

/// Steps the overlay through scripted states so it can be screen-recorded and tuned.
///
/// Launch a Debug build with `-MeetlyOverlayDemo YES`, then post a `johann.Meetly.debug.overlay`
/// distributed notification whose object is a step name (see
/// `SessionManager.debugApplyOverlayDemo`). Nothing touches audio, saved meetings or the AI tools.
@MainActor
final class OverlayDemoDriver {
    static let shared = OverlayDemoDriver()

    private var observer: NSObjectProtocol?

    private init() {}

    func startIfRequested(sessionManager: SessionManager) {
        guard observer == nil, UserDefaults.standard.bool(forKey: "MeetlyOverlayDemo") else { return }
        sessionManager.isOverlayDemoActive = true
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("johann.Meetly.debug.overlay"),
            object: nil,
            queue: .main
        ) { [weak sessionManager] notification in
            let step = notification.object as? String ?? ""
            MainActor.assumeIsolated {
                sessionManager?.debugApplyOverlayDemo(step)
            }
        }
    }
}
#endif
