import Foundation
import OSLog
import SwiftData

/// Deletes meetings older than the number of days the user chose (Settings ▸ Meetings; off by
/// default), with their audio. Pinned meetings and the one recording are always kept. Runs at
/// launch, every few hours, and when the setting changes (after the user confirms).
@MainActor
enum MeetingRetention {
    private static let key = "deleteMeetingsOlderThanDays"
    private static let logger = Logger(subsystem: "johann.Meetly", category: "Retention")
    private static var loop: Task<Void, Never>?
    private static weak var sessionManager: SessionManager?

    /// 0 is off. In E2E runs it lives in the test domain, so trying the setting can't touch the
    /// real app's.
    static var days: Int {
        get { max(0, AppSettings.testSafeDefaults.integer(forKey: key)) }
        set { AppSettings.testSafeDefaults.set(newValue, forKey: key) }
    }

    static func expired(olderThan days: Int, in context: ModelContext, keeping inUse: UUID?) -> [MeetingSession] {
        guard days > 0 else { return [] }
        let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: .now) ?? .distantPast
        // Started before the cutoff is a superset of last active before it, and cheap to fetch.
        let sessions = (try? context.fetch(FetchDescriptor<MeetingSession>(predicate: #Predicate { $0.startedAt < cutoff }))) ?? []
        return sessions.filter {
            $0.lastActivityAt < cutoff && !$0.isPinned && $0.id != inUse
                && TranscriptionJobs.shared.jobs[$0.id] == nil
        }
    }

    /// The meeting being recorded, which is never deleted (a continued one can be old).
    static var inUse: UUID? { sessionManager?.currentSession?.id }

    @discardableResult
    static func apply(context: ModelContext) -> Int {
        let inUse = Self.inUse
        let doomed = expired(olderThan: days, in: context, keeping: inUse)
        guard !doomed.isEmpty else { return 0 }
        for session in doomed {
            MeetingAudioLibrary.delete(for: session.id)
            context.delete(session)
        }
        try? context.save()
        logger.info("Deleted \(doomed.count) meetings older than \(days) days")
        return doomed.count
    }

    static func start(context: ModelContext, sessionManager: SessionManager) {
        self.sessionManager = sessionManager
        guard loop == nil else { return }
        loop = Task { @MainActor in
            while !Task.isCancelled {
                if days > 0 { apply(context: context) }
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }
}
