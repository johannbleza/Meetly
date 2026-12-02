import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Asks for files and folders the AI may read for a meeting: a repo being discussed, a spec, a deck.
@MainActor
enum ContextPicker {
    static func pick() async -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.prompt = "Add"
        panel.message = "Choose files or folders the AI can read for this meeting. It can't change them, and web search is off while anything is attached."
        // Above the floating overlay, and out of screen shares like the rest of Meets.
        panel.level = .modalPanel
        ScreenShareExclusion.apply(to: panel)
        NSApp.activate()
        return await withCheckedContinuation { continuation in
            panel.begin { response in
                continuation.resume(returning: response == .OK ? panel.urls : [])
            }
        }
    }
}

/// The menu shown by the context button once something is attached.
@MainActor
enum ContextItemsMenu {
    static func show(items: [URL], onAdd: @escaping () -> Void, onRemove: @escaping (URL) -> Void) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(.sectionHeader(title: "AI can read"))

        for url in items {
            let item = NSMenuItem(title: url.lastPathComponent, action: nil, keyEquivalent: "")
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            item.toolTip = url.path
            let submenu = NSMenu()
            submenu.addItem(ClosureMenuItem(title: "Show in Finder", systemImage: "magnifyingglass") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            })
            submenu.addItem(ClosureMenuItem(title: "Remove", systemImage: "minus.circle") {
                onRemove(url)
            })
            item.submenu = submenu
            menu.addItem(item)
        }

        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Add Files or Folders…", systemImage: "plus", handler: onAdd))
        let note = NSMenuItem(title: "Read only. Web search is off while anything is attached.", action: nil, keyEquivalent: "")
        note.isEnabled = false
        menu.addItem(note)

        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, systemImage: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func fire() {
        handler()
    }
}

/// Attaches files and folders for the AI to read: just a paperclip until something is attached,
/// then its name (or how many there are).
struct AddContextButton: View {
    enum Style {
        /// The floating overlay's action chips.
        case floating
        /// The notch's quick-action chips.
        case notch
        /// Inside the meeting page's ask bar.
        case detail
    }

    let items: [URL]
    let style: Style
    /// Where the items get their own chips (`ContextChipStrip`), the button only adds more.
    var showsItems = true
    let onAdd: () -> Void
    let onRemove: (URL) -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let button = Button(action: tap) { label }
            .help(items.isEmpty || !showsItems
                ? "Add context: files or folders, like a repo being discussed, for AI to read. You can also drop them here."
                : items.map(\.path).joined(separator: "\n"))
            .accessibilityLabel(items.isEmpty || !showsItems ? "Add context" : "Context: \(title ?? "")")

        switch style {
        case .floating:
            button.buttonStyle(NotchPressStyle())
        case .notch:
            button.buttonStyle(NotchPressStyle()).notchControl()
        case .detail:
            button.buttonStyle(.plain).clickableCursor()
        }
    }

    private var title: String? {
        guard showsItems else { return nil }
        return switch items.count {
        case 0: nil
        case 1: items[0].lastPathComponent
        default: "\(items.count) items"
        }
    }

    private var symbol: String {
        guard items.count == 1 else { return "paperclip" }
        let url = items[0]
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            return "folder.fill"
        }
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
            return "photo"
        }
        return "doc.text"
    }

    @ViewBuilder
    private var label: some View {
        if let title {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    // Fixed to its ideal width (capped), so it hugs the name instead of
                    // stretching to fill the field beside it.
                    .frame(maxWidth: 110)
                    .fixedSize()
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(background, in: Capsule())
            .contentShape(Capsule())
        } else {
            // Nothing attached: just a small glyph, like the field's other controls.
            Image(systemName: "paperclip")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(foreground)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
    }

    private var foreground: AnyShapeStyle {
        switch style {
        case .floating: AnyShapeStyle(title == nil ? .secondary : .primary)
        case .notch: AnyShapeStyle(.white.opacity(isEnabled ? (title == nil ? 0.6 : 0.88) : 0.35))
        case .detail: AnyShapeStyle(title == nil ? AppTheme.textSecondary : AppTheme.textPrimary)
        }
    }

    private var background: AnyShapeStyle {
        switch style {
        case .floating: AnyShapeStyle(.quaternary.opacity(0.6))
        case .notch: AnyShapeStyle(.white.opacity(0.1))
        case .detail: AnyShapeStyle(AppTheme.bgInput)
        }
    }

    private func tap() {
        if items.isEmpty || !showsItems {
            onAdd()
        } else {
            ContextItemsMenu.show(items: items, onAdd: onAdd, onRemove: onRemove)
        }
    }
}

// MARK: - Chips

enum AttachmentMotion {
    /// Chips and thumbnails pop in with a little overshoot and shrink away when removed.
    static let pop: Animation = .spring(response: 0.36, dampingFraction: 0.7)
    /// The drop target lighting up under a drag.
    static let target: Animation = .spring(response: 0.28, dampingFraction: 0.8)

    static let chip: AnyTransition = .asymmetric(
        insertion: .scale(scale: 0.35, anchor: .leading).combined(with: .opacity),
        removal: .scale(scale: 0.6).combined(with: .opacity)
    )
}

/// What goes with the next question, on its own row above the question field: every attached
/// file and folder, and any pasted or dropped images, one chip each. Same row in the floating
/// overlay and the notch.
struct AttachmentTray: View {
    let contextItems: [URL]
    @Binding var images: [ChatImageAttachment]
    let style: AddContextButton.Style
    let onRemoveContext: (URL) -> Void

    static func isEmpty(contextItems: [URL], images: [ChatImageAttachment]) -> Bool {
        contextItems.isEmpty && images.isEmpty
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(images) { image in
                    ImageChip(attachment: image, style: style) {
                        withAnimation(AttachmentMotion.pop) {
                            images.removeAll { $0.id == image.id }
                        }
                    }
                    .transition(AttachmentMotion.chip)
                }
                ForEach(contextItems, id: \.self) { url in
                    ContextChip(url: url, style: style) {
                        withAnimation(AttachmentMotion.pop) { onRemoveContext(url) }
                    }
                    .transition(AttachmentMotion.chip)
                }
            }
            // Room for the pop's overshoot.
            .padding(.vertical, 2)
            .padding(.horizontal, 1)
        }
        .scrollClipDisabled()
        .animation(AttachmentMotion.pop, value: contextItems)
        .animation(AttachmentMotion.pop, value: images.map(\.id))
    }
}

/// Every attached file and folder as its own chip, each with a remove button.
struct ContextChipStrip: View {
    let items: [URL]
    let style: AddContextButton.Style
    let onRemove: (URL) -> Void

    var body: some View {
        AttachmentTray(contextItems: items, images: .constant([]), style: style, onRemoveContext: onRemove)
    }
}

private struct ImageChip: View {
    let attachment: ChatImageAttachment
    let style: AddContextButton.Style
    let onRemove: () -> Void

    var body: some View {
        AttachmentChipShell(style: style, removeLabel: "Remove image", onRemove: onRemove) {
            Group {
                if let image = attachment.nsImage {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "photo")
                }
            }
            .frame(width: 16, height: 16)
            .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
            Text("Image")
        }
    }
}

private struct ContextChip: View {
    let url: URL
    let style: AddContextButton.Style
    let onRemove: () -> Void

    var body: some View {
        AttachmentChipShell(style: style, removeLabel: "Remove \(url.lastPathComponent)", onRemove: onRemove) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 14, height: 14)
            Text(url.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 130)
                .fixedSize()
        }
        .help(url.path)
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Remove", role: .destructive, action: onRemove)
        }
    }
}

/// A capsule with an icon, a name and a remove button.
private struct AttachmentChipShell<Label: View>: View {
    let style: AddContextButton.Style
    let removeLabel: String
    let onRemove: () -> Void
    @ViewBuilder let label: Label

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 5) {
            label
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 7.5, weight: .bold))
                    .frame(width: 14, height: 14)
                    .background(removeBackground.opacity(isHovered ? 1 : 0.6), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .notchControl()
            .help("Remove")
            .accessibilityLabel(removeLabel)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(foreground)
        .padding(.leading, 6)
        .padding(.trailing, 3)
        .padding(.vertical, 3)
        .background(background, in: Capsule())
        .overlay(Capsule().strokeBorder(border, lineWidth: 0.5))
        .contentShape(Capsule())
        .onHover { isHovered = $0 }
    }

    private var foreground: AnyShapeStyle {
        switch style {
        case .floating: AnyShapeStyle(.primary)
        case .notch: AnyShapeStyle(.white.opacity(0.88))
        case .detail: AnyShapeStyle(AppTheme.textPrimary)
        }
    }

    private var background: AnyShapeStyle {
        switch style {
        case .floating, .notch: AnyShapeStyle(.white.opacity(isHovered ? 0.15 : 0.1))
        case .detail: AnyShapeStyle(AppTheme.bgInput)
        }
    }

    private var removeBackground: AnyShapeStyle {
        switch style {
        case .floating, .notch: AnyShapeStyle(.white.opacity(0.18))
        case .detail: AnyShapeStyle(AppTheme.border)
        }
    }

    private var border: AnyShapeStyle {
        switch style {
        case .floating, .notch: AnyShapeStyle(.white.opacity(0.08))
        case .detail: AnyShapeStyle(AppTheme.border)
        }
    }
}

// MARK: - Drag and drop

/// What a drop onto the overlay turns into: image files and dragged images go with the next
/// question, like a paste; everything else (files, folders) is attached to the meeting.
struct DroppedAttachments {
    var images: [ChatImageAttachment] = []
    var contextItems: [URL] = []

    var isEmpty: Bool { images.isEmpty && contextItems.isEmpty }

    static let acceptedTypes: [UTType] = [.fileURL, .image]

    /// Whether a drag carries something a drop would take, judged from its type names only:
    /// reading another app's pasteboard data can be refused or prompt on recent macOS.
    static func canAccept(pasteboardTypes types: [NSPasteboard.PasteboardType]) -> Bool {
        types.contains { type in
            if type == .fileURL || type.rawValue == "NSFilenamesPboardType" { return true }
            guard let uti = UTType(type.rawValue) else { return false }
            return uti.conforms(to: .image) || uti.conforms(to: .fileURL)
        }
    }

    static func load(from providers: [NSItemProvider]) async -> DroppedAttachments {
        var result = DroppedAttachments()
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                guard let url = await loadFileURL(provider) else { continue }
                if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true,
                   let image = ClipboardImageReader.attachment(fromImageAt: url) {
                    result.images.append(image)
                } else {
                    result.contextItems.append(url)
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
                      let data = await loadData(provider, type: .image),
                      let image = NSImage(data: data),
                      let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let attachment = ClipboardImageReader.attachment(from: cgImage) {
                result.images.append(attachment)
            }
        }
        return result
    }

    /// For the meeting page, which attaches everything as context: files and folders as they are,
    /// and an image with no file behind it saved under `AppStoragePaths.droppedImages`.
    static func loadAsContext(from providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                if let url = await loadFileURL(provider) { urls.append(url) }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
                      let data = await loadData(provider, type: .image),
                      let image = NSImage(data: data),
                      let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let attachment = ClipboardImageReader.attachment(from: cgImage) {
                let folder = AppStoragePaths.droppedImages
                let url = folder.appending(path: "Image \(Date.now.formatted(.iso8601.dateSeparator(.dash).timeSeparator(.omitted))) \(attachment.id.uuidString.prefix(4)).jpg")
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try attachment.data.write(to: url)
                    urls.append(url)
                } catch {
                    continue
                }
            }
        }
        return urls
    }

    private static func loadFileURL(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                continuation.resume(returning: url?.isFileURL == true ? url : nil)
            }
        }
    }

    private static func loadData(_ provider: NSItemProvider, type: UTType) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(for: type) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }
}

/// The dashed drop target, the same in the floating overlay and the notch's drop tray.
/// `isCompact`: a file is being dragged nearby but isn't over it yet.
struct AttachmentDropPrompt: View {
    var isCompact = false
    var cornerRadius: CGFloat = 12
    /// Nothing is recording: the drop starts a recording and attaches to it.
    var startsMeeting = false

    @State private var dashPhase: CGFloat = 0
    @State private var isBreathing = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            shape.fill(Color.accentColor.opacity(isCompact ? 0.06 : 0.14))
            shape.strokeBorder(
                Color.accentColor.opacity(isCompact ? 0.5 : 0.95),
                style: StrokeStyle(lineWidth: 1.5, dash: [6, 5], dashPhase: dashPhase)
            )
            if isCompact {
                HStack(spacing: 7) {
                    Image(systemName: "paperclip")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text("Drop here to attach")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                }
                .transition(.opacity)
            } else {
                VStack(spacing: 5) {
                    Image(systemName: "paperclip")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .scaleEffect(isBreathing ? 1.12 : 0.94)
                        .rotationEffect(.degrees(isBreathing ? -8 : 4))
                    Text("Drop to attach")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(startsMeeting
                        ? "Starts recording a meeting and attaches it."
                        : "Images go with your next question.\nFiles and folders stay with this meeting.")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                        .multilineTextAlignment(.center)
                }
                .padding(12)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .animation(AttachmentMotion.target, value: isCompact)
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) {
                dashPhase = -11
            }
            withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
                isBreathing = true
            }
        }
    }
}

/// Lights up the floating overlay while something is dragged over it.
struct AttachmentDropHighlight: View {
    let cornerRadius: CGFloat
    var startsMeeting = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.black.opacity(0.6))
            AttachmentDropPrompt(cornerRadius: cornerRadius - 4, startsMeeting: startsMeeting)
                .padding(5)
        }
        .allowsHitTesting(false)
    }
}
