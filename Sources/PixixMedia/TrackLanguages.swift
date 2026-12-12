import Foundation

/// Which audio track and which subtitles a video starts with, by language. Empty means what the file itself
/// marks as its default. The player hands `mpvOptions` to mpv with each file it opens.
public struct TrackLanguages: Codable, Equatable, Sendable {
    /// What the subtitles are set to.
    public enum Subtitles: Codable, Equatable, Hashable, Sendable {
        /// What the file marks as its default, as mpv picks it.
        case fromFile
        /// None, whatever the file says.
        case off
        /// In this language when the file has them; otherwise what the file marks as its default.
        case language(String)
    }

    /// An ISO 639-1 code such as `ru`, or empty for the file's default track.
    public var audio: String
    public var subtitles: Subtitles
    /// Subtitles in the chosen language are shown even when the sound is already in it. Off: a film dubbed
    /// into that language plays without them, and one in another language plays with them.
    public var subtitlesWithMatchingAudio: Bool

    public init(audio: String = "", subtitles: Subtitles = .fromFile, subtitlesWithMatchingAudio: Bool = false) {
        self.audio = audio
        self.subtitles = subtitles
        self.subtitlesWithMatchingAudio = subtitlesWithMatchingAudio
    }

    /// Options for mpv's `loadfile`, which hold for that file only. mpv treats two- and three-letter codes of a
    /// language as the same, so `ru` finds a track tagged `rus`.
    public var mpvOptions: [String] {
        var options: [String] = []
        let audio = Self.code(audio)
        if !audio.isEmpty { options.append("alang=\(audio)") }
        switch subtitles {
        case .fromFile:
            break
        case .off:
            options.append("sid=no")
        case let .language(language):
            let code = Self.code(language)
            guard !code.isEmpty else { break }
            options.append("slang=\(code)")
            options.append("subs-with-matching-audio=\(subtitlesWithMatchingAudio ? "yes" : "no")")
        }
        return options
    }

    /// Only letters and a hyphen get through: the value goes into a comma-separated list of options.
    private static func code(_ value: String) -> String {
        String(value.lowercased().unicodeScalars.filter { CharacterSet.lowercaseLetters.contains($0) || $0 == "-" })
    }

    /// Languages offered in Settings, as ISO 639-1 codes: the ones films are most often dubbed or subtitled in.
    /// The user's own languages come first in Settings, so a language missing here can still be the first one.
    public static let common = [
        "en", "ru", "uk", "be", "kk", "de", "fr", "es", "it", "pt", "pl", "cs", "sk", "nl", "sv", "no", "da", "fi",
        "et", "lv", "lt", "hu", "ro", "bg", "sr", "hr", "sl", "el", "tr", "he", "ar", "fa", "hi", "th", "vi", "id",
        "ms", "zh", "ja", "ko", "ka", "hy", "az", "uz",
    ]
}
