import Foundation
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
        return code.flatMap { Constants.languageCodes.contains($0) ? $0 : nil }
    }

    /// Languages Whisper knows, by name in the user's language.
    static var choices: [(code: String, name: String)] {
        Constants.languageCodes
            .map { (code: $0, name: Locale.current.localizedString(forLanguageCode: $0) ?? $0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func displayName(for setting: String) -> String {
        switch setting {
        case system, "":
            let name = Locale.current.language.languageCode.flatMap { Locale.current.localizedString(forLanguageCode: $0.identifier) }
            return "Same as this Mac" + (name.map { " (\($0))" } ?? "")
        case detect:
            return "Detect automatically"
        default:
            return Locale.current.localizedString(forLanguageCode: setting) ?? setting
        }
    }
}
