import SwiftData
import SwiftUI

/// Picks the language to transcribe a meeting's saved audio again in.
struct RetranscribeSheet: View {
    let session: MeetingSession
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var language = TranscriptionLanguage.system
    @State private var languageChoices: [(code: String, name: String)] = []
    @State private var updateSummary = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Re-transcribe Meeting")
                .font(.system(size: 17, weight: .semibold))
            Text("Transcribes this meeting's saved audio again. The new transcript replaces the current one, including any lines you edited.")
                .font(.system(size: 13))
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Form {
                Picker("Language", selection: $language) {
                    Text(TranscriptionLanguage.displayName(for: TranscriptionLanguage.system)).tag(TranscriptionLanguage.system)
                    Divider()
                    ForEach(languageChoices, id: \.code) { choice in
                        Text(choice.name).tag(choice.code)
                    }
                    // A language saved by an earlier version that isn't in the list keeps its row.
                    if language != TranscriptionLanguage.system, !languageChoices.contains(where: { $0.code == language }) {
                        Text(TranscriptionLanguage.displayName(for: language)).tag(language)
                    }
                }
                Toggle("Write a new summary afterwards", isOn: $updateSummary)
            }
            .formStyle(.columns)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Re-transcribe") {
                    TranscriptionJobs.shared.retranscribe(
                        session,
                        language: language,
                        updateSummary: updateSummary,
                        modelContext: modelContext
                    )
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 440)
        .onAppear {
            language = TranscriptionLanguage.normalized(session.transcriptionLanguage ?? AppSettings.transcriptionLanguage)
            updateSummary = session.summary?.editedAt == nil
        }
        .task { languageChoices = await TranscriptionLanguage.choices() }
    }
}

/// A transcription running for this meeting (re-transcribing or importing), or how the last one failed.
struct TranscriptionJobBanner: View {
    let sessionID: UUID

    static func title(of kind: TranscriptionJobs.Job.Kind) -> String {
        switch kind {
        case .importFile: "Importing recording"
        case .retranscribe: "Re-transcribing"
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
