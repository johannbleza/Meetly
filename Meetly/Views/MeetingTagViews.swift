import SwiftData
import SwiftUI

/// A meeting's tags under its title: one chip each (× on hover removes it) and "+ Tag".
struct MeetingTagsRow: View {
    @Environment(\.modelContext) private var modelContext
    let session: MeetingSession
    /// "+ Tag" can be hidden until the pointer is near; it stays while its picker is open.
    var showsAddButton = true
    @State private var isAdding = false

    var body: some View {
        HStack(spacing: 6) {
            ForEach(session.tagList, id: \.self) { tag in
                TagChip(tag: tag) { session.removeTag(tag) }
            }
            Button {
                isAdding = true
            } label: {
                Label(session.tagList.isEmpty ? "Add Tag" : "Tag", systemImage: "plus")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AppTheme.textSecondary)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Capsule().strokeBorder(AppTheme.border, style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .clickableCursor()
            .opacity(showsAddButton || isAdding ? 1 : 0)
            .allowsHitTesting(showsAddButton || isAdding)
            .help("Add a tag")
            .popover(isPresented: $isAdding, arrowEdge: .bottom) {
                TagPicker(session: session, suggestions: MeetingTags.all(in: modelContext)) { isAdding = false }
            }
        }
    }
}

struct TagChip: View {
    let tag: String
    var onRemove: (() -> Void)?
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 4) {
            Text("#" + tag)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                }
                .buttonStyle(.plain)
                .clickableCursor()
                .opacity(isHovered ? 1 : 0)
                .frame(width: isHovered ? nil : 0)
                .help("Remove #\(tag)")
                .accessibilityLabel("Remove tag \(tag)")
            }
        }
        .foregroundStyle(AppTheme.accent)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Capsule().fill(AppTheme.accent.opacity(0.12)))
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

/// Type a tag (Return adds it) or pick one already used.
struct TagPicker: View {
    let session: MeetingSession
    let suggestions: [String]
    let onDone: () -> Void
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("New tag", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit {
                    session.addTag(text)
                    onDone()
                }
            let matching = suggestions.filter { !session.hasTag($0) && (text.isEmpty || $0.localizedCaseInsensitiveContains(text)) }
            if !matching.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(matching.prefix(12), id: \.self) { tag in
                            Button {
                                session.addTag(tag)
                                onDone()
                            } label: {
                                Text("#" + tag)
                                    .font(.system(size: 13))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 4)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .clickableCursor()
                        }
                    }
                }
                .frame(maxHeight: 180)
            }
        }
        .padding(12)
        .frame(width: 220)
        .onAppear { isFocused = true }
    }
}

/// "Tags" in a meeting's context menu: every tag in use to toggle, and a new one.
struct TagsMenu: View {
    @Environment(\.modelContext) private var modelContext
    let session: MeetingSession

    var body: some View {
        Menu("Tags") {
            let all = MeetingTags.all(in: modelContext)
            ForEach(all, id: \.self) { tag in
                Button {
                    session.toggleTag(tag)
                } label: {
                    if session.hasTag(tag) { Label("#" + tag, systemImage: "checkmark") } else { Text("#" + tag) }
                }
            }
            if !all.isEmpty { Divider() }
            Button("New Tag…") { MeetingTagNamer.shared.begin(session) }
        }
    }
}

/// The "New Tag" alert, one for the whole window like `MeetingRenamer`.
@MainActor
@Observable
final class MeetingTagNamer {
    static let shared = MeetingTagNamer()
    var session: MeetingSession?
    var draft = ""

    func begin(_ session: MeetingSession) {
        draft = ""
        self.session = session
    }
}

extension View {
    func meetingTagAlert() -> some View {
        modifier(MeetingTagAlert())
    }
}

private struct MeetingTagAlert: ViewModifier {
    @Bindable private var namer = MeetingTagNamer.shared

    func body(content: Content) -> some View {
        content.alert("New Tag", isPresented: Binding(get: { namer.session != nil }, set: { if !$0 { namer.session = nil } })) {
            TextField("Tag", text: $namer.draft)
            Button("Add") {
                namer.session?.addTag(namer.draft)
                namer.session = nil
            }
            .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) { namer.session = nil }
        } message: {
            Text("Tag \u{201C}\(namer.session?.displayTitle ?? "")\u{201D}.")
        }
    }
}
