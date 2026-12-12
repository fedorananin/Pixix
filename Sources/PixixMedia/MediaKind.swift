import Foundation

/// What a file is to Pixix: something for the picture viewer, the video player or the audio player.
///
/// Told by the file extension. Pictures are claimed by the viewer before this is asked, so a GIF or an animated
/// WebP stays a picture; the lists here are what mpv plays and macOS is not asked about.
public enum MediaKind: String, Sendable, CaseIterable {
    case video
    case audio

    public static let videoExtensions: Set<String> = [
        "mp4", "m4v", "mov", "qt", "mkv", "webm", "avi", "divx", "wmv", "asf", "flv", "f4v", "mpg", "mpeg",
        "mpe", "m1v", "m2v", "mp2v", "ts", "m2ts", "mts", "m2t", "tp", "trp", "vob", "ogv", "ogm", "3gp", "3g2",
        "rm", "rmvb", "mxf", "dv", "nut", "y4m", "h264", "264", "h265", "265", "hevc", "ivf", "evo", "dav",
    ]

    public static let audioExtensions: Set<String> = [
        "mp3", "mp2", "m4a", "m4b", "aac", "adts", "flac", "wav", "wave", "aif", "aiff", "aifc", "caf", "ogg",
        "oga", "opus", "wma", "ape", "wv", "mka", "weba", "ac3", "eac3", "ec3", "dts", "dtshd", "mlp", "thd",
        "tta", "tak", "mpc", "amr", "awb", "au", "snd", "alac", "w64", "rf64", "dsf", "dff", "voc", "gsm", "ra",
    ]

    /// The kind of file this is, or nil for anything the players do not take.
    public init?(url: URL) {
        let ext = url.pathExtension.lowercased()
        if Self.videoExtensions.contains(ext) {
            self = .video
        } else if Self.audioExtensions.contains(ext) {
            self = .audio
        } else {
            return nil
        }
    }

    public var extensions: Set<String> {
        switch self {
        case .video: Self.videoExtensions
        case .audio: Self.audioExtensions
        }
    }

    public func matches(_ url: URL) -> Bool { MediaKind(url: url) == self }
}

/// FFmpeg's name for an audio codec, as a person would say it: `pcm_s24le` is "PCM 24-bit", `flac` is "FLAC".
public func audioCodecName(_ codec: String) -> String {
    guard codec.hasPrefix("pcm_") else { return codec.uppercased() }
    let sample = codec.dropFirst(4)
    let bits = sample.drop { !$0.isNumber }.prefix { $0.isNumber }
    guard !bits.isEmpty else { return "PCM" }
    return sample.first == "f" ? "PCM \(bits)-bit float" : "PCM \(bits)-bit"
}

/// Times as players write them: 0:07, 3:25, 1:02:03.
public enum MediaTime {
    public static func format(_ seconds: Double, showingHoursFor total: Double? = nil) -> String {
        guard seconds.isFinite else { return "0:00" }
        let whole = max(0, Int(seconds.rounded(.down)))
        let hours = whole / 3600, minutes = whole / 60 % 60, rest = whole % 60
        if hours > 0 || (total ?? 0) >= 3600 {
            return String(format: "%d:%02d:%02d", hours, minutes, rest)
        }
        return String(format: "%d:%02d", minutes, rest)
    }

    /// Reads 90, 1:30, 1:02:03 or 1:30.5 as seconds.
    public static func parse(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0.0
        for (index, part) in parts.enumerated() {
            guard let value = Double(part), value >= 0 else { return nil }
            // Minutes and seconds after the first field cannot reach 60.
            if index > 0, value >= 60 { return nil }
            total = total * 60 + value
        }
        return total
    }
}
