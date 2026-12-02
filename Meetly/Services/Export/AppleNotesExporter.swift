import AppKit
import Carbon
import Foundation

/// Puts a meeting's summary in Apple Notes, through the Notes app on this Mac (Apple Events;
/// macOS asks once for permission to control Notes). Where the note goes, and whether it
/// syncs, is Notes's own account setting.
///
/// The text comes from AI output about an untrusted transcript, so it's never pasted into
/// script source: a fixed handler gets it as an Apple Event parameter.
enum AppleNotesExporter {
    enum Failure: LocalizedError {
        case script(String)

        var errorDescription: String? {
            switch self {
            case .script(let message): "Notes couldn't make the note: \(message)"
            }
        }
    }

    private static let source = """
    on makeNote(noteBody)
        tell application "Notes"
            make new note with properties {body:noteBody}
        end tell
        return "ok"
    end makeNote
    """

    @MainActor
    static func send(_ session: MeetingSession) throws {
        try run(html: html(for: session))
    }

    @MainActor
    private static func run(html: String) throws {
        guard let script = NSAppleScript(source: source) else { throw Failure.script("the script didn't compile") }
        var compileError: NSDictionary?
        guard script.compileAndReturnError(&compileError) else {
            throw Failure.script(compileError?[NSAppleScript.errorMessage] as? String ?? "the script didn't compile")
        }

        let parameters = NSAppleEventDescriptor.list()
        parameters.insert(NSAppleEventDescriptor(string: html), at: 1)
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kASAppleScriptSuite),
            eventID: AEEventID(kASSubroutineEvent),
            targetDescriptor: NSAppleEventDescriptor.currentProcess(),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(NSAppleEventDescriptor(string: "makenote"), forKeyword: AEKeyword(keyASSubroutineName))
        event.setParam(parameters, forKeyword: keyDirectObject)

        var runError: NSDictionary?
        script.executeAppleEvent(event, error: &runError)
        if let runError {
            throw Failure.script(runError[NSAppleScript.errorMessage] as? String ?? "unknown error")
        }
    }

    /// The note: title as its first line (Notes names the note from it), then the summary,
    /// action items and key points. Everything is HTML-escaped.
    @MainActor
    static func html(for session: MeetingSession) -> String {
        func esc(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "\n", with: "<br>")
        }
        var parts = ["<h1>\(esc(session.displayTitle))</h1>"]
        var metadata = [session.startedAt.formatted(date: .complete, time: .shortened)]
        if let duration = session.formattedDuration() { metadata.append(duration) }
        parts.append("<div>\(esc(metadata.joined(separator: " · ")))</div>")
        if !session.attendees.isEmpty {
            parts.append("<div>Invited: \(esc(session.attendees.joined(separator: ", ")))</div>")
        }
        if let summary = session.summary {
            if !summary.summaryText.isEmpty {
                parts.append("<h2>Summary</h2><div>\(esc(summary.summaryText))</div>")
            }
            if !summary.sortedActionItems.isEmpty {
                parts.append("<h2>Action Items</h2><ul>" + summary.sortedActionItems.map {
                    "<li>\($0.isCompleted ? "☑" : "☐") \(esc($0.textWithAssignment))</li>"
                }.joined() + "</ul>")
            }
            for (title, lines) in [("Key Points", summary.keyPoints), ("Decisions", summary.decisionList), ("Open Questions", summary.openQuestionList)] where !lines.isEmpty {
                parts.append("<h2>\(title)</h2><ul>" + lines.map { "<li>\(esc($0))</li>" }.joined() + "</ul>")
            }
        }
        return "<div>" + parts.joined() + "</div>"
    }
}
