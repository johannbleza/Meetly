import SwiftData
import SwiftUI
import Translation

/// Translates a meeting's transcript on this Mac with Apple's Translation framework. The
/// translation is saved with each line (`TranscriptSegment.translatedText`), so it's done once.
/// macOS may ask to download the language pair the first time; the text itself never leaves the Mac.
@MainActor
@Observable
final class TranscriptTranslator {
    private(set) var targets: [Locale.Language] = []
    private(set) var isTranslating = false
    private(set) var translated = 0
    private(set) var total = 0
    private(set) var errorMessage: String?
    /// Set to start translating; `.translationTask` hands back a session for it.
    var configuration: TranslationSession.Configuration?
    @ObservationIgnored private var pendingTarget: Locale.Language?

    func loadTargets() async {
        guard targets.isEmpty else { return }
        let languages = await LanguageAvailability().supportedLanguages
        targets = languages
            .filter { $0.languageCode != nil }
            .sorted { Self.name(of: $0).localizedCaseInsensitiveCompare(Self.name(of: $1)) == .orderedAscending }
    }

    func translate(to target: Locale.Language) {
        errorMessage = nil
        pendingTarget = target
        if configuration?.target == target {
            configuration?.invalidate()
        } else {
            configuration = TranslationSession.Configuration(source: nil, target: target)
        }
    }

    /// Runs inside `.translationTask`. Lines already in this language are kept as they are.
    func run(_ translation: TranslationSession, session: MeetingSession) async {
        guard let target = pendingTarget else { return }
        let segments = session.segments.sorted { $0.timestamp < $1.timestamp }
        isTranslating = true
        translated = 0
        total = segments.count
        defer { isTranslating = false }

        let requests = segments.enumerated().map { index, segment in
            TranslationSession.Request(sourceText: segment.text, clientIdentifier: String(index))
        }
        do {
            for try await response in translation.translate(batch: requests) {
                guard let index = response.clientIdentifier.flatMap(Int.init), segments.indices.contains(index) else { continue }
                segments[index].translatedText = response.targetText
                translated += 1
            }
            session.translationLanguage = Self.code(of: target)
            try? session.modelContext?.save()
        } catch {
            errorMessage = "Couldn't translate: \(error.localizedDescription)"
            try? session.modelContext?.save()
        }
    }

    static func name(of language: Locale.Language) -> String {
        Locale.current.localizedString(forIdentifier: language.minimalIdentifier)
            ?? Locale.current.localizedString(forLanguageCode: language.languageCode?.identifier ?? "")
            ?? language.minimalIdentifier
    }

    static func code(of language: Locale.Language) -> String {
        language.minimalIdentifier
    }
}

extension MeetingSession {
    /// Drops a saved translation, such as after the transcript changes.
    func clearTranslation() {
        translationLanguage = nil
        for segment in segments { segment.translatedText = nil }
        try? modelContext?.save()
    }
}

/// "Translate ▾" on the Transcript tab: a target language, or show the original again.
struct TranslateMenu: View {
    let translator: TranscriptTranslator
    let session: MeetingSession
    @Binding var showsTranslation: Bool

    var body: some View {
        Menu {
            if session.translationLanguage != nil {
                Toggle("Show Translation", isOn: $showsTranslation)
                Button("Remove Translation") {
                    showsTranslation = false
                    session.clearTranslation()
                }
                Divider()
            }
            ForEach(translator.targets, id: \.maximalIdentifier) { language in
                Button(TranscriptTranslator.name(of: language)) {
                    showsTranslation = true
                    translator.translate(to: language)
                }
            }
        } label: {
            let title = translator.isTranslating ? "Translating \(translator.translated)/\(translator.total)" : label
            DetailPillLabel(title: title, systemImage: "translate", isSubtle: true, isHovered: false)
                // A menu's label is drawn once; a new title needs a new label.
                .id(title)
                // Not selectable text (the meeting page makes its text selectable): a
                // selectable label replaced as its menu closed (Remove or hide the translation)
                // left the window spinning forever in AppKit's selection tracking on the next
                // click on any text.
                .textSelection(.disabled)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .clickableCursor()
        .disabled(translator.isTranslating)
        .help("Translate the transcript on this Mac")
        .task { await translator.loadTargets() }
    }

    private var label: String {
        guard let code = session.translationLanguage, showsTranslation else { return "Translate" }
        return TranscriptTranslator.name(of: Locale.Language(identifier: code))
    }
}
