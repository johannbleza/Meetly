import SwiftData
import SwiftUI

/// Picks the engine and language to transcribe a meeting's saved audio again with.
struct RetranscribeSheet: View {
    let session: MeetingSession
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    /// The Whisper model's raw value, or "apple" for Apple Speech.
    @State private var engine = ""
    @State private var language = TranscriptionLanguage.system
    @State private var languageChoices: [(code: String, name: String)] = []
    @State private var updateSummary = true
    /// False while Apple Speech is picked for a language it has no model for (such as Filipino).
    @State private var appleSpeechHasLanguage = true

    private static let appleSpeech = "apple"

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Re-transcribe Meeting")
                .font(.system(size: 17, weight: .semibold))
            Text("Transcribes this meeting's saved audio again. The new transcript replaces the current one, including any lines you edited.")
                .font(.system(size: 13))
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Form {
                Picker("Speech model", selection: $engine) {
                    ForEach(installedModels) { model in
                        Text("Whisper \(model.label)").tag(model.rawValue)
                    }
                    Text("Apple Speech").tag(Self.appleSpeech)
                }
                Picker("Language", selection: $language) {
                    Text(TranscriptionLanguage.displayName(for: TranscriptionLanguage.system)).tag(TranscriptionLanguage.system)
                    if engine != Self.appleSpeech {
                        Text(TranscriptionLanguage.displayName(for: TranscriptionLanguage.detect)).tag(TranscriptionLanguage.detect)
                    }
                    Divider()
                    ForEach(languageChoices, id: \.code) { choice in
                        Text(choice.name).tag(choice.code)
                    }
                    // A language from the other engine's list, or an earlier version, keeps its row.
                    if language != TranscriptionLanguage.system, language != TranscriptionLanguage.detect,
                       !languageChoices.contains(where: { $0.code == language }) {
                        Text(TranscriptionLanguage.displayName(for: language)).tag(language)
                    }
                }
                Toggle("Write a new summary afterwards", isOn: $updateSummary)
            }
            .formStyle(.columns)
            .task(id: engine) {
                languageChoices = await TranscriptionLanguage.choices(for: engine == Self.appleSpeech ? .appleSpeech : .whisper)
            }
            .task(id: "\(engine)|\(language)") {
                if engine == Self.appleSpeech {
                    appleSpeechHasLanguage = await TranscriptionLanguage.appleSpeechSupports(language)
                } else {
                    appleSpeechHasLanguage = true
                }
            }
            .onChange(of: language) { _, newLanguage in
                // Picking a language Apple Speech lacks moves to Whisper, when a model is installed.
                guard engine == Self.appleSpeech, let model = installedModels.last else { return }
                Task {
                    if await !TranscriptionLanguage.appleSpeechSupports(newLanguage), language == newLanguage {
                        engine = model.rawValue
                    }
                }
            }

            if !appleSpeechHasLanguage {
                Text(installedModels.isEmpty
                    ? "Apple Speech can't transcribe \(TranscriptionLanguage.displayName(for: language)). Download a Whisper model in Settings ▸ Recording to transcribe it."
                    : "Apple Speech can't transcribe \(TranscriptionLanguage.displayName(for: language)). Choose a Whisper model.")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if installedModels.isEmpty {
                Text("Download a Whisper model in Settings ▸ Recording for the most accurate results.")
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.textSecondary)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Re-transcribe") {
                    TranscriptionJobs.shared.retranscribe(
                        session,
                        options: FileTranscriber.Options(
                            whisperModel: WhisperModel(rawValue: engine),
                            language: engine == Self.appleSpeech && language == TranscriptionLanguage.detect ? TranscriptionLanguage.system : language
                        ),
                        updateSummary: updateSummary,
                        modelContext: modelContext
                    )
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!appleSpeechHasLanguage)
            }
        }
        .padding(22)
        .frame(width: 440)
        .onAppear {
            let options = TranscriptionJobs.defaultOptions(language: session.transcriptionLanguage)
            engine = options.whisperModel?.rawValue ?? installedModels.last?.rawValue ?? Self.appleSpeech
            language = TranscriptionLanguage.normalized(options.language)
            updateSummary = session.summary?.editedAt == nil
        }
    }

    private var installedModels: [WhisperModel] {
        WhisperModel.allCases.filter { WhisperModelStore.shared.isInstalled($0) }
    }
}

/// A transcription running for this meeting (re-transcribing or importing), or how the last one failed.
struct TranscriptionJobBanner: View {
    let sessionID: UUID

    static func title(of kind: TranscriptionJobs.Job.Kind) -> String {
        switch kind {
        case .importFile: "Importing recording"
        case .retranscribe: "Re-transcribing"
        case .identifySpeakers: "Identifying speakers"
        }
    }

    var body: some View {
        let jobs = TranscriptionJobs.shared
        if let job = jobs.jobs[sessionID] {
            HStack(spacing: 12) {
                if let progress = job.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.title(of: job.kind))
                        .font(.system(size: 13, weight: .semibold))
                    Text(job.status + (job.progress.map { " \(Int(($0 * 100).rounded()))%" } ?? ""))
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(AppTheme.textSecondary)
                }
                Spacer()
                DetailPillButton(title: "Stop", systemImage: "stop.fill", isSubtle: true) {
                    jobs.cancel(sessionID)
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AppTheme.bgSidebar))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AppTheme.border, lineWidth: 1))
            .padding(.bottom, 20)
        } else if let failure = jobs.failures[sessionID] {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(AppTheme.danger)
                Text(failure)
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button {
                    jobs.dismissFailure(sessionID)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .clickableCursor()
                .accessibilityLabel("Dismiss")
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AppTheme.bgSidebar))
            .padding(.bottom, 20)
        }
    }
}
