import Foundation
import Speech

/// The language meetings are transcribed in: the Mac's language (the default) or a locale
/// identifier Apple Speech supports. Values saved by earlier versions ("auto", Whisper's language
/// codes) still read: "auto" as the Mac's language, a bare code as its closest supported locale.
nonisolated enum TranscriptionLanguage {
    static let system = "system"
    /// Whisper's "detect automatically", which Apple Speech can't do.
    private static let legacyDetect = "auto"

    static func locale(for setting: String) -> Locale {
        switch setting {
        case system, legacyDetect, "": .current
        default: Locale(identifier: setting)
        }
    }

    /// The setting itself, or `system` for one that means the Mac's language.
    static func normalized(_ setting: String) -> String {
        setting == legacyDetect || setting.isEmpty ? system : setting
    }

    /// The languages Apple Speech can transcribe, by name in the user's language.
    static func choices() async -> [(code: String, name: String)] {
        await SpeechTranscriber.supportedLocales
            .map { (code: $0.identifier(.bcp47), name: name(of: $0.identifier(.bcp47))) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// A language's name in the user's language, with its region when it has one.
    static func name(of identifier: String) -> String {
        Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }

    static func displayName(for setting: String) -> String {
        switch normalized(setting) {
        case system:
            let name = Locale.current.language.languageCode.map { Self.name(of: $0.identifier) }
            return "Same as this Mac" + (name.map { " (\($0))" } ?? "")
        default:
            return name(of: setting)
        }
    }
}
