import AVFoundation
import Foundation
import OSLog
import SwiftData

/// Long transcriptions that run in the background while the app is used: re-transcribing a
/// meeting's saved audio, and importing an audio or video file as a new meeting. The meeting's
/// page shows a job's progress and can cancel it.
@MainActor
@Observable
final class TranscriptionJobs {
    struct Job: Equatable {
        enum Kind { case retranscribe, importFile, identifySpeakers }

        let kind: Kind
        var status: String
        /// 0…1, or nil while it can't be measured.
        var progress: Double?
    }

    static let shared = TranscriptionJobs()

    private(set) var jobs: [UUID: Job] = [:]
    /// The last failure per meeting, until another job starts or it's dismissed.
    private(set) var failures: [UUID: String] = [:]
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private let logger = Logger(subsystem: "johann.Meetly", category: "TranscriptionJobs")

    private init() {}

    var isRunningAny: Bool { !jobs.isEmpty }

    func cancel(_ sessionID: UUID) {
        tasks[sessionID]?.cancel()
    }

    func dismissFailure(_ sessionID: UUID) {
        failures[sessionID] = nil
    }

    /// The engine and language a new transcription uses: Whisper when its model is installed.
    static func defaultOptions(language: String? = nil) -> FileTranscriber.Options {
        let model = AppSettings.transcriptionEngine == .whisper && WhisperModelStore.shared.isInstalled(AppSettings.whisperModel)
            ? AppSettings.whisperModel : nil
        return FileTranscriber.Options(whisperModel: model, language: language ?? AppSettings.transcriptionLanguage)
    }

    // MARK: Re-transcribe

    /// Transcribes a meeting's saved audio again with other options, replacing its transcript
    /// (hand edits included). Optionally writes a new summary from it.
    func retranscribe(
        _ session: MeetingSession,
        options: FileTranscriber.Options,
        updateSummary: Bool,
        modelContext: ModelContext
    ) {
        let sessionID = session.id
        guard jobs[sessionID] == nil else { return }
        let files = MeetingAudioLibrary.files(for: sessionID)
        guard !files.isEmpty else { return }

        failures[sessionID] = nil
        jobs[sessionID] = Job(kind: .retranscribe, status: "Loading the speech model…", progress: nil)
        tasks[sessionID] = Task {
            defer { finish(sessionID) }
            do {
                var segments: [(text: String, speaker: Speaker, spokenAt: Date, endedAt: Date)] = []
                try await transcribe(files: files.map { ($0.url, $0.source, $0.startedAt) }, options: options, sessionID: sessionID) { line, source, fileStart in
                    segments.append((
                        line.text,
                        source == .mic ? .me : .other,
                        fileStart.addingTimeInterval(line.start),
                        fileStart.addingTimeInterval(line.end)
                    ))
                }
                try Task.checkCancellation()
                replaceTranscript(of: session, with: segments, language: options.language, modelContext: modelContext)
                await identifySpeakersIfInstalled(session)
                if updateSummary {
                    await summarize(session, modelContext: modelContext)
                }
            } catch is CancellationError {
                // Stopped by the user: the old transcript is still there.
            } catch {
                logger.error("Re-transcribing failed: \(error.localizedDescription, privacy: .public)")
                failures[sessionID] = error.localizedDescription
            }
        }
    }

    // MARK: Import

    /// Makes a meeting from an audio or video file: copies its audio into the meeting's saved
    /// audio, transcribes it and summarizes it. Returns the new meeting's ID at once.
    @discardableResult
    func importFile(_ url: URL, modelContext: ModelContext, options: FileTranscriber.Options? = nil) async -> UUID? {
        let options = options ?? Self.defaultOptions()
        let asset = AVURLAsset(url: url)
        let duration = (try? await asset.load(.duration).seconds).flatMap { $0.isFinite ? $0 : nil } ?? 0
        let startedAt = await Self.recordingDate(of: asset, url: url)

        let session = MeetingSession(
            startedAt: startedAt,
            endedAt: startedAt.addingTimeInterval(duration),
            title: url.deletingPathExtension().lastPathComponent
        )
        session.isArchived = false
        session.transcriptionLanguage = options.language == AppSettings.transcriptionLanguage ? nil : options.language
        modelContext.insert(session)
        try? modelContext.save()
        let sessionID = session.id

        jobs[sessionID] = Job(kind: .importFile, status: "Copying the audio…", progress: nil)
        tasks[sessionID] = Task {
            defer { finish(sessionID) }
            do {
                let folder = MeetingAudioLibrary.folder(for: sessionID)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let copy = folder.appending(path: MeetingAudioLibrary.fileName(source: .system, runStartedAt: startedAt, fileStartedAt: startedAt))
                try await Self.exportAudio(of: asset, to: copy)
                try Task.checkCancellation()

                var segments: [(text: String, speaker: Speaker, spokenAt: Date, endedAt: Date)] = []
                try await transcribe(files: [(copy, .system, startedAt)], options: options, sessionID: sessionID) { line, _, fileStart in
                    segments.append((line.text, .other, fileStart.addingTimeInterval(line.start), fileStart.addingTimeInterval(line.end)))
                }
                try Task.checkCancellation()
                guard !segments.isEmpty else {
                    failures[sessionID] = "No speech was found in this file."
                    return
                }
                replaceTranscript(of: session, with: segments, language: options.language, modelContext: modelContext)
                await identifySpeakersIfInstalled(session)
                await summarize(session, modelContext: modelContext)
            } catch is CancellationError {
                failures[sessionID] = "Import stopped. The meeting keeps whatever was transcribed before it stopped."
            } catch {
                logger.error("Import failed: \(error.localizedDescription, privacy: .public)")
                failures[sessionID] = error.localizedDescription
            }
        }
        return sessionID
    }

    /// Audio and video types the importer offers.
    static let importableTypes = ["public.audio", "public.movie"]

    // MARK: Speakers

    /// Tells a meeting's remote speakers apart from its saved meeting audio, on this Mac.
    func identifySpeakers(_ session: MeetingSession) {
        let sessionID = session.id
        guard jobs[sessionID] == nil else { return }
        failures[sessionID] = nil
        jobs[sessionID] = Job(kind: .identifySpeakers, status: "Telling speakers apart…", progress: nil)
        tasks[sessionID] = Task {
            defer { finish(sessionID) }
            do {
                try await runIdentification(session)
            } catch is CancellationError {
            } catch {
                logger.error("Identifying speakers failed: \(error.localizedDescription, privacy: .public)")
                failures[sessionID] = error.localizedDescription
            }
        }
    }

    /// After a meeting, when the models are installed and the setting is on. Quietly skipped otherwise.
    func identifySpeakersAfterMeeting(_ session: MeetingSession) {
        guard AppSettings.identifySpeakers, SpeakerModelStore.shared.isInstalled,
              session.segments.contains(where: { $0.speaker == .other }),
              MeetingAudioLibrary.files(for: session.id).contains(where: { $0.source == .system }) else { return }
        identifySpeakers(session)
    }

    /// Part of a transcription job: a failure here doesn't fail the transcript.
    private func identifySpeakersIfInstalled(_ session: MeetingSession) async {
        guard AppSettings.identifySpeakers, SpeakerModelStore.shared.isInstalled,
              session.segments.contains(where: { $0.speaker == .other }) else { return }
        do {
            try await runIdentification(session)
        } catch {
            logger.error("Identifying speakers failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func runIdentification(_ session: MeetingSession) async throws {
        let sessionID = session.id
        update(sessionID, status: "Telling speakers apart…", progress: 0)
        let turns = try await SpeakerIdentifier.turns(sessionID: sessionID) { [weak self] fraction in
            await MainActor.run { self?.update(sessionID, status: "Telling speakers apart…", progress: fraction) }
        }
        try Task.checkCancellation()
        let count = SpeakerIdentifier.apply(turns, to: session)
        logger.info("Identified \(count) remote speakers")
    }

    // MARK: Shared

    private func transcribe(
        files: [(url: URL, source: MeetingAudioRecorder.Source, startedAt: Date)],
        options: FileTranscriber.Options,
        sessionID: UUID,
        add: (FileTranscriber.Line, MeetingAudioRecorder.Source, Date) -> Void
    ) async throws {
        var runtime: WhisperRuntime?
        if let model = options.whisperModel {
            update(sessionID, status: "Loading the speech model…", progress: nil)
            runtime = try await WhisperModelStore.shared.loadRuntime(for: model, language: options.language)
        }
        defer { if let runtime { Task { await runtime.unload() } } }

        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            let report: @Sendable (Double) async -> Void = { [weak self] fraction in
                await MainActor.run {
                    self?.update(sessionID, status: "Transcribing…", progress: (Double(index) + fraction) / Double(files.count))
                }
            }
            await report(0)
            let lines: [FileTranscriber.Line]
            if let runtime {
                lines = try await FileTranscriber.transcribe(file.url, runtime: runtime, progress: report)
            } else {
                lines = try await FileTranscriber.transcribeWithAppleSpeech(file.url, language: options.language, progress: report)
            }
            for line in lines { add(line, file.source, file.startedAt) }
        }
    }

    private func replaceTranscript(
        of session: MeetingSession,
        with segments: [(text: String, speaker: Speaker, spokenAt: Date, endedAt: Date)],
        language: String,
        modelContext: ModelContext
    ) {
        for segment in session.segments { modelContext.delete(segment) }
        session.segments.removeAll()
        for line in segments.sorted(by: { $0.spokenAt < $1.spokenAt }) {
            let segment = TranscriptSegment(text: line.text, timestamp: line.endedAt, speaker: line.speaker, session: session)
            segment.spokenAt = line.spokenAt
            modelContext.insert(segment)
            session.segments.append(segment)
        }
        session.transcriptionLanguage = language == AppSettings.transcriptionLanguage ? nil : language
        // A translation and identified speakers were of the old lines.
        session.translationLanguage = nil
        session.speakersIdentifiedAt = nil
        try? modelContext.save()
    }

    private func summarize(_ session: MeetingSession, modelContext: ModelContext) async {
        update(session.id, status: "Writing the summary…", progress: nil)
        let controller = MeetingSummaryController(session: session, modelContext: modelContext)
        await controller.generate()
        if let error = controller.errorMessage {
            failures[session.id] = "Transcribed, but the summary couldn't be written: \(error)"
        } else {
            MeetingNotifications.shared.summaryReady(for: session)
        }
    }

    private func update(_ sessionID: UUID, status: String, progress: Double?) {
        guard var job = jobs[sessionID] else { return }
        job.status = status
        job.progress = progress
        jobs[sessionID] = job
    }

    private func finish(_ sessionID: UUID) {
        jobs[sessionID] = nil
        tasks[sessionID] = nil
    }

    /// When the file was recorded, from its metadata, else its creation date, else now.
    private static func recordingDate(of asset: AVURLAsset, url: URL) async -> Date {
        if let item = try? await asset.load(.creationDate), let date = try? await item.load(.dateValue) {
            return date
        }
        if let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate {
            return created
        }
        return .now
    }

    private static func exportAudio(of asset: AVURLAsset, to destination: URL) async throws {
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw FileTranscriber.FileTranscriberError.noAudio
        }
        try? FileManager.default.removeItem(at: destination)
        try await export.export(to: destination, as: .m4a)
    }
}
