import AppKit
import Foundation
import OSLog
import UserNotifications

/// Local notifications, posted on this Mac by the app itself (no push service):
/// - a meeting's summary is ready, when Meets isn't the app in front;
/// - a call was detected while the overlay was hidden, with a Record button.
///
/// macOS asks for permission the first time one is posted. Each kind has a switch in
/// Settings ▸ General. In E2E runs nothing is posted (the Debug app shares the real app's
/// bundle ID, so a permission prompt would change the real app's setting): they're logged.
@MainActor
final class MeetingNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = MeetingNotifications()

    private static let callCategory = "call"
    private static let summaryCategory = "summary"
    private static let recordAction = "record"
    private static let callIdentifier = "detected-call"

    private weak var sessionManager: SessionManager?
    private let logger = Logger(subsystem: "johann.Meetly", category: "Notifications")
    private var isConfigured = false

    private var center: UNUserNotificationCenter? {
        #if DEBUG
        if E2EDriver.isActive { return nil }
        #endif
        return UNUserNotificationCenter.current()
    }

    func configure(sessionManager: SessionManager) {
        self.sessionManager = sessionManager
        guard !isConfigured, let center else { return }
        isConfigured = true
        center.delegate = self
        let record = UNNotificationAction(identifier: Self.recordAction, title: "Record", options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.callCategory, actions: [record], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.summaryCategory, actions: [], intentIdentifiers: []),
        ])
    }

    // MARK: Posting

    func summaryReady(for session: MeetingSession) {
        guard AppSettings.notifySummaryReady, !NSApp.isActive else { return }
        let content = UNMutableNotificationContent()
        content.title = "Summary ready"
        content.subtitle = session.displayTitle
        content.body = Self.firstSentence(of: session.summary?.summaryText ?? "")
        content.categoryIdentifier = Self.summaryCategory
        content.userInfo = ["meetingID": session.id.uuidString]
        content.threadIdentifier = "summaries"
        post(content, identifier: "summary-\(session.id.uuidString)")
    }

    func callDetected(_ meeting: DetectedMeeting) {
        guard AppSettings.notifyDetectedCalls else { return }
        let content = UNMutableNotificationContent()
        content.title = meeting.promptTitle
        content.body = meeting.startsAt == nil ? "Record and transcribe this call?" : "Record and transcribe this meeting?"
        content.categoryIdentifier = Self.callCategory
        content.interruptionLevel = .timeSensitive
        // One at a time: a newer call replaces it.
        post(content, identifier: Self.callIdentifier)
    }

    /// The call prompt was answered or the call ended: its notification is stale.
    func withdrawCall() {
        #if DEBUG
        if E2EDriver.isActive {
            E2EDriver.shared.log("notification withdrawn: call")
            return
        }
        #endif
        center?.removeDeliveredNotifications(withIdentifiers: [Self.callIdentifier])
        center?.removePendingNotificationRequests(withIdentifiers: [Self.callIdentifier])
    }

    private func post(_ content: UNMutableNotificationContent, identifier: String) {
        #if DEBUG
        if E2EDriver.isActive {
            E2EDriver.shared.log("notification \(identifier): \(content.title) | \(content.subtitle) | \(content.body)")
            return
        }
        #endif
        guard let center else { return }
        Task {
            do {
                // Asks the first time; later calls return the user's answer.
                guard try await center.requestAuthorization(options: [.alert, .sound]) else { return }
                try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
            } catch {
                logger.error("Couldn't post a notification: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static func firstSentence(of text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let end = trimmed.firstIndex(where: { ".!?".contains($0) }) else { return String(trimmed.prefix(160)) }
        return String(trimmed[...end].prefix(160))
    }

    // MARK: Responses

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let action = response.actionIdentifier
        let category = response.notification.request.content.categoryIdentifier
        let meetingID = (response.notification.request.content.userInfo["meetingID"] as? String).flatMap(UUID.init(uuidString:))
        await MainActor.run {
            self.handle(action: action, category: category, meetingID: meetingID)
        }
    }

    private func handle(action: String, category: String, meetingID: UUID?) {
        guard let sessionManager else { return }
        switch category {
        case Self.summaryCategory:
            if let meetingID { sessionManager.openMeeting(meetingID) }
        case Self.callCategory:
            if action == Self.recordAction {
                Task { await sessionManager.startMeeting() }
            } else if action == UNNotificationDefaultActionIdentifier {
                // Clicking it brings the prompt forward rather than recording at once.
                sessionManager.showOverlay(followingPointer: true)
            }
        default:
            break
        }
    }
}
