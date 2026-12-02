import SwiftData
import SwiftUI

/// Where each bookmark goes in the transcript: before the first line that started after it,
/// or after the last line.
struct BookmarkPlacement {
    var before: [PersistentIdentifier: [MeetingBookmark]] = [:]
    var trailing: [MeetingBookmark] = []

    init(bookmarks: [MeetingBookmark], rows: [(id: PersistentIdentifier, start: Date)]) {
        for bookmark in bookmarks {
            if let row = rows.first(where: { $0.start > bookmark.date }) {
                before[row.id, default: []].append(bookmark)
            } else {
                trailing.append(bookmark)
            }
        }
    }
}

/// A bookmark between transcript lines: its time (plays from there), its note or "Bookmark",
/// and what was being said. Hovering shows Add Note and remove.
struct TranscriptBookmarkRow: View {
    let bookmark: MeetingBookmark
    let elapsedText: String
    let canPlay: Bool
    let onPlay: () -> Void
    let onSetNote: (String) -> Void
    let onRemove: () -> Void

    @State private var isHovered = false
    @State private var isEditingNote = false
    @State private var draft = ""

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "bookmark.fill")
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.accent)
            Button(action: onPlay) {
                Text(elapsedText)
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(canPlay ? AppTheme.accent : AppTheme.textSecondary)
            }
            .buttonStyle(.plain)
            .disabled(!canPlay)
            .clickableCursor()
            .help(canPlay ? "Play from here" : "")
            VStack(alignment: .leading, spacing: 2) {
                Text(bookmark.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                if let context = bookmark.context {
                    Text("\u{201C}\(context)\u{201D}")
                        .font(.system(size: 12))
                        .foregroundStyle(AppTheme.textSecondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 10) {
                Button(bookmark.note == nil ? "Add Note" : "Edit Note") {
                    draft = bookmark.note ?? ""
                    isEditingNote = true
                }
                .popover(isPresented: $isEditingNote, arrowEdge: .bottom) {
                    TextField("Note", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .padding(12)
                        .onSubmit {
                            onSetNote(draft)
                            isEditingNote = false
                        }
                }
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                }
                .help("Remove bookmark")
                .accessibilityLabel("Remove bookmark")
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(AppTheme.textSecondary)
            .clickableCursor()
            .opacity(isHovered || isEditingNote ? 1 : 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(AppTheme.accentSoft.opacity(isHovered ? 0.9 : 0.55)))
        .padding(.vertical, 4)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Bookmark at \(elapsedText)")
    }
}
