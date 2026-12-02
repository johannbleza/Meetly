import AppKit
import SwiftData
import SwiftUI
import Translation

/// A saved meeting: a single centered column with the date and title, Summary / Transcript / Ask AI
/// tabs, and a floating "Resume" + "Ask about this meeting…" bar at the bottom.
struct SessionDetailView: View {
    let session: MeetingSession
    /// Being recorded or summarized right now: it's edited once that's done.
    var isInUse = false
    var onContinue: (() -> Void)?
    var onArchive: (() -> Void)?
    var onUnarchive: (() -> Void)?
    var onExport: (() -> Void)?
    var onDelete: (() -> Void)?
    /// While the home page's featured card rises into this header (see `MeetingHeroMotion`):
    /// the card stands in for the date and title, and the tabs open up between the title and
    /// the summary.
    var hero: MeetingHeroMotion?
    /// Where this page reports the header and tab bar positions the card's motion aims for.
    var heroAnchor: MeetingHeroAnchor?

    @Environment(\.modelContext) private var modelContext
    @State private var qaController: MeetingQAController?
    @State private var actionItemsController: ActionItemsController?
    @State private var summaryController: MeetingSummaryController?
    @State private var selectedTab: DetailTab = .summary
    /// Whether the last tab switch went right (the new tab slides in from the trailing edge).
    @State private var tabForward = true
    /// The page's width: tabs slide all the way across it.
    @State private var pageWidth: CGFloat = 900
    @State private var questionText = ""
    @State private var searchText = ""
    /// `searchText` after a short debounce; everything below filters by this.
    @State private var appliedQuery = ""
    /// Transcript rows filtered and highlighted for `appliedQuery`, computed once per query.
    @State private var searchedTranscriptRows: [TranscriptRowModel] = []
    @State private var transcriptMatchCount = 0
    @State private var transcriptRows: [TranscriptRowModel] = []
    @State private var loadedTranscriptSessionID: UUID?
    @State private var didCopyTranscript = false
    @State private var isEditingTitle = false
    @State private var isEditingSummary = false
    /// The summary editor opens with a new, empty action item ("Add Item").
    @State private var editorAddsActionItem = false
    @State private var isEditingTranscript = false
    /// Edited transcript text by segment, saved on Done.
    @State private var transcriptDrafts: [PersistentIdentifier: String] = [:]
    @State private var deletedSegmentIDs: Set<PersistentIdentifier> = []
    @State private var transcriptEditSession = UUID()
    @State private var audioPlayer = MeetingAudioPlayer()
    @State private var isRetranscribing = false
    @State private var translator = TranscriptTranslator()
    @State private var showsTranslation = true
    @State private var renamingSpeakerKey: String?
    @State private var speakerNameDraft = ""
    @FocusState private var isSearchFocused: Bool

    private static let columnWidth = AppTheme.pageMaxWidth
    /// A file is being dragged over the page.
    @State private var isDropTargeted = false
    private static let bottomAnchorID = "detail-bottom"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    header
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.frame(in: .named(MeetingHeroAnchor.coordinateSpace)).minY
                        } action: { heroAnchor?.pageHeaderTop = $0 }
                    tabBar
                        .padding(.top, 22)
                        .padding(.bottom, 24)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.height
                        } action: { heroAnchor?.tabBlockHeight = $0 }
                        // Opens from the bottom: the gap under the title grows into the tabs.
                        .mask(alignment: .bottom) {
                            Rectangle().frame(height: hero.map { $0.tabBlockHeight - $0.summaryShift * (1 - $0.progress) })
                        }
                        .offset(y: heroBodyOffset)
                    TranscriptionJobBanner(sessionID: session.id)
                        .offset(y: heroBodyOffset)
                    // Each tab slides across instead of crossfading over the last one. Applied
                    // to the tab's views one by one (a Group), so the transcript stays lazy.
                    Group { tabContent }
                        .transition(.slide(forward: tabForward, distance: pageWidth))
                        .offset(y: heroBodyOffset)
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomAnchorID)
                }
                .textSelection(.enabled)
                .frame(maxWidth: Self.columnWidth, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.top, 28)
                // Room to scroll the last lines out from under the floating ask bar.
                .padding(.bottom, 110)
                .frame(maxWidth: .infinity)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
            .onChange(of: qaController?.messages.last?.id) { _, _ in
                scrollAskAIToBottom(proxy)
            }
            .onChange(of: qaController?.isAwaitingAnswer) { _, _ in
                scrollAskAIToBottom(proxy)
            }
        }
        .overlay(alignment: .bottom) { askBar }
        .sheet(isPresented: $isRetranscribing) {
            RetranscribeSheet(session: session)
        }
        .translationTask(translator.configuration) { translation in
            await translator.run(translation, session: session)
            loadTranscriptRows()
        }
        .onChange(of: showsTranslation) { _, _ in loadTranscriptRows() }
        .onChange(of: session.translationLanguage) { _, _ in loadTranscriptRows() }
        .onChange(of: session.speakerNamesJSON) { _, _ in loadTranscriptRows() }
        .onChange(of: session.speakersIdentifiedAt) { _, _ in loadTranscriptRows() }
        .alert("Rename \(renamingSpeakerKey.map { session.speakerName(for: $0) } ?? "")", isPresented: Binding(
            get: { renamingSpeakerKey != nil },
            set: { if !$0 { renamingSpeakerKey = nil } }
        )) {
            TextField(renamingSpeakerKey.map(SpeakerNames.defaultName(for:)) ?? "", text: $speakerNameDraft)
            Button("Rename") {
                if let key = renamingSpeakerKey { session.renameSpeaker(key, to: speakerNameDraft) }
                renamingSpeakerKey = nil
            }
            .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) { renamingSpeakerKey = nil }
        } message: {
            Text(renamingSpeakerKey == "me"
                 ? "Your name in this meeting. Set it for every meeting in Settings ▸ General."
                 : "Every line from this speaker in this meeting gets the name. Leave it empty to go back to the default.")
        }
        // Files, folders and images dropped anywhere on the page are attached to the meeting.
        .onDrop(of: DroppedAttachments.acceptedTypes, isTargeted: $isDropTargeted) { providers in
            Task {
                let urls = await DroppedAttachments.loadAsContext(from: providers)
                guard !urls.isEmpty else { return }
                withAnimation(AttachmentMotion.pop) { session.addContext(urls) }
            }
            return true
        }
        .appPanelBackground(AppTheme.bgPrimary)
        .background(alignment: .topLeading) { keyboardShortcuts }
        .onAppear {
            configureControllers()
            loadTranscriptRows()
        }
        .onChange(of: session.endedAt) { _, _ in
            // A continued meeting gains segments under the same ID.
            loadTranscriptRows()
        }
        .onChange(of: session.id) { _, _ in
            isEditingSummary = false
            cancelTranscriptEdits()
            configureControllers()
            questionText = ""
            searchText = ""
            appliedQuery = ""
            isSearchFocused = false
            didCopyTranscript = false
            loadTranscriptRows()
        }
        .onChange(of: TranscriptionJobs.shared.jobs[session.id] == nil) { _, finished in
            // A re-transcribed or imported meeting has new lines (and, imported, new audio).
            guard finished else { return }
            loadTranscriptRows()
            Task { await audioPlayer.load(sessionID: session.id, force: true) }
        }
        .task(id: AudioLoadKey(sessionID: session.id, endedAt: session.endedAt, isInUse: isInUse)) {
            // Reloaded when a continued meeting stops, with its new stretch.
            guard !isInUse else {
                audioPlayer.unload()
                return
            }
            await audioPlayer.load(sessionID: session.id, force: true)
        }
        .onDisappear { audioPlayer.unload() }
        .task(id: searchText) {
            let query = KeywordHighlighter.normalizedQuery(searchText)
            // Apply immediately when clearing; otherwise wait for a pause in typing.
            if !query.isEmpty {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
            }
            guard query != appliedQuery else { return }
            appliedQuery = query
            updateTranscriptSearch()
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                metadataLine
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(hero == nil ? 1 : 0)
                headerActions
                    .opacity(Double(hero?.progress ?? 1))
            }
            EditableMeetingTitle(session: session, isEditing: $isEditingTitle)
                .opacity(hero == nil ? 1 : 0)
            if !session.attendees.isEmpty {
                AttendeesLine(attendees: session.attendees)
                    .opacity(hero == nil ? 1 : 0)
            }
            MeetingTagsRow(session: session)
                .opacity(hero == nil ? 1 : 0)
        }
    }

    /// Everything under the header starts with its summary exactly under the featured card's
    /// summary, and moves with it into place.
    private var heroBodyOffset: CGFloat {
        guard let hero else { return 0 }
        return (-hero.lift - hero.summaryShift) * (1 - hero.progress)
    }

    private var metadataLine: some View {
        HStack(spacing: 6) {
            Text(session.startedAt.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
            Text("•")
            Text(session.startedAt.formatted(date: .omitted, time: .shortened))
            if let duration = shortDuration {
                Text("•")
                Text(duration)
            }
            if session.isArchivedValue {
                Text("Archived")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(AppTheme.bgInput))
                    .padding(.leading, 4)
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(AppTheme.textSecondary)
        .lineLimit(1)
    }

    private var shortDuration: String? {
        guard let duration = session.duration else { return nil }
        let minutes = Int(duration.rounded()) / 60
        if minutes == 0 { return "\(Int(duration.rounded()))s" }
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }

    private var headerActions: some View {
        MeetingShareButton(
            session: session,
            onRename: { isEditingTitle = true },
            onRetranscribe: canRetranscribe ? { isRetranscribing = true } : nil,
            onIdentifySpeakers: canRetranscribe && SpeakerModelStore.shared.isInstalled
                && session.segments.contains(where: { $0.speaker == .other })
                ? { TranscriptionJobs.shared.identifySpeakers(session) } : nil,
            onSetTemplate: isMeetingInUse ? nil : { template in setSummaryTemplate(template) },
            onSetLanguage: { language in
                let app = AppSettings.transcriptionLanguage
                session.transcriptionLanguage = language == app ? nil : language
                try? modelContext.save()
                // Saved audio can be transcribed again in the new language.
                if canRetranscribe { isRetranscribing = true }
            },
            onExport: onExport,
            onArchive: onArchive,
            onUnarchive: onUnarchive,
            onDelete: onDelete
        )
    }

    // MARK: Tabs

    private var tabBar: some View {
        HStack(spacing: 12) {
            AppSegmentedControl(
                selection: Binding { selectedTab } set: { selectTab($0) },
                segments: DetailTab.allCases.map { tab in
                    .init(value: tab, title: tab.title, badge: tabBadge(tab))
                },
                height: 32,
                animation: nil
            )
            Spacer(minLength: 0)
            AppSearchField(
                text: $searchText,
                placeholder: "Search in meeting",
                accessory: isSearching ? String(matchCount) : nil,
                isFocused: $isSearchFocused
            )
            .frame(maxWidth: 220)
            .help("Search in meeting (⌘F)")
            .accessibilityLabel("Search in meeting")
            .accessibilityHint("Finds keywords in the summary, transcript, and Ask AI history. Press Command F to focus.")
        }
    }

    /// Sets the slide direction first, then switches, so the old tab leaves toward the side the
    /// new one isn't coming from.
    private func selectTab(_ tab: DetailTab) {
        guard tab != selectedTab else { return }
        let forward = tab.order > selectedTab.order
        let changed = forward != tabForward
        tabForward = forward
        AppMotion.afterDirection(changed: changed, AppMotion.content) { selectedTab = tab }
    }

    /// While searching, each tab shows how many matches it has.
    private func tabBadge(_ tab: DetailTab) -> Int? {
        guard isSearching else { return nil }
        return matchCount(in: tab)
    }

    @ViewBuilder
    private var tabContent: some View {
        if isSearching && matchCount(in: selectedTab) == 0 {
            searchEmptyState
        } else {
            switch selectedTab {
            case .summary:
                summaryTab
            case .transcript:
                transcriptTab
            case .askAI:
                MeetingAskAITab(
                    qaController: qaController,
                    highlightQuery: keywordQuery,
                    onAsk: ask
                )
            }
        }
    }

    // MARK: Summary tab

    @ViewBuilder
    private var summaryTab: some View {
        if isEditingSummary, !isSearching, let summary = session.summary {
            SummaryEditor(summary: summary, startsWithNewActionItem: editorAddsActionItem) {
                isEditingSummary = false
                loadTranscriptRows()
            }
        } else {
            summaryContent
        }
    }

    @ViewBuilder
    private var summaryContent: some View {
        if let summary = session.summary, !summary.summaryText.isEmpty {
            if !isSearching || KeywordHighlighter.matches(summary.summaryText, query: keywordQuery) {
                HighlightedText(text: summary.summaryText, query: keywordQuery, font: .system(size: 15))
                    .lineSpacing(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    // The featured card's summary sits exactly here while it opens into this
                    // page. Two copies of the text never line up exactly, so only one is shown.
                    .opacity(hero == nil ? 1 : 0)
            }
        } else if !isSearching, TranscriptionJobs.shared.jobs[session.id] == nil {
            EmptySummaryCard(controller: summaryController)
        }

        if !isSearching || !matchingActionItems.isEmpty {
            SessionActionItemsSection(
                items: matchingActionItems,
                controller: actionItemsController,
                highlightQuery: keywordQuery,
                isSearching: isSearching,
                isEdited: session.summary?.editedAt != nil,
                ownerCandidates: ownerCandidates,
                onAddItem: { beginEditingSummary(addingActionItem: true) }
            )
        }

        if !matchingKeyPoints.isEmpty {
            SummarySectionHeading(title: "Key Points")
            VStack(alignment: .leading, spacing: 10) {
                ForEach(matchingKeyPoints, id: \.self) { point in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Circle()
                            .fill(AppTheme.textSecondary)
                            .frame(width: 5, height: 5)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                        HighlightedText(text: point, query: keywordQuery, font: .system(size: 15))
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }

        SymbolListSection(title: "Decisions", systemImage: "checkmark.seal", lines: matching(session.summary?.decisionList ?? []), query: keywordQuery)
        SymbolListSection(title: "Open Questions", systemImage: "questionmark.circle", lines: matching(session.summary?.openQuestionList ?? []), query: keywordQuery)

        if !isSearching, let summary = session.summary {
            SummaryFooter(
                generatedAt: summary.generatedAt,
                editedAt: summary.editedAt,
                controller: summaryController,
                onEdit: { beginEditingSummary(addingActionItem: false) }
            )
            .padding(.top, 32)
        }
    }

    private func beginEditingSummary(addingActionItem: Bool) {
        guard session.summaryForEditing() != nil else { return }
        editorAddsActionItem = addingActionItem
        isEditingSummary = true
    }

    // MARK: Transcript tab

    @ViewBuilder
    private var transcriptTab: some View {
        let rows = displayedTranscriptRows
        if rows.isEmpty {
            Text("No transcript captured.")
                .font(.system(size: 14))
                .foregroundStyle(AppTheme.textSecondary)
        } else {
            HStack(spacing: 8) {
                Spacer()
                if isEditingTranscript {
                    DetailPillButton(title: "Cancel", isSubtle: true, action: cancelTranscriptEdits)
                        .keyboardShortcut(.cancelAction)
                    DetailPillButton(title: "Done", systemImage: "checkmark", isProminent: true, action: saveTranscriptEdits)
                        .keyboardShortcut("s", modifiers: .command)
                } else {
                    TranslateMenu(translator: translator, session: session, showsTranslation: $showsTranslation)
                    if !isSearching {
                        DetailPillButton(title: "Edit", systemImage: "pencil", isSubtle: true) {
                            transcriptDrafts = [:]
                            deletedSegmentIDs = []
                            transcriptEditSession = UUID()
                            isEditingTranscript = true
                        }
                        .disabled(isMeetingInUse)
                        .help(isMeetingInUse ? "Stop recording to edit the transcript" : "Edit the transcript")
                    }
                    DetailPillButton(
                        title: didCopyTranscript ? "Copied" : "Copy full transcript",
                        systemImage: didCopyTranscript ? "checkmark" : "doc.on.doc",
                        isSubtle: true,
                        action: copyTranscript
                    )
                }
            }
            .padding(.bottom, 4)

            if let error = translator.errorMessage {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.danger)
                    .padding(.bottom, 4)
            }

            if isEditingTranscript {
                // Their own IDs: a lazy stack keyed by the same IDs kept showing the plain rows.
                // Keyed by edit session too, or a second edit reused the first one's fields and text.
                ForEach(rows.filter { !deletedSegmentIDs.contains($0.id) }.map { EditRow(session: transcriptEditSession, row: $0) }) { entry in
                    let row = entry.row
                    TranscriptLineEditor(
                        speakerLabel: row.speakerName,
                        elapsedText: row.elapsedText,
                        text: Binding(
                            get: { transcriptDrafts[row.id] ?? row.text },
                            set: { text in
                                // A field from an earlier edit writes its text back as it goes away.
                                guard isEditingTranscript, entry.session == transcriptEditSession else { return }
                                transcriptDrafts[row.id] = text
                            }
                        ),
                        onDelete: { deletedSegmentIDs.insert(row.id) }
                    )
                }
            } else {
                let currentID = currentPlayingRowID(in: rows)
                let marks = BookmarkPlacement(bookmarks: session.bookmarks, rows: rows.map { ($0.id, $0.startTime) })
                ForEach(rows) { row in
                    ForEach(marks.before[row.id] ?? []) { bookmark in
                        bookmarkRow(bookmark)
                    }
                    TranscriptRowView(
                        row: row,
                        isCurrent: row.id == currentID,
                        canPlay: audioPlayer.hasAudio && audioPlayer.canPlay(at: row.startTime),
                        onPlay: { audioPlayer.play(from: row.startTime) },
                        onRenameSpeaker: { beginRenamingSpeaker(row.speakerKey) }
                    )
                    .equatable()
                }
                ForEach(marks.trailing) { bookmark in
                    bookmarkRow(bookmark)
                }
            }
        }
    }

    private func bookmarkRow(_ bookmark: MeetingBookmark) -> some View {
        TranscriptBookmarkRow(
            bookmark: bookmark,
            elapsedText: MeetingMarkdownExporter.elapsedTimestamp(bookmark.date, since: session.startedAt),
            canPlay: audioPlayer.hasAudio && audioPlayer.canPlay(at: bookmark.date),
            onPlay: { audioPlayer.play(from: bookmark.date) },
            onSetNote: { session.setNote($0, ofBookmark: bookmark.id) },
            onRemove: { session.removeBookmark(bookmark.id) }
        )
    }

    private var isMeetingInUse: Bool { isInUse || TranscriptionJobs.shared.jobs[session.id] != nil }

    /// The line whose stretch of the recording is playing: the last one that started before now.
    private func currentPlayingRowID(in rows: [TranscriptRowModel]) -> PersistentIdentifier? {
        guard audioPlayer.isPlaying || audioPlayer.currentTime > 0, let now = audioPlayer.currentDate else { return nil }
        return rows.last(where: { $0.startTime <= now.addingTimeInterval(0.15) })?.id
    }

    private func cancelTranscriptEdits() {
        isEditingTranscript = false
        transcriptDrafts = [:]
        deletedSegmentIDs = []
    }

    private func saveTranscriptEdits() {
        // Fields write their text back as they go away: stop listening before saving.
        let drafts = transcriptDrafts
        let deleted = deletedSegmentIDs
        isEditingTranscript = false
        for segment in session.segments {
            let id = segment.persistentModelID
            if deleted.contains(id) {
                session.deleteSegment(segment)
            } else if let draft = drafts[id] {
                session.setText(draft, of: segment)
            }
        }
        cancelTranscriptEdits()
        loadTranscriptRows()
    }

    private func copyTranscript() {
        MeetingMarkdownExporter.copyToPasteboard(MeetingMarkdownExporter.transcriptText(for: session))
        didCopyTranscript = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            didCopyTranscript = false
        }
    }

    // MARK: Ask bar

    private var askBar: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [AppTheme.bgPrimary.opacity(0), AppTheme.bgPrimary],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 36)
            .allowsHitTesting(false)

            if showsAudioBar {
                MeetingAudioBar(player: audioPlayer)
                    .frame(maxWidth: Self.columnWidth)
                    .padding(.horizontal, 32)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity)
                    .background(AppTheme.bgPrimary)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            MeetingAskBar(
                text: $questionText,
                isDisabled: !(qaController?.canAsk ?? false),
                onResume: onContinue,
                contextItems: session.contextItems,
                onAddContext: {
                    Task { session.addContext(await ContextPicker.pick()) }
                },
                onRemoveContext: session.removeContext,
                isDropTargeted: isDropTargeted,
                onSend: ask
            )
            .frame(maxWidth: Self.columnWidth)
            .padding(.horizontal, 32)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity)
            .background(AppTheme.bgPrimary)
        }
    }

    /// On the Transcript tab, or wherever playback was left going.
    private var canRetranscribe: Bool {
        audioPlayer.hasAudio && !isInUse && TranscriptionJobs.shared.jobs[session.id] == nil
    }

    private var showsAudioBar: Bool {
        audioPlayer.hasAudio && !isInUse && (selectedTab == .transcript || audioPlayer.isPlaying)
    }

    private func ask(_ question: String) {
        guard let qaController else { return }
        selectTab(.askAI)
        Task { await qaController.ask(question) }
    }

    private func scrollAskAIToBottom(_ proxy: ScrollViewProxy) {
        guard selectedTab == .askAI else { return }
        // Wait for the new bubble to be measured, then settle once more after it has.
        Task { @MainActor in
            await Task.yield()
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
            }
            try? await Task.sleep(for: .milliseconds(150))
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
            }
        }
    }

    // MARK: Keyboard shortcuts

    private var keyboardShortcuts: some View {
        ZStack {
            Button("Find in Meeting") { isSearchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
            ForEach(Array(DetailTab.allCases.enumerated()), id: \.element) { index, tab in
                Button(tab.title) { selectTab(tab) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Search

    private var keywordQuery: String {
        appliedQuery
    }

    private var isSearching: Bool {
        !keywordQuery.isEmpty
    }

    private var allTranscriptRows: [TranscriptRowModel] {
        if loadedTranscriptSessionID == session.id {
            return transcriptRows
        }
        return Self.makeTranscriptRows(from: session, translated: showsTranslation)
    }

    private var displayedTranscriptRows: [TranscriptRowModel] {
        isSearching ? searchedTranscriptRows : allTranscriptRows
    }

    private func updateTranscriptSearch() {
        guard isSearching else {
            searchedTranscriptRows = []
            transcriptMatchCount = 0
            return
        }
        var count = 0
        var rows: [TranscriptRowModel] = []
        for row in allTranscriptRows {
            let occurrences = KeywordHighlighter.occurrenceCount(in: row.text, query: keywordQuery)
            guard occurrences > 0 else { continue }
            count += occurrences
            rows.append(row.highlighted(with: keywordQuery))
        }
        searchedTranscriptRows = rows
        transcriptMatchCount = count
    }

    private func matching(_ lines: [String]) -> [String] {
        guard isSearching else { return lines }
        return lines.filter { KeywordHighlighter.matches($0, query: keywordQuery) }
    }

    private var matchingKeyPoints: [String] {
        let points = session.summary?.keyPoints ?? []
        guard isSearching else { return points }
        return points.filter { KeywordHighlighter.matches($0, query: keywordQuery) }
    }

    private var matchingActionItems: [ActionItem] {
        let items = session.summary?.sortedActionItems ?? []
        guard isSearching else { return items }
        return items.filter { KeywordHighlighter.matches($0.text, query: keywordQuery) }
    }

    private func matchCount(in tab: DetailTab) -> Int {
        guard isSearching else { return 0 }
        switch tab {
        case .summary:
            guard let summary = session.summary else { return 0 }
            var count = KeywordHighlighter.occurrenceCount(in: summary.summaryText, query: keywordQuery)
            for point in summary.keyPoints + summary.decisionList + summary.openQuestionList {
                count += KeywordHighlighter.occurrenceCount(in: point, query: keywordQuery)
            }
            for item in summary.actionItems {
                count += KeywordHighlighter.occurrenceCount(in: item.text, query: keywordQuery)
            }
            return count
        case .transcript:
            return transcriptMatchCount
        case .askAI:
            return (qaController?.messages ?? []).reduce(0) { count, message in
                count + KeywordHighlighter.occurrenceCount(in: message.text, query: keywordQuery)
            }
        }
    }

    private var matchCount: Int {
        DetailTab.allCases.reduce(0) { $0 + matchCount(in: $1) }
    }

    private var searchEmptyState: some View {
        let elsewhere = DetailTab.allCases
            .filter { $0 != selectedTab }
            .compactMap { tab -> (DetailTab, Int)? in
                let count = matchCount(in: tab)
                return count > 0 ? (tab, count) : nil
            }

        return VStack(alignment: .leading, spacing: 12) {
            Text("No matches for “\(keywordQuery)” in \(selectedTab.title).")
                .font(.system(size: 14))
                .foregroundStyle(AppTheme.textSecondary)

            if elsewhere.isEmpty {
                Text("Try a different keyword.")
                    .font(.system(size: 13))
                    .foregroundStyle(AppTheme.textSecondary)
            } else {
                HStack(spacing: 8) {
                    ForEach(elsewhere, id: \.0) { tab, count in
                        DetailPillButton(
                            title: "\(count) in \(tab.title)",
                            systemImage: "arrow.right"
                        ) {
                            selectTab(tab)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Data

    private func configureControllers() {
        qaController = MeetingQAController(session: session)
        actionItemsController = ActionItemsController(session: session, modelContext: modelContext)
        summaryController = MeetingSummaryController(session: session, modelContext: modelContext)
    }

    private func loadTranscriptRows() {
        transcriptRows = Self.makeTranscriptRows(from: session, translated: showsTranslation)
        loadedTranscriptSessionID = session.id
        updateTranscriptSearch()
    }

    /// People an action item can be given to: the meeting's named speakers, then those invited.
    private var ownerCandidates: [String] {
        var names: [String] = []
        for key in session.speakerKeys {
            let name = session.speakerName(for: key)
            // Unnamed remote speakers ("Speaker 2") aren't anyone to assign to.
            if key != "me", name == SpeakerNames.defaultName(for: key) { continue }
            if !names.contains(name) { names.append(name) }
        }
        for attendee in session.attendees where !names.contains(attendee) { names.append(attendee) }
        if names.isEmpty { names.append(SpeakerNames.defaultName(for: "me")) }
        return names
    }

    /// A new template rewrites the summary in it, after asking if the summary was edited by hand.
    private func setSummaryTemplate(_ template: SummaryTemplate) {
        session.summaryTemplate = template == AppSettings.summaryTemplate ? nil : template.rawValue
        try? modelContext.save()
        guard session.summary != nil || !session.segments.isEmpty else { return }
        if session.summary?.editedAt != nil {
            let alert = NSAlert()
            alert.messageText = "Rewrite the summary as \(template.label)?"
            alert.informativeText = "This replaces the summary, including your edits."
            alert.addButton(withTitle: "Rewrite")
            alert.addButton(withTitle: "Not Now")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        summaryController?.start()
    }

    private func beginRenamingSpeaker(_ key: String) {
        speakerNameDraft = session.speakerNames[key] ?? ""
        renamingSpeakerKey = key
    }

    private static func makeTranscriptRows(from session: MeetingSession, translated: Bool) -> [TranscriptRowModel] {
        let showsTranslation = translated && session.translationLanguage != nil
        return session.segments
            .sorted { $0.timestamp < $1.timestamp }
            .map { segment in
                let translation = showsTranslation ? segment.translatedText : nil
                return TranscriptRowModel(
                    id: segment.persistentModelID,
                    startTime: segment.startTime,
                    elapsedText: MeetingMarkdownExporter.elapsedTimestamp(segment.startTime, since: session.startedAt),
                    clockText: segment.startTime.formatted(date: .omitted, time: .standard),
                    speaker: segment.speaker,
                    speakerKey: segment.speakerKey,
                    speakerName: session.speakerName(of: segment),
                    text: translation ?? segment.text,
                    originalText: translation == nil ? nil : segment.text,
                    highlightQuery: ""
                )
            }
    }
}

/// "Share | ⌄": Share opens the macOS share sheet with the meeting as Markdown; the menu has
/// copy, export, archive and delete. The Markdown is only built when the meeting is shared
/// (`MeetingMarkdownShareItem`), since this view re-renders with its parent.
private struct MeetingShareButton: View {
    @Environment(\.modelContext) private var modelContext
    let session: MeetingSession
    var onRename: (() -> Void)?
    /// Nil when there's no saved audio, or it's recording or already transcribing.
    var onRetranscribe: (() -> Void)?
    var onIdentifySpeakers: (() -> Void)?
    var onSetTemplate: ((SummaryTemplate) -> Void)?
    var onSetLanguage: ((String) -> Void)?
    var onExport: (() -> Void)?
    var onArchive: (() -> Void)?
    var onUnarchive: (() -> Void)?
    var onDelete: (() -> Void)?

    var body: some View {
        HStack(spacing: 0) {
            ShareLink(
                item: MeetingMarkdownShareItem(
                    sessionID: session.persistentModelID,
                    container: modelContext.container
                ),
                subject: Text(session.displayTitle),
                preview: SharePreview(session.displayTitle)
            ) {
                HStack(spacing: 6) {
                    Image(systemName: "link")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Share")
                }
                .padding(.leading, 12)
                .padding(.trailing, 10)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .clickableCursor()
            .help("Share this meeting as Markdown")

            Rectangle()
                .fill(AppTheme.border)
                .frame(width: 1, height: 30)

            Menu {
                if let onRename {
                    Button("Rename…", action: onRename)
                }
                Button("Re-transcribe…") { onRetranscribe?() }
                    .disabled(onRetranscribe == nil)
                Button("Identify Speakers") { onIdentifySpeakers?() }
                    .disabled(onIdentifySpeakers == nil)
                    .help(SpeakerModelStore.shared.isInstalled
                          ? "Tell the people on the call apart from the saved meeting audio"
                          : "Install speaker identification in Settings ▸ Transcription")
                if let onSetLanguage {
                    Menu("Transcription Language") {
                        let current = session.transcriptionLanguage ?? AppSettings.transcriptionLanguage
                        languageItem("Same as Settings (\(TranscriptionLanguage.displayName(for: AppSettings.transcriptionLanguage)))", AppSettings.transcriptionLanguage, isOn: session.transcriptionLanguage == nil, onSetLanguage)
                        Divider()
                        languageItem(TranscriptionLanguage.displayName(for: TranscriptionLanguage.detect), TranscriptionLanguage.detect, isOn: session.transcriptionLanguage != nil && current == TranscriptionLanguage.detect, onSetLanguage)
                        ForEach(TranscriptionLanguage.choices, id: \.code) { choice in
                            languageItem(choice.name, choice.code, isOn: session.transcriptionLanguage == choice.code, onSetLanguage)
                        }
                    }
                }
                Menu("Summary Template") {
                    let current = SummaryTemplate.resolved(session.summaryTemplate)
                    ForEach(SummaryTemplate.allCases) { template in
                        Button {
                            onSetTemplate?(template)
                        } label: {
                            if template == current { Label(template.label, systemImage: "checkmark") } else { Text(template.label) }
                        }
                    }
                }
                .disabled(onSetTemplate == nil)
                Divider()
                Button("Copy Summary") {
                    MeetingMarkdownExporter.copyToPasteboard(MeetingMarkdownExporter.summaryMarkdown(for: session))
                }
                .disabled(session.summary == nil)
                Button("Copy Transcript") {
                    MeetingMarkdownExporter.copyToPasteboard(MeetingMarkdownExporter.transcriptText(for: session))
                }
                .disabled(session.segments.isEmpty)
                if onExport != nil {
                    Menu("Export") { ExportMenuItems(session: session) }
                }
                Divider()
                Button("Send Summary to Notes") { MeetingSendActions.sendToNotes(session) }
                    .disabled(session.summary == nil)
                Button("Add Action Items to Reminders") { MeetingSendActions.sendToReminders(session) }
                    .disabled(RemindersExporter.pendingItems(of: session).isEmpty)
                if onArchive != nil || onUnarchive != nil || onDelete != nil {
                    Divider()
                }
                if let onUnarchive {
                    Button("Unarchive", action: onUnarchive)
                }
                if let onArchive {
                    Button("Archive", action: onArchive)
                }
                if let onDelete {
                    Button("Delete", role: .destructive, action: onDelete)
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .clickableCursor()
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More meeting actions")
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(AppTheme.textPrimary)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(AppTheme.bgSidebar))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(AppTheme.border, lineWidth: 1))
        .fixedSize()
    }
}

private func languageItem(_ title: String, _ code: String, isOn: Bool, _ action: @escaping (String) -> Void) -> some View {
    Button {
        action(code)
    } label: {
        if isOn {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }
}

private enum DetailTab: CaseIterable, Hashable {
    case summary, transcript, askAI

    var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    var title: String {
        switch self {
        case .summary: "Summary"
        case .transcript: "Transcript"
        case .askAI: "Ask AI"
        }
    }
}

private struct SummarySectionHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(AppTheme.textPrimary)
            .padding(.top, 32)
            .padding(.bottom, 12)
    }
}

private struct EmptySummaryCard: View {
    let controller: MeetingSummaryController?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("No summary yet")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Text("Generate one from the meeting transcript.")
                .font(.system(size: 13))
                .foregroundStyle(AppTheme.textSecondary)
            if let controller {
                if let errorMessage = controller.errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(AppTheme.danger)
                }
                GenerateButton(
                    title: "Generate Summary",
                    isGenerating: controller.isGenerating,
                    isProminent: true,
                    isEnabled: controller.canGenerate,
                    onStop: controller.cancel
                ) {
                    controller.start()
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AppTheme.bgSidebar))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AppTheme.border, lineWidth: 1))
    }
}

private struct SummaryFooter: View {
    let generatedAt: Date
    let editedAt: Date?
    let controller: MeetingSummaryController?
    let onEdit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let errorMessage = controller?.errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.danger)
            }
            HStack(spacing: 10) {
                Text(footerText)
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.textSecondary)
                DetailPillButton(title: "Edit", systemImage: "pencil", action: onEdit)
                    .disabled(controller?.isGenerating ?? false)
                if let controller {
                    GenerateButton(
                        title: "Regenerate",
                        isGenerating: controller.isGenerating,
                        isEnabled: controller.canGenerate,
                        confirmation: editedAt == nil ? nil : "Regenerating replaces the summary, key points and action items, including your edits.",
                        onStop: controller.cancel
                    ) {
                        controller.start()
                    }
                }
            }
        }
    }

    private var footerText: String {
        if let editedAt {
            return "Summary edited \(editedAt.formatted(.relative(presentation: .named)))"
        }
        return "Summary generated \(generatedAt.formatted(.relative(presentation: .named)))"
    }
}

/// Generates, and while it's generating, stops: hovering "Generating…" turns it into Stop.
private struct GenerateButton: View {
    let title: String
    let isGenerating: Bool
    var isProminent = false
    let isEnabled: Bool
    /// Asked first, when generating would replace something the user wrote.
    var confirmation: String?
    let onStop: () -> Void
    let action: () -> Void

    @State private var isHovered = false
    @State private var isConfirming = false

    var body: some View {
        DetailPillButton(
            title: isGenerating ? (isHovered ? "Stop Generating" : "Generating…") : title,
            systemImage: isGenerating && isHovered ? "stop.fill" : "text.append",
            isProminent: isProminent,
            action: isGenerating ? onStop : start
        )
        .onHover { isHovered = $0 }
        .confirmationDialog("Replace your edits?", isPresented: $isConfirming) {
            Button("\(title)", role: .destructive, action: action)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmation ?? "")
        }
        .disabled(!isEnabled && !isGenerating)
        .opacity(isEnabled || isGenerating ? 1 : 0.5)
        .help(isGenerating ? "Stop generating" : "")
    }

    private func start() {
        if confirmation != nil {
            isConfirming = true
        } else {
            action()
        }
    }
}

private struct SessionActionItemsSection: View {
    let items: [ActionItem]
    let controller: ActionItemsController?
    var highlightQuery: String = ""
    var isSearching: Bool = false
    var isEdited = false
    var ownerCandidates: [String] = []
    var onAddItem: (() -> Void)?

    var body: some View {
        SummarySectionHeading(title: "Action Items")
        VStack(alignment: .leading, spacing: 12) {
            if items.isEmpty {
                Text("No action items yet.")
                    .font(.system(size: 14))
                    .foregroundStyle(AppTheme.textSecondary)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(items, id: \.persistentModelID) { item in
                        ActionItemRow(item: item, highlightQuery: highlightQuery, ownerCandidates: ownerCandidates) {
                            controller?.toggleCompletion(for: item)
                        }
                    }
                }
            }

            if !isSearching, let controller {
                if let errorMessage = controller.errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(AppTheme.danger)
                }
                HStack(spacing: 8) {
                    if let onAddItem {
                        DetailPillButton(title: "Add Item", systemImage: "plus", action: onAddItem)
                            .disabled(controller.isGenerating)
                    }
                    GenerateButton(
                        title: items.isEmpty ? "Generate Action Items" : "Regenerate Action Items",
                        isGenerating: controller.isGenerating,
                        isEnabled: controller.canGenerate,
                        confirmation: isEdited && !items.isEmpty ? "Regenerating replaces the action items, including the ones you added or changed." : nil,
                        onStop: controller.cancel
                    ) {
                        controller.start()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "With Ann, Bob and 3 others", from the calendar event; all of them on hover.
private struct AttendeesLine: View {
    let attendees: [String]

    var body: some View {
        Label {
            Text(summary)
                .lineLimit(1)
        } icon: {
            Image(systemName: "person.2")
        }
        .font(.system(size: 13))
        .foregroundStyle(AppTheme.textSecondary)
        .help(attendees.joined(separator: "\n"))
    }

    private var summary: String {
        let shown = attendees.prefix(3).joined(separator: ", ")
        let rest = attendees.count - 3
        return rest > 0 ? "With \(shown) and \(rest) other\(rest == 1 ? "" : "s")" : "With \(shown)"
    }
}

private struct TranscriptRowModel: Identifiable, Equatable {
    let id: PersistentIdentifier
    let startTime: Date
    let elapsedText: String
    let clockText: String
    let speaker: Speaker
    /// "me", "other" or "other-N" (`SpeakerNames`), and the name shown for it.
    let speakerKey: String
    let speakerName: String
    let text: String
    /// The line in its original language, under a translated `text`.
    var originalText: String? = nil
    let highlightQuery: String

    func highlighted(with query: String) -> TranscriptRowModel {
        TranscriptRowModel(
            id: id,
            startTime: startTime,
            elapsedText: elapsedText,
            clockText: clockText,
            speaker: speaker,
            speakerKey: speakerKey,
            speakerName: speakerName,
            text: text,
            originalText: originalText,
            highlightQuery: query
        )
    }
}

private struct AudioLoadKey: Hashable {
    let sessionID: UUID
    let endedAt: Date?
    let isInUse: Bool
}

/// A transcript row in the editor, keyed apart from the plain rows and from earlier edits.
private struct EditRow: Identifiable {
    let session: UUID
    let row: TranscriptRowModel
    var id: String { "\(session)-\(row.id.hashValue)" }
}

private struct TranscriptRowView: View, Equatable {
    let row: TranscriptRowModel
    /// The line playing now.
    var isCurrent = false
    /// Its audio was saved, so its time plays it.
    var canPlay = false
    var onPlay: (() -> Void)?
    var onRenameSpeaker: (() -> Void)?

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Button {
                    onRenameSpeaker?()
                } label: {
                    Text(row.speakerName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AppTheme.textPrimary)
                }
                .buttonStyle(.plain)
                .clickableCursor()
                .help("Rename \(row.speakerName) in this meeting")
                if canPlay, let onPlay {
                    Button(action: onPlay) {
                        HStack(spacing: 3) {
                            Image(systemName: isCurrent ? "speaker.wave.2.fill" : "play.fill")
                                .font(.system(size: 8))
                                .opacity(isHovered || isCurrent ? 1 : 0)
                            Text(row.elapsedText)
                                .font(.system(size: 12))
                                .monospacedDigit()
                        }
                        .foregroundStyle(isCurrent ? AppTheme.accent : AppTheme.textSecondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .clickableCursor()
                    .onHover { isHovered = $0 }
                    .help("Play from \(row.elapsedText) (\(row.clockText))")
                    .accessibilityLabel("Play from \(row.elapsedText)")
                } else {
                    Text(row.elapsedText)
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(AppTheme.textSecondary)
                        .help(row.clockText)
                }
            }
            HighlightedText(text: row.text, query: row.highlightQuery, font: .system(size: 15))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            if let original = row.originalText {
                Text(original)
                    .font(.system(size: 13))
                    .foregroundStyle(AppTheme.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 9)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isCurrent ? AppTheme.bgInput : Color.clear)
        )
        .padding(.horizontal, -10)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row && lhs.isCurrent == rhs.isCurrent && lhs.canPlay == rhs.canPlay
    }
}

/// Decisions and Open Questions: a heading and one line per item with a symbol. Hidden when empty.
private struct SymbolListSection: View {
    let title: String
    let systemImage: String
    let lines: [String]
    var query: String = ""

    var body: some View {
        if !lines.isEmpty {
            SummarySectionHeading(title: title)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Image(systemName: systemImage)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(AppTheme.textSecondary)
                        HighlightedText(text: line, query: query, font: .system(size: 15))
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

private struct ActionItemRow: View {
    let item: ActionItem
    var highlightQuery: String = ""
    var ownerCandidates: [String] = []
    let onToggle: () -> Void

    @State private var isPickingDueDate = false
    @State private var isNamingOwner = false
    @State private var isHovered = false
    @State private var ownerDraft = ""

    var body: some View {
        // Only the checkbox toggles, so the text stays selectable.
        HStack(alignment: .top, spacing: 10) {
            Button(action: onToggle) {
                Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(item.isCompleted ? AppTheme.success : AppTheme.textSecondary)
                    .frame(width: 20, alignment: .center)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .clickableCursor()
            .help(item.isCompleted ? "Mark as not done" : "Mark as done")
            .accessibilityLabel(item.isCompleted ? "Mark as not done" : "Mark as done")

            VStack(alignment: .leading, spacing: 3) {
                HighlightedText(
                    text: item.text,
                    query: highlightQuery,
                    font: .system(size: 15),
                    foreground: item.isCompleted ? AppTheme.textSecondary : AppTheme.textPrimary
                )
                .strikethrough(item.isCompleted, color: AppTheme.textSecondary)
                .textSelection(.enabled)
                .multilineTextAlignment(.leading)
                if let assignment = item.assignmentText {
                    Label(assignment, systemImage: item.isOverdue ? "exclamationmark.circle" : "person.crop.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(item.isOverdue ? AppTheme.danger : AppTheme.textSecondary)
                        .labelStyle(.titleAndIcon)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .popover(isPresented: $isPickingDueDate, arrowEdge: .bottom) {
                DueDatePicker(item: item) { isPickingDueDate = false }
            }

            // Right-clicking the text gets the text's own menu, so the same items are here too.
            Menu {
                assignmentMenu
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppTheme.textSecondary)
                    .frame(width: 24, height: 20)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(isHovered || isPickingDueDate ? 1 : 0)
            .clickableCursor()
            .help("Owner and due date")
            .accessibilityLabel("Owner and due date")
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .contextMenu { assignmentMenu }
        .alert("Assign To", isPresented: $isNamingOwner) {
            TextField("Name", text: $ownerDraft)
            Button("Assign") { setOwner(ownerDraft) }
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Who's doing \u{201C}\(item.text)\u{201D}?")
        }
    }

    @ViewBuilder
    private var assignmentMenu: some View {
            Menu("Assign To") {
                ForEach(ownerCandidates, id: \.self) { name in
                    Button {
                        setOwner(name)
                    } label: {
                        if item.owner == name { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
                Divider()
                Button("Someone Else…") {
                    ownerDraft = item.owner ?? ""
                    isNamingOwner = true
                }
                if item.owner != nil {
                    Button("Nobody") { setOwner(nil) }
                }
            }
            Button(item.dueDate == nil ? "Set Due Date…" : "Change Due Date…") { isPickingDueDate = true }
            if item.dueDate != nil {
                Button("Remove Due Date") { setDueDate(nil) }
            }
    }

    private func setOwner(_ name: String?) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        item.owner = trimmed?.isEmpty == false ? trimmed : nil
        try? item.modelContext?.save()
    }

    private func setDueDate(_ date: Date?) {
        item.dueDate = date.map { Calendar.current.startOfDay(for: $0) }
        try? item.modelContext?.save()
    }
}

/// A calendar to pick an action item's due date, with shortcuts for the usual ones.
private struct DueDatePicker: View {
    let item: ActionItem
    let onDone: () -> Void
    @State private var date: Date

    init(item: ActionItem, onDone: @escaping () -> Void) {
        self.item = item
        self.onDone = onDone
        _date = State(initialValue: item.dueDate ?? Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                shortcut("Today", days: 0)
                shortcut("Tomorrow", days: 1)
                shortcut("Next Week", days: 7)
            }
            DatePicker("Due", selection: $date, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
            HStack {
                if item.dueDate != nil {
                    Button("Remove") { save(nil) }
                }
                Spacer()
                Button("Cancel", action: onDone)
                Button("Set") { save(date) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 260)
    }

    private func shortcut(_ title: String, days: Int) -> some View {
        Button(title) {
            save(Calendar.current.date(byAdding: .day, value: days, to: .now))
        }
        .controlSize(.small)
    }

    private func save(_ date: Date?) {
        item.dueDate = date.map { Calendar.current.startOfDay(for: $0) }
        try? item.modelContext?.save()
        onDone()
    }
}

#Preview {
    let session = MeetingSession(title: "Weekly Sync")
    session.segments = [
        TranscriptSegment(text: "Let's review the roadmap.", speaker: .other),
        TranscriptSegment(text: "Sounds good.", speaker: .me),
    ]
    session.summary = MeetingSummary(
        summaryText: "The team reviewed the roadmap and agreed on next steps.",
        keyPoints: ["Roadmap review"],
        actionItems: [
            ActionItem(text: "Share updated timeline", sortOrder: 0),
            ActionItem(text: "Schedule design review", sortOrder: 1),
        ]
    )
    return SessionDetailView(
        session: session,
        onContinue: {},
        onArchive: {},
        onExport: {},
        onDelete: {}
    )
    .frame(width: 900, height: 700)
    .preferredColorScheme(.dark)
}
