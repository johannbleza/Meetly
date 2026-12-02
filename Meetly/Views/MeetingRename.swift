import SwiftUI

/// The meeting being renamed from a list's context menu. The main window shows one rename
/// field at a time, wherever it was asked for.
@MainActor @Observable
final class MeetingRenamer {
    static let shared = MeetingRenamer()

    var session: MeetingSession?
    var draft = ""

    private init() {}

    func begin(_ session: MeetingSession) {
        draft = session.displayTitle
        self.session = session
    }

    func commit() {
        session?.rename(to: draft)
        session = nil
    }
}

extension View {
    /// The rename prompt for `MeetingRenamer`, attached once to the main window.
    func meetingRenameAlert() -> some View {
        modifier(MeetingRenameAlert())
    }
}

private struct MeetingRenameAlert: ViewModifier {
    @Bindable private var renamer = MeetingRenamer.shared

    func body(content: Content) -> some View {
        content.alert(
            "Rename Meeting",
            isPresented: Binding(
                get: { renamer.session != nil },
                set: { if !$0 { renamer.session = nil } }
            )
        ) {
            TextField("Title", text: $renamer.draft)
            Button("Cancel", role: .cancel) { renamer.session = nil }
            Button("Rename") { renamer.commit() }
        }
    }
}

/// The meeting page's title: click it to edit it in place. Return saves, Escape cancels, and
/// clicking away saves.
struct EditableMeetingTitle: View {
    let session: MeetingSession
    @Binding var isEditing: Bool
    var font: Font = .system(size: 32, weight: .semibold)

    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            if isEditing {
                TextField("Meeting title", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(font)
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(1...3)
                    .focused($isFocused)
                    .onSubmit(commit)
                    .onExitCommand { isEditing = false }
                    .onChange(of: isFocused) { _, focused in
                        if !focused, isEditing { commit() }
                    }
                    .accessibilityLabel("Meeting title")
            } else {
                Text(session.displayTitle)
                    .font(font)
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    // Selectable text takes the click for itself; the title is copied from its field.
                    .textSelection(.disabled)
                    .contentShape(Rectangle())
                    .onTapGesture { isEditing = true }
                    .help("Click to rename")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Renames the meeting")
            }
        }
        .onChange(of: isEditing, initial: true) { _, editing in
            guard editing else { return }
            draft = session.displayTitle
            DispatchQueue.main.async { isFocused = true }
        }
        .onChange(of: session.id) { _, _ in isEditing = false }
    }

    private func commit() {
        session.rename(to: draft)
        isEditing = false
    }
}
