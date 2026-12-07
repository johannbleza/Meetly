import Foundation
import Speech
import WhisperKit

/// The language meetings are transcribed in: the Mac's language (the default), "detect" (Whisper
/// works it out; Apple Speech can't, so it uses the Mac's language), or a language code.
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

    /// Languages Whisper knows, by name in the user's language.
    static var choices: [(code: String, name: String)] {
        Constants.languageCodes
            .map { (code: $0, name: name(of: $0)) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// A language's name in the user's language. Whisper's `tl` is listed as Filipino, the name
    /// people look for, with Tagalog after it.
    static func name(of code: String) -> String {
        if code == "tl" || code == "fil" {
            let filipino = Locale.current.localizedString(forLanguageCode: "fil") ?? "Filipino"
            let tagalog = Locale.current.localizedString(forLanguageCode: "tl") ?? "Tagalog"
            return filipino == tagalog ? filipino : "\(filipino) (\(tagalog))"
        }
        return Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    /// Whether Apple Speech has a model for the setting's language (it has none for Filipino);
    /// without one it falls back to another language.
    static func appleSpeechSupports(_ setting: String) async -> Bool {
        guard setting != detect else { return true }
        return await SpeechTranscriber.supportedLocale(equivalentTo: locale(for: setting)) != nil
    }

    static func displayName(for setting: String) -> String {
        switch setting {
        case system, "":
            let name = Locale.current.language.languageCode.map { Self.name(of: $0.identifier) }
            return "Same as this Mac" + (name.map { " (\($0))" } ?? "")
        case detect:
            return "Detect automatically"
        default:
            return name(of: setting)
        }
    }
}
