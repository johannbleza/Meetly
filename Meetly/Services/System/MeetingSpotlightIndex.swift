import CoreSpotlight
import Foundation
import OSLog
import SwiftData
import UniformTypeIdentifiers

/// Keeps the meetings in Spotlight's on-device index: title, date, summary sections, tags,
/// invitees and the start of the transcript. Clicking a result opens the meeting
/// (`AppDelegate`, `CSSearchableItemActionType`). Synced after the store saves, skipped while a
/// recording runs (each transcript line saves), and emptied when the setting is turned off.
@MainActor
final class MeetingSpotlightIndex {
    static let shared = MeetingSpotlightIndex()
    static let domain = "johann.Meetly.meetings"

    private var context: ModelContext?
    private var isBusy: () -> Bool = { false }
    /// What each indexed meeting looked like when it was indexed, to index only what changed.
    private var fingerprints: [UUID: String] = [:]
    private var observer: NSObjectProtocol?
    private var pending: Task<Void, Never>?
    private let logger = Logger(subsystem: "johann.Meetly", category: "Spotlight")

    private init() {}

    func configure(context: ModelContext, isBusy: @escaping () -> Bool) {
        guard self.context == nil else { return }
        self.context = context
        self.isBusy = isBusy
        observer = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MeetingSpotlightIndex.shared.scheduleSync() }
        }
        if AppSettings.indexInSpotlight {
            // A full pass at launch: the index may have been cleared or the store replaced.
            fingerprints = [:]
            scheduleSync(after: .seconds(3))
        }
    }

    func scheduleSync(after delay: Duration = .seconds(2)) {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.sync()
        }
    }

    /// The setting changed: index everything, or remove everything.
    func settingChanged() {
        if AppSettings.indexInSpotlight {
            fingerprints = [:]
            scheduleSync(after: .zero)
        } else {
            pending?.cancel()
            fingerprints = [:]
            removeAll()
        }
    }

    private func sync() {
        guard AppSettings.indexInSpotlight, let context else { return }
        guard !isBusy() else {
            scheduleSync(after: .seconds(10))
            return
        }
        guard let sessions = try? context.fetch(FetchDescriptor<MeetingSession>()) else { return }
        var changed: [CSSearchableItem] = []
        var seen = Set<UUID>()
        for session in sessions {
            seen.insert(session.id)
            let fingerprint = Self.fingerprint(session)
            guard fingerprints[session.id] != fingerprint else { continue }
            fingerprints[session.id] = fingerprint
            changed.append(Self.item(for: session))
        }
        let removed = fingerprints.keys.filter { !seen.contains($0) }
        removed.forEach { fingerprints[$0] = nil }
        guard !changed.isEmpty || !removed.isEmpty else { return }
        write(changed, removing: removed.map(\.uuidString))
    }

    /// Cheap to compute for every meeting: what a reindex would notice, without building the text.
    private static func fingerprint(_ session: MeetingSession) -> String {
        let summary = session.summary
        return [
            session.displayTitle,
            session.tagList.joined(separator: ","),
            session.attendeesJSON ?? "",
            "\(session.isArchivedValue)",
            "\(session.segments.count)",
            "\(session.endedAt?.timeIntervalSince1970 ?? 0)",
            "\(summary?.generatedAt.timeIntervalSince1970 ?? 0)",
            "\(summary?.editedAt?.timeIntervalSince1970 ?? 0)",
        ].joined(separator: "|")
    }

    static func item(for session: MeetingSession) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: .text)
        attributes.title = session.displayTitle
        attributes.displayName = session.displayTitle
        attributes.contentCreationDate = session.startedAt
        attributes.contentModificationDate = session.summary?.editedAt ?? session.summary?.generatedAt ?? session.endedAt ?? session.startedAt
        attributes.duration = session.duration.map { NSNumber(value: $0) }
        attributes.keywords = session.tagList + ["meeting", "Meets"]
        if !session.attendees.isEmpty { attributes.participants = session.attendees }
        if let summary = session.summary {
            attributes.contentDescription = summary.summaryText
        } else {
            attributes.contentDescription = session.startedAt.formatted(date: .complete, time: .shortened)
        }
        attributes.textContent = textContent(for: session)
        let item = CSSearchableItem(uniqueIdentifier: session.id.uuidString, domainIdentifier: domain, attributeSet: attributes)
        item.expirationDate = .distantFuture
        return item
    }

    private static func textContent(for session: MeetingSession) -> String {
        var parts: [String] = []
        if let summary = session.summary {
            parts.append(summary.summaryText)
            parts += summary.keyPoints + summary.decisionList + summary.openQuestionList
            parts += summary.sortedActionItems.map(\.textWithAssignment)
        }
        var transcript = ""
        for segment in session.segments.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard transcript.count < 20_000 else { break }
            transcript += segment.text + "\n"
        }
        parts.append(transcript)
        return parts.joined(separator: "\n")
    }

    private func write(_ items: [CSSearchableItem], removing ids: [String]) {
        #if DEBUG
        // The Debug build shares the real app's bundle ID, so it would write into its index.
        if E2EDriver.isActive {
            E2EDriver.shared.log("spotlight index \(items.map { $0.attributeSet.title ?? "" }.sorted()) remove \(ids.count)")
            return
        }
        #endif
        let index = CSSearchableIndex.default()
        if !items.isEmpty {
            index.indexSearchableItems(items) { [logger] error in
                if let error { logger.error("index failed: \(error.localizedDescription, privacy: .public)") }
            }
        }
        if !ids.isEmpty {
            index.deleteSearchableItems(withIdentifiers: ids) { [logger] error in
                if let error { logger.error("delete failed: \(error.localizedDescription, privacy: .public)") }
            }
        }
    }

    private func removeAll() {
        #if DEBUG
        if E2EDriver.isActive {
            E2EDriver.shared.log("spotlight remove all")
            return
        }
        #endif
        CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [Self.domain]) { [logger] error in
            if let error { logger.error("remove all failed: \(error.localizedDescription, privacy: .public)") }
        }
    }
}
