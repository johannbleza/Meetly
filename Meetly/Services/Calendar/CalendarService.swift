import EventKit
import Foundation
import OSLog

/// Reads the Mac's calendars, never writes them, and only once the user turns it on in
/// Settings ▸ Meetings (`AppSettings.useCalendar`). Events come from EventKit, so this works
/// with whatever accounts Calendar.app has, and nothing is sent anywhere.
///
/// Used to title a new meeting from the event in progress, keep its attendees, and offer an
/// upcoming meeting in the idle notch and overlay (`SessionManager.reconcileDetection`).
@MainActor
@Observable
final class CalendarService {
    struct Event: Equatable, Sendable {
        let id: String
        let title: String
        let start: Date
        let end: Date
        let attendees: [String]
    }

    static let shared = CalendarService()

    private(set) var status: EKAuthorizationStatus = EKEventStore.authorizationStatus(for: .event)
    /// Today's and tomorrow morning's timed events, refreshed every few minutes and on changes.
    private(set) var events: [Event] = []

    @ObservationIgnored private let store = EKEventStore()
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var changeObserver: NSObjectProtocol?
    @ObservationIgnored private let logger = Logger(subsystem: "johann.Meetly", category: "Calendar")

    private init() {}

    var hasAccess: Bool {
        #if DEBUG
        if Self.debugEvents != nil { return true }
        #endif
        return status == .fullAccess
    }

    var isEnabled: Bool { AppSettings.useCalendar && hasAccess }

    /// Asks macOS for calendar access (the first time, a system dialog). Returns whether it's granted.
    @discardableResult
    func requestAccess() async -> Bool {
        do {
            _ = try await store.requestFullAccessToEvents()
        } catch {
            logger.error("Calendar access failed: \(error.localizedDescription, privacy: .public)")
        }
        status = EKEventStore.authorizationStatus(for: .event)
        if hasAccess { start() }
        return hasAccess
    }

    /// Keeps `events` fresh while the calendar is turned on. Safe to call repeatedly.
    func start() {
        guard isEnabled, refreshTask == nil else { return }
        if changeObserver == nil {
            changeObserver = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
        events = []
    }

    func refresh() {
        #if DEBUG
        if let debug = Self.debugEvents {
            events = debug
            return
        }
        #endif
        guard isEnabled else { events = []; return }
        let now = Date()
        let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-12 * 3600), end: now.addingTimeInterval(12 * 3600), calendars: nil)
        events = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.status != .canceled && !Self.isDeclined($0) }
            .map { event in
                Event(
                    id: event.calendarItemIdentifier,
                    title: event.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                    start: event.startDate,
                    end: event.endDate,
                    attendees: Self.attendeeNames(of: event)
                )
            }
            .filter { !$0.title.isEmpty }
            .sorted { $0.start < $1.start }
    }

    /// The event a recording starting now belongs to: one under way, or starting within 5 minutes.
    /// The one that started most recently wins when several overlap.
    func currentEvent(at date: Date = .now) -> Event? {
        guard isEnabled else { return nil }
        let underway = events.filter { $0.start <= date && $0.end > date }
        if let latest = underway.max(by: { $0.start < $1.start }) { return latest }
        return events.first { $0.start > date && $0.start.timeIntervalSince(date) <= 5 * 60 }
    }

    /// An event to offer in the idle prompt: starting within 2 minutes, or started under 10 minutes ago.
    func eventToPrompt(at date: Date = .now) -> Event? {
        guard isEnabled else { return nil }
        return events.first { event in
            let untilStart = event.start.timeIntervalSince(date)
            return untilStart <= 2 * 60 && untilStart > -10 * 60 && event.end > date
        }
    }

    private static func isDeclined(_ event: EKEvent) -> Bool {
        event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false
    }

    /// Attendees other than the user, by name, else the address part of their email.
    private static func attendeeNames(of event: EKEvent) -> [String] {
        (event.attendees ?? [])
            .filter { !$0.isCurrentUser && $0.participantType != .room && $0.participantType != .resource }
            .compactMap { attendee in
                if let name = attendee.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, !name.contains("@") {
                    return name
                }
                let url = attendee.url.absoluteString
                return url.hasPrefix("mailto:") ? String(url.dropFirst("mailto:".count)) : nil
            }
    }

    #if DEBUG
    /// `-MeetlyFakeCalendar "Title|start offset s|duration s|Ann,Bob;Title2|…"` stands in for the
    /// real calendar (no permission prompt, nothing read), for tests.
    static let debugEvents: [Event]? = {
        guard let spec = UserDefaults.standard.string(forKey: "MeetlyFakeCalendar") else { return nil }
        let now = Date()
        return spec.split(separator: ";").compactMap { item in
            let parts = item.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 3, let offset = Double(parts[1]), let duration = Double(parts[2]) else { return nil }
            let start = now.addingTimeInterval(offset)
            return Event(
                id: "fake-\(parts[0])",
                title: parts[0],
                start: start,
                end: start.addingTimeInterval(duration),
                attendees: parts.count > 3 ? parts[3].split(separator: ",").map(String.init) : []
            )
        }
    }()
    #endif
}
