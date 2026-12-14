#if DEBUG
import AppKit
import AVFoundation
import Foundation
import OSLog
import SwiftData

/// Drives the real app for end-to-end tests, without a microphone, the share picker or a person.
///
/// Launch a Debug build with `-MeetlyE2E YES -MeetlyStoreRoot <scratch folder>` (the driver refuses
/// to run against the real store), then post the distributed notification `johann.Meetly.debug.e2e`
/// with a command as its object: a name, optionally followed by `:` and an argument, such as
/// `start`, `feedSystem:/tmp/speech.aiff`, `stop`. Each command logs `done <command>` (or `failed`)
/// to `<scratch folder>/e2e.log`, which tests wait on, and to the `E2E` log category.
@MainActor
final class E2EDriver {
    static let shared = E2EDriver()

    private var observer: NSObjectProtocol?
    private let logger = Logger(subsystem: "johann.Meetly", category: "E2E")
    private weak var sessionManager: SessionManager?
    /// Extra commands registered by other parts of the app (views, controllers).
    private var handlers: [String: (String) async throws -> String?] = [:]

    private init() {}

    static var isActive: Bool {
        UserDefaults.standard.bool(forKey: "MeetlyE2E") && AppStoragePaths.debugRootOverride != nil
    }

    func startIfRequested(sessionManager: SessionManager) {
        guard observer == nil, Self.isActive else { return }
        self.sessionManager = sessionManager
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("johann.Meetly.debug.e2e"),
            object: nil,
            queue: .main
        ) { notification in
            let command = notification.object as? String ?? ""
            MainActor.assumeIsolated {
                Task { await E2EDriver.shared.run(command) }
            }
        }
        log("ready root=\(AppStoragePaths.root.path)")
    }

    /// Lets a feature add its own test command. Returns an optional detail logged with `done`.
    func register(_ name: String, _ handler: @escaping (String) async throws -> String?) {
        handlers[name] = handler
    }

    func log(_ line: String) {
        logger.info("\(line, privacy: .public)")
        let url = AppStoragePaths.root.appending(path: "e2e.log")
        let data = Data((line + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    private func run(_ command: String) async {
        let name = command.split(separator: ":", maxSplits: 1).first.map(String.init) ?? command
        let argument = command.count > name.count ? String(command.dropFirst(name.count + 1)) : ""
        do {
            let detail = try await perform(name, argument)
            log("done \(command)" + (detail.map { " -> \($0)" } ?? ""))
        } catch {
            log("failed \(command): \(error.localizedDescription)")
        }
    }

    private func perform(_ name: String, _ argument: String) async throws -> String? {
        if let handler = handlers[name] {
            return try await handler(argument)
        }
        guard let sessionManager else { throw E2EError("no session manager") }
        switch name {
        case "start":
            await sessionManager.startMeeting()
            if let error = sessionManager.errorMessage { throw E2EError(error) }
            return sessionManager.currentSession?.id.uuidString
        case "stop":
            let id = sessionManager.currentSession?.id.uuidString
            await sessionManager.stopMeeting()
            return id
        case "feedSystem", "feedMic":
            let url = URL(fileURLWithPath: argument)
            let seconds = try await sessionManager.debugFeedAudio(from: url, system: name == "feedSystem")
            return String(format: "%.1fs", seconds)
        case "open":
            guard let id = UUID(uuidString: argument) else { throw E2EError("bad id") }
            sessionManager.openMeeting(id)
            return nil
        case "home":
            MainWindowController.shared.showMainWindow()
            return nil
        case "backdate":
            // backdate:<meeting id>,<days>[,import]: moves a meeting's times that many days into the
            // past; with "import", not when it was added (like an imported old recording).
            let parts = argument.split(separator: ",")
            guard parts.count >= 2, let id = UUID(uuidString: String(parts[0])), let days = Double(parts[1]),
                  let context = sessionManager.debugModelContext,
                  let session = try context.fetch(FetchDescriptor<MeetingSession>(predicate: #Predicate { $0.id == id })).first
            else { throw E2EError("backdate:<id>,<days>") }
            let shift = -days * 86_400
            session.startedAt = session.startedAt.addingTimeInterval(shift)
            session.endedAt = session.endedAt?.addingTimeInterval(shift)
            if parts.count < 3 { session.addedAt = session.addedAt?.addingTimeInterval(shift) }
            try context.save()
            return session.startedAt.formatted()
        case "archive", "pin":
            guard let id = UUID(uuidString: argument), let context = sessionManager.debugModelContext,
                  let session = try context.fetch(FetchDescriptor<MeetingSession>(predicate: #Predicate { $0.id == id })).first
            else { throw E2EError("\(name):<id>") }
            if name == "archive" { SessionActions.archive(session, context: context) } else { SessionActions.togglePin(session, context: context) }
            return nil
        case "retentionRun":
            guard let context = sessionManager.debugModelContext else { return "no store" }
            return "deleted \(MeetingRetention.apply(context: context))"
        case "whatToSay":
            // "What to say" through the real AI path; returns the answer.
            await sessionManager.helpMeNow()
            while sessionManager.isAwaitingAnswer {
                try await Task.sleep(for: .milliseconds(200))
            }
            return sessionManager.activeAnswer ?? "no answer"
        case "pause":
            await sessionManager.pauseMeeting()
            return "\(sessionManager.state)"
        case "resume":
            await sessionManager.resumeMeeting()
            return "\(sessionManager.state)"
        case "mute":
            sessionManager.setMicrophoneMuted(argument != "off")
            return nil
        case "waitJobs":
            // Waits for re-transcribing and imports to finish; returns failures, if any.
            while TranscriptionJobs.shared.isRunningAny {
                try await Task.sleep(for: .milliseconds(200))
            }
            let failures = TranscriptionJobs.shared.failures.values.joined(separator: " | ")
            return failures.isEmpty ? "ok" : failures
        case "state":
            return "\(sessionManager.state)"
        case "prompt":
            return sessionManager.detectedMeetingPrompt?.promptTitle ?? "none"
        case "notNow":
            sessionManager.dismissDetectedMeeting()
            return nil
        case "quit":
            NSApplication.shared.terminate(nil)
            return nil
        case "scrollPage":
            // scrollPage:<y>: scrolls the main window's tallest scroll view to y points from its top.
            guard let y = Double(argument) else { throw E2EError("bad y") }
            func scrollViews(in view: NSView) -> [NSScrollView] {
                (view as? NSScrollView).map { [$0] } ?? [] + view.subviews.flatMap(scrollViews(in:))
            }
            let views = NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(scrollViews(in:))
            guard let scrollView = views.max(by: {
                ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
            }) else { throw E2EError("no scroll view") }
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            return "document height \(Int(scrollView.documentView?.frame.height ?? 0))"
        case "scanScroll":
            // scanScroll:<from>,<to>,<step>: scrolls the page through the range and lists the
            // offsets where the page keeps the CPU busy once scrolling has stopped (a layout loop).
            let parts = argument.split(separator: ",").compactMap { Double($0) }
            guard parts.count == 3 else { throw E2EError("bad arguments") }
            var busy: [String] = []
            var y = parts[0]
            while y <= parts[1] {
                _ = try await perform("scrollPage", String(y))
                try await Task.sleep(for: .milliseconds(150))
                let before = Double(try await perform("cpu", "") ?? "0") ?? 0
                try await Task.sleep(for: .milliseconds(300))
                let after = Double(try await perform("cpu", "") ?? "0") ?? 0
                if after - before > 0.1 { busy.append("\(Int(y)):\(Int((after - before) / 0.3 * 100))%") }
                y += parts[2]
            }
            return busy.isEmpty ? "idle everywhere" : busy.joined(separator: " ")
        case "cpu":
            // cpu: this process's CPU time in seconds, to tell a busy loop from an idle page.
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            let seconds = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
            return String(format: "%.2f", seconds)
        default:
            throw E2EError("unknown command \(name)")
        }
    }
}

struct E2EError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Reads an audio file and hands it out in 100 ms buffers at real-time pace, from a background
/// thread, the way a capture tap does.
nonisolated enum DebugAudioFeeder {
    static func feed(_ url: URL, sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void) async throws -> TimeInterval {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let chunk = AVAudioFrameCount(format.sampleRate / 10)
        let duration = Double(file.length) / format.sampleRate
        nonisolated(unsafe) let unsafeFile = file
        return try await withCheckedThrowingContinuation { continuation in
            Thread.detachNewThread {
                let started = Date()
                var fed = 0.0
                do {
                    while unsafeFile.framePosition < unsafeFile.length {
                        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { break }
                        try unsafeFile.read(into: buffer, frameCount: chunk)
                        if buffer.frameLength == 0 { break }
                        sink(buffer)
                        fed += Double(buffer.frameLength) / format.sampleRate
                        let wait = fed - Date().timeIntervalSince(started)
                        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                    }
                    continuation.resume(returning: duration)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
#endif
