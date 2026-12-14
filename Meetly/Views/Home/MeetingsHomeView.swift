import SwiftData
import SwiftUI
import UniformTypeIdentifiers

enum MeetingListFilter: String, Hashable {
    case meetings, archived
}

enum MeetingListLayout: String, Hashable, CaseIterable {
    case list, grid, calendar

    /// Left to right in the layout control, so switching slides the right way.
    var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

/// The home page: a large Meetings (or Archived) title over the meeting being recorded, pinned
/// meetings, then every meeting grouped by day as a list, grid or calendar. Search lives in the
/// title bar.
struct MeetingsHomeView: View {
    @Environment(\.modelContext) private var modelContext
    @Bindable var sessionManager: SessionManager
    let activeSessions: [MeetingSession]
    let archivedSessions: [MeetingSession]
    @Binding var filter: MeetingListFilter
    @Binding var layout: MeetingListLayout
    /// The month shown in the calendar layout; owned by the shell so it survives opening a meeting.
    @Binding var calendarMonth: Date
    let onOpen: (MeetingSession) -> Void
    /// How far the list slides between Meetings and Archived: the page's width.
    let pageWidth: CGFloat
    @Binding var sessionPendingDelete: MeetingSession?

    /// Whether the last layout switch went right in the control (the new layout slides in from
    /// the trailing edge) or left.
    @State private var layoutForward = true
    @State private var showDeleteAllConfirmation = false
    @State private var isImportTargeted = false
    /// Shows only meetings with this tag, on both Meetings and Archived.
    @State private var tagFilter: String?

    private static let columnWidth = AppTheme.pageMaxWidth
    /// Meetings rendered eagerly at the top of the list (whole day groups until this many). A
    /// lazy stack only creates rows once they're on screen: rows made mid-slide (the page sliding
    /// back in) land at their final spots instead of riding the slide.
    private static let eagerMeetingCount = 30

    private func sessions(for page: MeetingListFilter) -> [MeetingSession] {
        let all = page == .archived ? archivedSessions : activeSessions
        guard let tagFilter else { return all }
        return all.filter { $0.hasTag(tagFilter) }
    }

    private var allTags: [String] {
        MeetingTags.all(in: activeSessions + archivedSessions)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                listSection
            }
            .overlayScrollers()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.bgPrimary)
        // Audio and video files dropped on the list become meetings.
        .onDrop(of: [.fileURL], isTargeted: $isImportTargeted) { providers in
            Task {
                var urls: [URL] = []
                for provider in providers {
                    if let url = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? Data,
                       let fileURL = URL(dataRepresentation: url, relativeTo: nil),
                       RecordingImporter.isImportable(fileURL) {
                        urls.append(fileURL)
                    }
                }
                RecordingImporter.importFiles(urls, modelContext: modelContext, sessionManager: sessionManager)
            }
            return true
        }
        .overlay {
            if isImportTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(AppTheme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                    .padding(10)
                    .overlay(alignment: .bottom) {
                        Label("Drop audio or video to import it as a meeting", systemImage: "square.and.arrow.down")
                            .font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(AppTheme.bgSidebar))
                            .padding(.bottom, 28)
                    }
                    .allowsHitTesting(false)
            }
        }
        .alert("Delete all archived meetings?", isPresented: $showDeleteAllConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Delete All", role: .destructive, action: deleteAllArchived)
        } message: {
            Text("This permanently removes every archived meeting and its saved audio, and cannot be undone.")
        }
    }

    /// Meetings' title sits above Archived's, so each always comes and goes on its own side:
    /// picking Archived rolls "Meetings" up and out and "Archived" up from below.
    private static func titleRoll(_ page: MeetingListFilter) -> AnyTransition {
        let y: CGFloat = page == .meetings ? -40 : 40
        return .asymmetric(insertion: .offset(y: y), removal: .offset(y: y))
    }

    /// Meetings sits to the left of Archived, so each always comes and goes on its own side:
    /// picking Archived slides Meetings out left and Archived in from the right, and back.
    private static func filterSlide(_ page: MeetingListFilter, distance: CGFloat) -> AnyTransition {
        let x = page == .meetings ? -distance : distance
        return .asymmetric(insertion: .offset(x: x), removal: .offset(x: x))
    }

    // MARK: Banners and the recording

    @ViewBuilder
    private var statusBanners: some View {
        if let errorMessage = sessionManager.errorMessage {
            StatusBanner(message: errorMessage, systemImage: "exclamationmark.octagon", color: AppTheme.danger)
        }
        if let warningMessage = sessionManager.warningMessage {
            StatusBanner(message: warningMessage, systemImage: "exclamationmark.triangle", color: AppTheme.warning)
        }
        if !sessionManager.isAIAvailable {
            StatusBanner(
                message: sessionManager.aiAvailabilityMessage
                    ?? "Apple Intelligence is unavailable, so meetings are transcribed but not summarized.",
                systemImage: "exclamationmark.circle",
                color: AppTheme.textSecondary
            )
        }
    }

    private var hasStatusBanners: Bool {
        sessionManager.errorMessage != nil || sessionManager.warningMessage != nil || !sessionManager.isAIAvailable
    }

    /// The meeting being recorded (or paused, or summarized), shown above the Meetings list.
    private var currentRecording: MeetingSession? {
        guard sessionManager.state != .idle else { return nil }
        return sessionManager.currentSession
    }

    private func isRecording(_ session: MeetingSession) -> Bool {
        sessionManager.state != .idle && sessionManager.currentSession?.id == session.id
    }

    private var pinnedSessions: [MeetingSession] {
        activeSessions
            .filter { $0.isPinned && (tagFilter.map($0.hasTag) ?? true) }
            .sorted { ($0.pinnedAt ?? .distantPast) > ($1.pinnedAt ?? .distantPast) }
    }

    // MARK: List

    private var listSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hasStatusBanners {
                VStack(alignment: .leading, spacing: 10) { statusBanners }
                    .padding(.bottom, 22)
            }

            // The header stays put. Meetings has no title (the page is plainly the meetings);
            // "Archived" rolls up into the line from below and back down out of it.
            HStack(spacing: 10) {
                ZStack(alignment: .leading) {
                    if filter == .archived {
                        Text(listTitle(filter))
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(AppTheme.textPrimary)
                            .fixedSize()
                            .transition(Self.titleRoll(filter))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipped()
                .accessibilityAddTraits(.isHeader)
                listControls
            }
            // In line with the list rows' text, which is inset; grid cards and the calendar
            // start at the column's edge.
            .padding(.leading, layout == .list ? 12 : 0)
            .padding(.bottom, 14)

            // Slides sideways between Meetings and Archived, and by direction between layouts.
            VStack(alignment: .leading, spacing: 0) {
                if filter == .meetings, let current = currentRecording {
                    RecordingNowRow(session: current, sessionManager: sessionManager) {
                        onOpen(current)
                    }
                    .padding(.bottom, 18)
                }
                if filter == .meetings && layout == .grid {
                    pinnedSection
                }
                layoutContent(filter)
                    .id(layout)
                    .transition(.slide(forward: layoutForward, distance: pageWidth))
            }
            // Part of the Archived list, on its first heading's line, so it slides in and out
            // with the list rather than waiting in the header.
            .overlay(alignment: .topTrailing) {
                if filter == .archived && layout != .calendar && !archivedSessions.isEmpty {
                    DetailPillButton(title: "Delete All", systemImage: "trash") {
                        showDeleteAllConfirmation = true
                    }
                    // Centered on the heading's line (13 pt text, the pill is 28 pt).
                    .offset(y: -6)
                    .transition(.slide(forward: layoutForward, distance: pageWidth))
                }
            }
            .id(filter)
            .transition(Self.filterSlide(filter, distance: pageWidth))
        }
        .frame(maxWidth: Self.columnWidth, alignment: .leading)
        .padding(.horizontal, 32)
        .padding(.top, 30)
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity)
    }

    /// Quiet icons: the tag filter, Archived (a toggle, highlighted while it's showing), then
    /// the list / grid / calendar switch.
    private var listControls: some View {
        HStack(spacing: 2) {
            tagFilterControl
            QuietIconButton(
                systemImage: "archivebox",
                help: filter == .archived ? "Show meetings" : "Show archived meetings",
                isSelected: filter == .archived
            ) {
                withAnimation(AppMotion.resolved(AppMotion.pager)) {
                    filter = filter == .archived ? .meetings : .archived
                }
            }
            Rectangle()
                .fill(AppTheme.border)
                .frame(width: 1, height: 16)
                .padding(.horizontal, 6)
            ForEach(MeetingListLayout.allCases, id: \.self) { option in
                QuietIconButton(
                    systemImage: option.systemImage,
                    help: option.title,
                    isSelected: layout == option
                ) {
                    layoutSelection.wrappedValue = option
                }
            }
        }
        .fixedSize()
    }

    /// A "#" menu while no tag is picked ("Show meetings tagged": All meetings, then each tag with
    /// how many meetings have it); a "#design ×" chip while one is, which clears it. Hidden until
    /// a meeting has a tag.
    @ViewBuilder
    private var tagFilterControl: some View {
        let tags = allTags
        if let tagFilter {
            Button {
                withAnimation(AppMotion.resolved(AppMotion.content)) { self.tagFilter = nil }
            } label: {
                HStack(spacing: 5) {
                    Text("#" + tagFilter).lineLimit(1)
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppTheme.accent)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(Capsule().fill(AppTheme.accent.opacity(0.12)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .clickableCursor()
            .padding(.trailing, 4)
            .help("Show all meetings")
            .accessibilityLabel("Showing meetings tagged \(tagFilter). Show all meetings")
        } else if !tags.isEmpty {
            let pool = activeSessions + archivedSessions
            Menu {
                Section("Show meetings tagged") {
                    Picker("Show meetings tagged", selection: tagSelection) {
                        Text("All meetings").tag(String?.none)
                        Divider()
                        ForEach(tags, id: \.self) { tag in
                            Text("#" + tag)
                                .badge(pool.filter { $0.hasTag(tag) }.count)
                                .tag(String?.some(tag))
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            } label: {
                QuietIconLabel(systemImage: "number", isSelected: false)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .clickableCursor()
            .help("Filter by tag")
            .accessibilityLabel("Filter by tag")
        }
    }

    private var tagSelection: Binding<String?> {
        Binding {
            tagFilter
        } set: { newValue in
            withAnimation(AppMotion.resolved(AppMotion.content)) { tagFilter = newValue }
        }
    }

    /// Sets the slide direction first, then switches the layout, so the old layout leaves
    /// toward the side the new one isn't coming from.
    private var layoutSelection: Binding<MeetingListLayout> {
        Binding {
            layout
        } set: { newValue in
            guard newValue != layout else { return }
            let forward = newValue.order > layout.order
            let changed = forward != layoutForward
            layoutForward = forward
            AppMotion.afterDirection(changed: changed, AppMotion.content) { layout = newValue }
        }
    }

    @ViewBuilder
    private func layoutContent(_ page: MeetingListFilter) -> some View {
        let shown = sessions(for: page)
        // Pinned meetings show in the Pinned list instead of their day, so pinning moves the row
        // up rather than copying it (the calendar still shows every meeting on its day).
        let groups = MeetingActivityGroup.groups(for: page == .meetings ? shown.filter { !$0.isPinned } : shown)
        let pinned = page == .meetings ? pinnedSessions : []
        if layout == .calendar {
            MeetingCalendarView(
                sessions: shown,
                month: $calendarMonth,
                actions: actions(for:),
                isRecording: isRecording
            )
        } else if groups.isEmpty && pinned.isEmpty {
            emptyState(page)
        } else if layout == .list {
            flatList(Self.listItems(shown, pinned: pinned, separatingPinned: page == .meetings))
        } else {
            let split = Self.eagerSplit(groups)
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(split.head) { group in
                        groupView(group, isFirst: group.id == groups.first?.id)
                    }
                }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(split.tail) { group in
                        groupView(group, isFirst: false)
                    }
                }
            }
        }
    }

    /// The list layout as one run of headings and rows, Pinned first. One `ForEach` keyed by
    /// meeting, so pinning or unpinning reorders a row and SwiftUI moves it (up into Pinned, back
    /// down into its day) instead of removing one copy and inserting another.
    private static func listItems(
        _ sessions: [MeetingSession],
        pinned: [MeetingSession],
        separatingPinned: Bool
    ) -> [MeetingListItem] {
        var items: [MeetingListItem] = []
        let inDays = separatingPinned ? sessions.filter { !$0.isPinned } : sessions
        if separatingPinned, !pinned.isEmpty {
            items.append(.heading(id: "pinned", title: "Pinned", isFirst: true))
            items += pinned.map { .row($0) }
        }
        for group in MeetingActivityGroup.groups(for: inDays) {
            items.append(.heading(id: group.id, title: group.title, isFirst: items.isEmpty))
            items += group.sessions.map { .row($0) }
        }
        return items
    }

    @ViewBuilder
    private func flatList(_ items: [MeetingListItem]) -> some View {
        // Eager head, lazy tail, as with the day groups (see `eagerMeetingCount`).
        let split = Self.eagerSplit(items)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(split.head) { flatItem($0) }
            }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(split.tail) { flatItem($0) }
            }
        }
    }

    @ViewBuilder
    private func flatItem(_ item: MeetingListItem) -> some View {
        switch item {
        case .heading(_, let title, let isFirst):
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AppTheme.textSecondary)
                .padding(.horizontal, 12)
                .padding(.top, isFirst ? 0 : 24)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                // No fade: the rows around it glide to close or open the gap.
                .transition(.identity)
        case .row(let session):
            SessionListRowView(session: session, actions: actions(for: session))
                .transition(.identity)
        }
    }

    private static func eagerSplit(_ items: [MeetingListItem]) -> (head: [MeetingListItem], tail: [MeetingListItem]) {
        var rows = 0
        var index = 0
        while index < items.count {
            if case .heading = items[index], rows >= eagerMeetingCount { break }
            if case .row = items[index] { rows += 1 }
            index += 1
        }
        return (Array(items[..<index]), Array(items[index...]))
    }

    /// Whole day groups from the top until `eagerMeetingCount` meetings, then the rest.
    private static func eagerSplit(_ groups: [MeetingActivityGroup]) -> (head: [MeetingActivityGroup], tail: [MeetingActivityGroup]) {
        var count = 0
        var index = 0
        while index < groups.count && count < eagerMeetingCount {
            count += groups[index].sessions.count
            index += 1
        }
        return (Array(groups[..<index]), Array(groups[index...]))
    }

    @ViewBuilder
    private func groupView(_ group: MeetingActivityGroup, isFirst: Bool) -> some View {
        Text(group.title)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(AppTheme.textSecondary)
            .padding(.horizontal, layout == .list ? 12 : 0)
            .padding(.top, isFirst ? 0 : 24)
            .padding(.bottom, 8)

        switch layout {
        case .list:
            ForEach(group.sessions) { session in
                SessionListRowView(session: session, actions: actions(for: session))
            }
        case .grid, .calendar:
            // A plain grid rather than `LazyVGrid`: a group's cards are few, and lazy cells
            // would miss the page's slide like lazy rows do (see `eagerMeetingCount`).
            AdaptiveCardGrid(minimumWidth: 260, spacing: 14) {
                ForEach(group.sessions) { session in
                    MeetingCardView(session: session, actions: actions(for: session))
                        // No fade when pinning takes a card out: the others close the gap.
                        .transition(.identity)
                }
            }
        }
    }

    /// Pinned meetings as list rows, above the meetings list, grid or calendar.
    /// Always in the Meetings page, collapsed to nothing with no pins, so the first pin opens it
    /// (the list below glides down) and the heading rolls up into its clipped line, like the list
    /// title, instead of fading in. The last unpin rolls it up and out as the section closes.
    private var pinnedSection: some View {
        let hasPins = !pinnedSessions.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                if hasPins {
                    // Under the list's header now, so styled like a day's heading.
                    Text("Pinned")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(AppTheme.textSecondary)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                        .transition(.asymmetric(insertion: .offset(y: 22), removal: .offset(y: -22)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: hasPins ? nil : 0, alignment: .top)
            .clipped()
            ForEach(pinnedSessions) { session in
                SessionListRowView(session: session, actions: actions(for: session))
                    .transition(.identity)
            }
        }
        .padding(.bottom, hasPins ? 24 : 0)
    }

    private func listTitle(_ page: MeetingListFilter) -> String {
        page == .archived ? "Archived" : "Meetings"
    }

    @ViewBuilder
    private func emptyState(_ page: MeetingListFilter) -> some View {
        if page == .archived {
            MeetingActivityEmptyState(
                systemImage: "archivebox",
                title: "No archived meetings",
                message: "Archived meetings will appear here."
            )
        } else {
            MeetingActivityEmptyState(
                systemImage: "calendar.badge.clock",
                title: "No meetings yet",
                message: "Start a meeting to capture transcripts and summaries."
            )
        }
    }

    /// Every archived meeting except one being recorded into. The rows roll away as the list
    /// closes up.
    private func deleteAllArchived() {
        let deletable = archivedSessions.filter { !sessionManager.isInUse($0) }
        withAnimation(AppMotion.resolved(AppMotion.content)) {
            SessionActions.deleteAllArchived(deletable, context: modelContext)
        }
    }

    private func actions(for session: MeetingSession) -> MeetingItemActions {
        MeetingItemActions.standard(
            for: session,
            sessionManager: sessionManager,
            context: modelContext,
            onOpen: { onOpen(session) },
            onDelete: { sessionPendingDelete = session }
        )
    }
}

/// Cards in as many columns of at least `minimumWidth` as fit, like an adaptive `LazyVGrid`, but
/// laid out eagerly. Every card is as tall as the tallest one, so the grid reads as equal tiles.
private struct AdaptiveCardGrid: Layout {
    let minimumWidth: CGFloat
    let spacing: CGFloat

    private func columns(for width: CGFloat) -> Int {
        max(1, Int((width + spacing) / (minimumWidth + spacing)))
    }

    private func rows(_ subviews: Subviews, width: CGFloat) -> (itemWidth: CGFloat, heights: [CGFloat], columns: Int) {
        let columns = columns(for: width)
        let itemWidth = (width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        let tallest = subviews.map { $0.sizeThatFits(.init(width: itemWidth, height: nil)).height }.max() ?? 0
        let rowCount = (subviews.count + columns - 1) / columns
        return (itemWidth, Array(repeating: tallest, count: rowCount), columns)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? minimumWidth
        let layout = rows(subviews, width: width)
        let height = layout.heights.reduce(0, +) + spacing * CGFloat(max(0, layout.heights.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = rows(subviews, width: bounds.width)
        var y = bounds.minY
        for (rowIndex, rowHeight) in layout.heights.enumerated() {
            for column in 0..<layout.columns {
                let index = rowIndex * layout.columns + column
                guard index < subviews.count else { break }
                let x = bounds.minX + CGFloat(column) * (layout.itemWidth + spacing)
                subviews[index].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: .init(width: layout.itemWidth, height: rowHeight)
                )
            }
            y += rowHeight + spacing
        }
    }
}

private struct StatusBanner: View {
    let message: String
    let systemImage: String
    let color: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(color)
            Text(message)
                .foregroundStyle(AppTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AppTheme.bgSidebar))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AppTheme.border, lineWidth: 1))
    }
}

/// A heading or a meeting row in the flat list layout.
private enum MeetingListItem: Identifiable {
    case heading(id: String, title: String, isFirst: Bool)
    case row(MeetingSession)

    var id: String {
        switch self {
        case .heading(let id, _, _): "heading-" + id
        case .row(let session): session.id.uuidString
        }
    }
}

extension MeetingListLayout {
    var title: String {
        switch self {
        case .list: "List"
        case .grid: "Grid"
        case .calendar: "Calendar"
        }
    }

    var systemImage: String {
        switch self {
        case .list: "list.bullet"
        case .grid: "square.grid.2x2"
        case .calendar: "calendar"
        }
    }
}

/// A small icon control for the home page's header: gray, with a tinted square while selected
/// or hovered.
private struct QuietIconLabel: View {
    let systemImage: String
    let isSelected: Bool
    var isHovered = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(isSelected || isHovered ? AppTheme.textPrimary : AppTheme.textSecondary)
            .frame(width: 30, height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? AppTheme.bgInput : isHovered ? AppTheme.bgHover : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

private struct QuietIconButton: View {
    let systemImage: String
    let help: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            QuietIconLabel(systemImage: systemImage, isSelected: isSelected, isHovered: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .clickableCursor()
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The meeting being recorded, above the Meetings list: a slim card with its state, title and
/// running time. Clicking it opens the meeting.
private struct RecordingNowRow: View {
    let session: MeetingSession
    let sessionManager: SessionManager
    let onOpen: () -> Void

    @State private var isHovered = false

    private var stateLabel: String {
        switch sessionManager.state {
        case .paused: "Paused"
        case .summarizing: "Summarizing"
        default: "Recording"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(sessionManager.state == .recording ? AppTheme.danger : AppTheme.textSecondary)
                .frame(width: 7, height: 7)
            Text(stateLabel)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(AppTheme.textPrimary)
                .fixedSize()
            Text(session.displayTitle)
                .font(.system(size: 14))
                .foregroundStyle(AppTheme.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 12)
            if sessionManager.isMeetingActive {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(MeetingMarkdownExporter.clockDuration(sessionManager.sessionElapsedTime))
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(AppTheme.textSecondary)
                }
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppTheme.textSecondary)
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovered ? AppTheme.bgHover : AppTheme.bgSidebar)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(AppTheme.border, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { isHovered = $0 }
        .onTapGesture(perform: onOpen)
        .clickableCursor()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
