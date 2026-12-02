import AppKit
import SwiftUI

/// Search mode (⌘K): a large search field over a list of every meeting, active and archived,
/// each previewing where the query matched. ↑/↓ or ⌃N/⌃P move the selection, Return opens it,
/// Escape clears the query and then leaves search mode.
struct MeetingSearchView: View {
    let search: SidebarSearchModel
    /// Every meeting, newest first.
    let sessions: [MeetingSession]
    /// Bumped by ⌘K so pressing it again refocuses (and selects) the field.
    let focusRequest: Int
    /// False while the title-bar pill is still morphing into the field; the field and results fade in after.
    let isRevealed: Bool
    let fieldAnchor: LiquidAnchor
    /// Called once the field has its frame, so the pill can morph into it.
    let onFieldLaidOut: () -> Void
    let actions: (MeetingSession) -> MeetingItemActions
    let onClose: () -> Void

    @FocusState private var isFieldFocused: Bool
    /// A shared object, not `@State` values: the key monitor's closure outlives this view value,
    /// and writes through a stale copy's state never reached the list.
    @State private var selection = SearchSelection()
    @State private var keyMonitor = SearchKeyMonitor()
    @State private var didReportLayout = false
    @State private var library = LibraryQuestionController()

    private static let recentLimit = 8

    private var results: [MeetingSession] {
        search.isSearching ? sessions.filter(search.matches) : Array(sessions.filter { !$0.isArchivedValue }.prefix(Self.recentLimit))
    }

    var body: some View {
        let results = results

        VStack(alignment: .leading, spacing: 0) {
            searchField(results: results)
                .background(LiquidAnchorView(anchor: fieldAnchor))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { _ in
                    guard !didReportLayout else { return }
                    didReportLayout = true
                    // After this layout pass lands in AppKit, so the anchor has its frame
                    // and the field is in the window and can take focus.
                    DispatchQueue.main.async {
                        isFieldFocused = true
                        onFieldLaidOut()
                    }
                }
                .padding(.bottom, 22)

            Group {
                if library.question != nil {
                    LibraryAnswerCard(library: library, sessions: sessions, open: { actions($0).onOpen() })
                        .padding(.bottom, 18)
                } else if !search.text.trimmingCharacters(in: .whitespaces).isEmpty {
                    AskLibraryRow(question: search.text, action: askLibrary)
                        .padding(.bottom, 14)
                }
                resultsSection(results: results)
            }
            .opacity(isRevealed ? 1 : 0)
            .offset(y: isRevealed ? 0 : -6)
        }
        .frame(maxWidth: 760, alignment: .leading)
        .padding(.horizontal, 32)
        .padding(.top, 36)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .appPanelBackground(AppTheme.bgPrimary)
        // Focus set while the view is still being inserted is dropped, so it's also set once
        // the field is laid out (above) and again when the morph reveals it.
        .task { isFieldFocused = true }
        .onChange(of: isRevealed) { _, revealed in
            if revealed { isFieldFocused = true }
        }
        .onAppear {
            let selection = selection
            keyMonitor.start(moveSelection: { selection.move(by: $0) }, escape: handleEscape, ask: askLibrary)
        }
        .onDisappear { keyMonitor.stop() }
        .onChange(of: focusRequest) { _, _ in isFieldFocused = true }
        // Keep the selection on the first result as the results change.
        .onChange(of: results.map(\.id), initial: true) { _, ids in
            selection.resultIDs = ids
            if selection.selectedID.map({ !ids.contains($0) }) ?? true {
                selection.selectedID = ids.first
            }
        }
        .onChange(of: search.needle) { _, _ in
            selection.selectedID = results.first?.id
        }
    }

    private func resultsSection(results: [MeetingSession]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            AppSectionHeader(title: header(count: results.count))
                .padding(.horizontal, 12)
                .padding(.bottom, 10)

            if results.isEmpty {
                MeetingActivityEmptyState(
                    systemImage: "magnifyingglass",
                    title: search.isSearching ? "No matches" : "No meetings yet",
                    message: search.isSearching
                        ? "Try a different search term."
                        : "Start a meeting to capture transcripts and summaries."
                )
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(results) { session in
                                SearchResultRowView(
                                    session: session,
                                    query: search.needle,
                                    isSelected: session.id == selection.selectedID,
                                    actions: actions(session)
                                )
                                .id(session.id)
                            }
                        }
                        .padding(.bottom, 32)
                    }
                    .scrollIndicators(.automatic)
                    .onChange(of: selection.selectedID) { _, id in
                        guard let id else { return }
                        withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(id) }
                    }
                }
            }
        }
    }

    /// The morph hands over to this field: its background appears at once (the same color
    /// and shape as the morph), and its contents fade in.
    private func searchField(results: [MeetingSession]) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(AppTheme.textSecondary)

            TextField("Search meetings, transcripts and summaries", text: Bindable(search).text)
                .textFieldStyle(.plain)
                .font(.system(size: 20))
                .foregroundStyle(AppTheme.textPrimary)
                .focused($isFieldFocused)
                .onSubmit { open(results: results) }

            if !search.text.isEmpty {
                Button {
                    search.text = ""
                    isFieldFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(AppTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .clickableCursor()
                .accessibilityLabel("Clear search")
            }

            Text("esc")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AppTheme.textSecondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(AppTheme.border, lineWidth: 1))
                .help(search.text.isEmpty ? "Close search" : "Clear search")
        }
        .padding(.horizontal, 18)
        .opacity(isRevealed ? 1 : 0)
        .frame(height: 56)
        .overlay(
            RoundedRectangle(cornerRadius: SearchMorphDriver.fieldCorner, style: .continuous)
                .stroke(isFieldFocused ? AppTheme.focusRing : AppTheme.border, lineWidth: 1)
                .opacity(isRevealed ? 1 : 0)
        )
        .background(
            RoundedRectangle(cornerRadius: SearchMorphDriver.fieldCorner, style: .continuous)
                .fill(AppTheme.bgInput)
                .opacity(isRevealed ? 1 : 0)
                .transaction { $0.animation = nil }
        )
        .contentShape(Rectangle())
        .onTapGesture { isFieldFocused = true }
    }

    private func header(count: Int) -> String {
        guard search.isSearching else { return "Recent meetings" }
        return count == 1 ? "1 meeting" : "\(count) meetings"
    }

    /// ⌘Return: asks the AI about all meetings instead of opening the selected one.
    private func askLibrary() {
        library.ask(search.text, sessions: sessions)
    }

    /// Esc closes an answer, then clears the query; with nothing typed it leaves search mode.
    private func handleEscape() {
        if library.question != nil {
            library.clear()
        } else if search.text.isEmpty {
            onClose()
        } else {
            search.text = ""
            isFieldFocused = true
        }
    }

    private func open(results: [MeetingSession]) {
        guard let session = results.first(where: { $0.id == selection.selectedID }) ?? results.first else { return }
        actions(session).onOpen()
    }
}

/// The highlighted search result, moved by the arrow keys and ⌃N/⌃P.
@MainActor
@Observable
private final class SearchSelection {
    var selectedID: UUID?
    var resultIDs: [UUID] = []

    func move(by offset: Int) {
        guard !resultIDs.isEmpty else { return }
        let current = resultIDs.firstIndex { $0 == selectedID } ?? -1
        let next = min(max(current + offset, 0), resultIDs.count - 1)
        selectedID = resultIDs[next]
    }
}

/// Catches ↑/↓, ⌃N/⌃P and Esc in the main window before the search field's editor does, which would
/// otherwise move the caret (⌃N/⌃P are its Emacs bindings) or open word completion (Esc).
@MainActor
private final class SearchKeyMonitor {
    private var monitor: Any?

    func start(moveSelection: @escaping (Int) -> Void, escape: @escaping () -> Void, ask: @escaping () -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard MainWindowController.shared.isMainWindow(event.window) else { return event }
            // Leave keys alone while an input method is composing text.
            if let editor = event.window?.firstResponder as? NSTextView, editor.hasMarkedText() {
                return event
            }
            if event.keyCode == 53, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                escape()
                return nil
            }
            if event.keyCode == 36 || event.keyCode == 76,
               event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
                ask()
                return nil
            }
            guard let offset = Self.offset(for: event) else { return event }
            moveSelection(offset)
            return nil
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }

    private static func offset(for event: NSEvent) -> Int? {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch event.keyCode {
        case 125 where modifiers.isEmpty: return 1   // ↓
        case 126 where modifiers.isEmpty: return -1  // ↑
        default: break
        }
        guard modifiers == .control else { return nil }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "n": return 1
        case "p": return -1
        default: return nil
        }
    }
}


/// "Ask AI about your meetings" under the search field, while something is typed.
private struct AskLibraryRow: View {
    let question: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(AppTheme.accent)
                Text("Ask AI about all your meetings: ")
                    .foregroundStyle(AppTheme.textSecondary)
                + Text("\u{201C}\(question.trimmingCharacters(in: .whitespaces))\u{201D}")
                    .foregroundStyle(AppTheme.textPrimary)
                Spacer(minLength: 8)
                Text("⌘↩")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AppTheme.textSecondary)
            }
            .font(.system(size: 14))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isHovered ? AppTheme.bgInput : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .clickableCursor()
        .onHover { isHovered = $0 }
        .help("Ask the AI, using your meetings' summaries and transcripts")
    }
}

/// The answer to a question about all meetings, with the meetings it names to open.
private struct LibraryAnswerCard: View {
    let library: LibraryQuestionController
    let sessions: [MeetingSession]
    let open: (MeetingSession) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(AppTheme.accent)
                Text(library.question ?? "")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button { library.clear() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AppTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .clickableCursor()
                .help("Close (esc)")
            }

            if let error = library.errorMessage {
                Text(error)
                    .font(.system(size: 14))
                    .foregroundStyle(AppTheme.danger)
            } else if library.answer.isEmpty {
                Text(library.isAnswering ? "Thinking…" : "")
                    .font(.system(size: 14))
                    .foregroundStyle(AppTheme.textSecondary)
            } else {
                ScrollView {
                    Text(library.answer)
                        .font(.system(size: 15))
                        .lineSpacing(4)
                        .foregroundStyle(AppTheme.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 260)
                .fixedSize(horizontal: false, vertical: true)
            }

            if !library.isAnswering, !cited.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                    ForEach(cited) { session in
                        Button { open(session) } label: {
                            Label(session.displayTitle, systemImage: "doc.text")
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .frame(height: 26)
                                .background(Capsule().fill(AppTheme.bgInput))
                        }
                        .buttonStyle(.plain)
                        .clickableCursor()
                        .help("Open \(session.displayTitle)")
                    }
                    }
                }
                .scrollIndicators(.never)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AppTheme.bgSidebar))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.border, lineWidth: 1))
    }

    /// Meetings the answer names by title; else the best matches it was given.
    private var cited: [MeetingSession] {
        let sources = library.sourceIDs.compactMap { id in sessions.first { $0.id == id } }
        let named = sources.filter { library.answer.localizedCaseInsensitiveContains($0.displayTitle) }
        return Array((named.isEmpty ? sources : named).prefix(4))
    }
}
