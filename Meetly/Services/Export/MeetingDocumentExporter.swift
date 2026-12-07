import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Exports a meeting as Markdown, PDF or a Word document, all made on this Mac: the PDF is
/// printed by AppKit's text system and the .docx written by its Office Open XML writer.
enum MeetingDocumentExporter {
    enum Format: String, CaseIterable, Identifiable {
        case markdown, pdf, word

        var id: String { rawValue }

        var menuTitle: String {
            switch self {
            case .markdown: "Markdown…"
            case .pdf: "PDF…"
            case .word: "Word Document…"
            }
        }

        var fileExtension: String {
            switch self {
            case .markdown: "md"
            case .pdf: "pdf"
            case .word: "docx"
            }
        }

        var contentType: UTType {
            UTType(filenameExtension: fileExtension) ?? .data
        }
    }

    /// Asks where to save, then writes it.
    @MainActor
    static func export(_ session: MeetingSession, as format: Format) {
        let panel = NSSavePanel()
        panel.title = "Export Meeting"
        panel.nameFieldStringValue = MeetingMarkdownExporter.suggestedFilename(for: session, extension: format.fileExtension)
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try write(session, as: format, to: url)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Export Failed"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.runModal()
        }
    }

    @MainActor
    static func write(_ session: MeetingSession, as format: Format, to url: URL) throws {
        switch format {
        case .markdown:
            try MeetingMarkdownExporter.markdown(for: session).write(to: url, atomically: true, encoding: .utf8)
        case .word:
            let document = attributedDocument(for: session)
            let data = try document.data(
                from: NSRange(location: 0, length: document.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML, .title: session.displayTitle]
            )
            try data.write(to: url, options: .atomic)
        case .pdf:
            try writePDF(attributedDocument(for: session), title: session.displayTitle, to: url)
        }
    }

    /// Paginated US Letter / A4 (the Mac's default paper) with 0.75" margins.
    @MainActor
    private static func writePDF(_ document: NSAttributedString, title: String, to url: URL) throws {
        let info = NSPrintInfo(dictionary: [:])
        info.topMargin = 54
        info.bottomMargin = 54
        info.leftMargin = 54
        info.rightMargin = 54
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url

        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 1))
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.backgroundColor = .white
        textView.textStorage?.setAttributedString(document)
        textView.isVerticallyResizable = true
        textView.sizeToFit()

        let operation = NSPrintOperation(view: textView, printInfo: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        operation.jobTitle = title
        try? FileManager.default.removeItem(at: url)
        guard operation.run(), FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    // MARK: The document

    /// Title, date, attendees, summary, action items, key points and the transcript, styled for
    /// paper (black on white, whatever the app's theme).
    @MainActor
    static func attributedDocument(for session: MeetingSession) -> NSAttributedString {
        let document = NSMutableAttributedString()
        let ink = NSColor.black
        let muted = NSColor(white: 0.4, alpha: 1)

        func paragraph(spacingBefore: CGFloat = 0, after: CGFloat = 6, indent: CGFloat = 0) -> NSParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacingBefore = spacingBefore
            style.paragraphSpacing = after
            style.lineSpacing = 2
            style.headIndent = indent
            style.firstLineHeadIndent = indent == 0 ? 0 : indent - 14
            if indent > 0 { style.tabStops = [NSTextTab(textAlignment: .left, location: indent)] }
            return style
        }
        func add(_ text: String, font: NSFont, color: NSColor = ink, style: NSParagraphStyle) {
            document.append(NSAttributedString(string: text + "\n", attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style]))
        }
        func heading(_ text: String) {
            add(text, font: .systemFont(ofSize: 15, weight: .semibold), style: paragraph(spacingBefore: 14, after: 6))
        }
        let body = NSFont.systemFont(ofSize: 11)

        add(session.displayTitle, font: .systemFont(ofSize: 22, weight: .bold), style: paragraph(after: 4))
        var metadata = [session.startedAt.formatted(date: .complete, time: .shortened)]
        if let duration = session.formattedDuration() { metadata.append(duration) }
        add(metadata.joined(separator: " · "), font: body, color: muted, style: paragraph(after: 2))
        if !session.attendees.isEmpty {
            add("Invited: " + session.attendees.joined(separator: ", "), font: body, color: muted, style: paragraph(after: 2))
        }
        if !session.tagList.isEmpty {
            add("Tags: " + session.tagList.map { "#" + $0 }.joined(separator: " "), font: body, color: muted, style: paragraph(after: 2))
        }

        if let summary = session.summary {
            if !summary.summaryText.isEmpty {
                heading("Summary")
                add(summary.summaryText, font: body, style: paragraph())
            }
            if !summary.sortedActionItems.isEmpty {
                heading("Action Items")
                for item in summary.sortedActionItems {
                    add("\(item.isCompleted ? "☑" : "☐")\t\(item.textWithAssignment)", font: body, style: paragraph(after: 3, indent: 18))
                }
            }
            for (title, lines) in [("Key Points", summary.keyPoints), ("Decisions", summary.decisionList), ("Open Questions", summary.openQuestionList)] where !lines.isEmpty {
                heading(title)
                for line in lines {
                    add("•\t\(line)", font: body, style: paragraph(after: 3, indent: 18))
                }
            }
        }

        if !session.bookmarks.isEmpty {
            heading("Bookmarks")
            for bookmark in session.bookmarks {
                add("•\t\(session.bookmarkLine(bookmark))", font: body, style: paragraph(after: 3, indent: 18))
            }
        }

        let segments = session.segments.sorted { $0.timestamp < $1.timestamp }
        if !segments.isEmpty {
            heading("Transcript")
            for segment in segments {
                let line = NSMutableAttributedString(
                    string: session.speakerName(of: segment),
                    attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: ink]
                )
                line.append(NSAttributedString(
                    string: "  " + MeetingMarkdownExporter.elapsedTimestamp(segment.startTime, since: session.startedAt) + "\n",
                    attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: muted]
                ))
                line.addAttribute(.paragraphStyle, value: paragraph(spacingBefore: 4, after: 1), range: NSRange(location: 0, length: line.length))
                document.append(line)
                add(segment.text, font: body, style: paragraph(after: 4))
            }
        }
        return document
    }
}

/// The Export submenu's items, the same in the meeting page's menu and a list row's.
struct ExportMenuItems: View {
    let session: MeetingSession

    var body: some View {
        ForEach(MeetingDocumentExporter.Format.allCases) { format in
            Button(format.menuTitle) { MeetingDocumentExporter.export(session, as: format) }
        }
        if MeetingAudioExporter.hasAudio(session) {
            Divider()
            Button("Audio…") { MeetingAudioExporter.export(session) }
        }
    }
}

/// Sending a meeting to Notes or Reminders from its menu, with the outcome in an alert.
@MainActor
enum MeetingSendActions {
    static func sendToNotes(_ session: MeetingSession) {
        do {
            try AppleNotesExporter.send(session)
            inform("Added to Notes", "\u{201C}\(session.displayTitle)\u{201D} is a new note in Notes.")
        } catch {
            inform("Couldn't Add to Notes", error.localizedDescription, style: .warning)
        }
    }

    static func sendToReminders(_ session: MeetingSession) {
        Task {
            do {
                let count = try await RemindersExporter.send(session)
                inform("Added to Reminders", "\(count) action item\(count == 1 ? "" : "s") added to the \u{201C}\(RemindersExporter.listName)\u{201D} list.")
            } catch {
                inform("Couldn't Add to Reminders", error.localizedDescription, style: .warning)
            }
        }
    }

    private static func inform(_ title: String, _ message: String, style: NSAlert.Style = .informational) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = style
        alert.runModal()
    }
}
