import Foundation
import Speech
import WhisperKit

/// The language meetings are transcribed in: the Mac's language (the default), "auto" (Whisper
/// works it out; Apple Speech can't, so it uses the Mac's language), or a language. Apple Speech's
/// languages are saved as locale identifiers (`en-US`), Whisper's as language codes (`tl`); each
/// engine reads the other's: a code as its closest supported locale, a locale by its language.
nonisolated enum TranscriptionLanguage {
    static let system = "system"
    static let detect = "auto"

    /// The setting's language as a locale, for Apple Speech and for pinning Whisper.
    static func locale(for setting: String) -> Locale {
        switch setting {
        case system, detect, "": .current
        default: Locale(identifier: setting)
        }
    }

    /// The setting itself, or `system` for an empty one.
    static func normalized(_ setting: String) -> String {
        setting.isEmpty ? system : setting
    }

    /// The code Whisper should decode in, or nil to let it detect the language.
    static func whisperLanguage(for setting: String) -> String? {
        guard setting != detect else { return nil }
        let code = locale(for: setting).language.languageCode?.identifier
        return code.map(whisperCode).flatMap { Constants.languageCodes.contains($0) ? $0 : nil }
    }

    /// Whisper knows Filipino by its Tagalog code, `tl`; a Mac set to Filipino reports `fil`.
    private static func whisperCode(_ code: String) -> String {
        code == "fil" ? "tl" : code
    }

    /// The languages an engine can transcribe, by name in the user's language.
    static func choices(for engine: TranscriptionEngine) async -> [(code: String, name: String)] {
        let choices: [(code: String, name: String)] = switch engine {
        case .appleSpeech:
            await SpeechTranscriber.supportedLocales
                .map { (code: $0.identifier(.bcp47), name: name(of: $0.identifier(.bcp47))) }
        case .whisper:
            Constants.languageCodes.map { (code: $0, name: name(of: $0)) }
        }
        return choices.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// A language's name in the user's language, with its region when it has one. Whisper's `tl`
    /// is listed as Filipino, the name people look for, with Tagalog after it.
    static func name(of identifier: String) -> String {
        if identifier == "tl" || identifier == "fil" {
            let filipino = Locale.current.localizedString(forLanguageCode: "fil") ?? "Filipino"
            let tagalog = Locale.current.localizedString(forLanguageCode: "tl") ?? "Tagalog"
            return filipino == tagalog ? filipino : "\(filipino) (\(tagalog))"
        }
        return Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }

    /// Whether Apple Speech has a model for the setting's language (it has none for Filipino);
    /// without one it falls back to another language.
    static func appleSpeechSupports(_ setting: String) async -> Bool {
        guard setting != detect, setting != system else { return true }
        return await SpeechTranscriber.supportedLocale(equivalentTo: locale(for: setting)) != nil
    }

    static func displayName(for setting: String) -> String {
        switch normalized(setting) {
        case system:
            let name = Locale.current.language.languageCode.map { Self.name(of: $0.identifier) }
            return "Same as this Mac" + (name.map { " (\($0))" } ?? "")
        case detect:
            return "Detect automatically"
        default:
            return name(of: setting)
        }
    }
}
