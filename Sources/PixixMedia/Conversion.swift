import Foundation

/// What a video or a sound file is turned into, and how. Turned into arguments for the ffmpeg command the app
/// carries in Contents/Helpers.
public struct ConversionSettings: Codable, Equatable, Sendable {
    public enum Format: String, Codable, CaseIterable, Sendable, Identifiable {
        // Video
        case mp4H264, mp4HEVC, webmVP9, movProRes, gif
        /// The same streams in another box, without encoding them again: fast and lossless.
        case mp4Remux, mkvRemux
        // Sound only
        case mp3, m4aAAC, m4aALAC, flac, wav, opus
        /// The sound as it is in the file, taken out without encoding it again.
        case audioCopy

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .mp4H264: "MP4 — H.264"
            case .mp4HEVC: "MP4 — HEVC (H.265)"
            case .webmVP9: "WebM — VP9"
            case .movProRes: "MOV — ProRes 422"
            case .gif: "GIF"
            case .mp4Remux: "MP4 — without re-encoding"
            case .mkvRemux: "MKV — without re-encoding"
            case .mp3: "MP3"
            case .m4aAAC: "M4A — AAC"
            case .m4aALAC: "M4A — Apple Lossless"
            case .flac: "FLAC"
            case .wav: "WAV"
            case .opus: "Opus"
            case .audioCopy: "Sound as it is"
            }
        }

        public var producesVideo: Bool {
            switch self {
            case .mp4H264, .mp4HEVC, .webmVP9, .movProRes, .gif, .mp4Remux, .mkvRemux: true
            default: false
            }
        }

        /// Encodes nothing; streams are copied.
        public var isRemux: Bool { self == .mp4Remux || self == .mkvRemux || self == .audioCopy }

        public var isLossyAudio: Bool { self == .mp3 || self == .m4aAAC || self == .opus }

        /// The video formats take a quality and a size.
        public var takesVideoQuality: Bool { [.mp4H264, .mp4HEVC, .webmVP9].contains(self) }

        public static let video: [Format] = [.mp4H264, .mp4HEVC, .webmVP9, .movProRes, .gif, .mp4Remux, .mkvRemux]
        public static let audio: [Format] = [.mp3, .m4aAAC, .m4aALAC, .flac, .wav, .opus, .audioCopy]

        /// The file extension, which for `audioCopy` depends on what the sound is.
        public func fileExtension(audioCodec: String?) -> String {
            switch self {
            case .mp4H264, .mp4HEVC, .mp4Remux: "mp4"
            case .webmVP9: "webm"
            case .movProRes: "mov"
            case .gif: "gif"
            case .mkvRemux: "mkv"
            case .mp3: "mp3"
            case .m4aAAC, .m4aALAC: "m4a"
            case .flac: "flac"
            case .wav: "wav"
            case .opus: "opus"
            case .audioCopy: Self.container(forAudioCodec: audioCodec)
            }
        }

        /// The usual file for a sound stream of this codec, as ffmpeg names codecs.
        public static func container(forAudioCodec codec: String?) -> String {
            switch codec?.lowercased() {
            case "aac", "alac": "m4a"
            case "mp3", "mp3float": "mp3"
            case "opus": "opus"
            case "vorbis": "ogg"
            case "flac": "flac"
            case "ac3": "ac3"
            case "eac3": "eac3"
            case let pcm? where pcm.hasPrefix("pcm_"): "wav"
            default: "mka"
            }
        }
    }

    public enum Quality: String, Codable, CaseIterable, Sendable, Identifiable {
        case high, medium, small
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .high: "High"
            case .medium: "Medium"
            case .small: "Small file"
            }
        }
    }

    public var format: Format = .mp4H264
    public var quality: Quality = .high
    /// The height of the picture at most, keeping its proportions; nil keeps it as it is.
    public var maxHeight: Int?
    /// Seconds from the start of the file; nil means from the beginning or to the end.
    public var start: Double?
    public var end: Double?
    public var removesAudio = false
    /// For MP3, AAC and Opus, in kbit/s.
    public var audioBitrate = 192
    /// For GIF.
    public var gifFrameRate = 15
    public var gifWidth: Int? = 640

    public init() {}

    /// The arguments for ffmpeg that turn `input` into `output`. Progress goes to standard output as
    /// `key=value` lines (see `ConversionProgress`); errors go to standard error. The codecs are ffmpeg's names
    /// for the first video and sound streams of the input, where they matter.
    public func arguments(input: URL, output: URL, videoCodec: String? = nil, audioCodec: String? = nil) -> [String] {
        var arguments = ["-hide_banner", "-nostdin", "-y", "-v", "error", "-progress", "pipe:1", "-nostats"]
        // Input options: seeking before the input is fast, and exact when the streams are encoded again.
        if let start, start > 0 { arguments += ["-ss", Self.seconds(start)] }
        if let end { arguments += ["-to", Self.seconds(end)] }
        arguments += ["-i", input.path(percentEncoded: false)]

        switch format {
        case .gif:
            // One pass that first finds the 256 colors of the clip, then uses them, for far better colors.
            var chain = ["fps=\(gifFrameRate)"]
            if let width = gifWidth { chain.append("scale='min(\(width),iw)':-2:flags=lanczos") }
            let filter = chain.joined(separator: ",") + ",split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=sierra2_4a"
            arguments += ["-filter_complex", filter, "-an", "-loop", "0"]
        case .mp4Remux, .mkvRemux:
            arguments += ["-map", "0:v?", "-map", "0:a?"]
            // Subtitles go along into MKV, which takes any kind; MP4 takes only its own.
            if format == .mkvRemux { arguments += ["-map", "0:s?"] }
            arguments += ["-c", "copy"]
            if removesAudio { arguments += ["-an"] }
            if format == .mp4Remux {
                // QuickTime and Safari only play HEVC tagged hvc1; files from elsewhere are often hev1.
                if videoCodec?.lowercased() == "hevc" { arguments += ["-tag:v", "hvc1"] }
                arguments += ["-movflags", "+faststart"]
            }
        case .mp4H264, .mp4HEVC, .webmVP9, .movProRes:
            arguments += ["-map", "0:v:0"]
            if !removesAudio { arguments += ["-map", "0:a:0?"] }
            if let maxHeight { arguments += ["-vf", "scale=-2:'min(\(maxHeight),ih)'"] }
            arguments += videoCodecArguments
            if removesAudio {
                arguments += ["-an"]
            } else {
                arguments += format == .webmVP9 ? ["-c:a", "libopus", "-b:a", "\(audioBitrate)k"]
                    : format == .movProRes ? ["-c:a", "pcm_s16le"] : ["-c:a", "aac", "-b:a", "\(audioBitrate)k"]
            }
            if format == .mp4H264 || format == .mp4HEVC || format == .movProRes { arguments += ["-movflags", "+faststart"] }
        case .mp3, .m4aAAC, .m4aALAC, .flac, .wav, .opus, .audioCopy:
            arguments += ["-map", "0:a:0", "-vn", "-sn"]
            switch format {
            case .mp3: arguments += ["-c:a", "libmp3lame", "-b:a", "\(audioBitrate)k"]
            case .m4aAAC: arguments += ["-c:a", "aac", "-b:a", "\(audioBitrate)k"]
            case .m4aALAC: arguments += ["-c:a", "alac"]
            case .flac: arguments += ["-c:a", "flac"]
            case .wav: arguments += ["-c:a", "pcm_s16le"]
            case .opus: arguments += ["-c:a", "libopus", "-b:a", "\(min(audioBitrate, 256))k"]
            default: arguments += ["-c:a", "copy"]
            }
        }
        // Tags such as the title and the artist go along; chapters too where the box has room for them.
        arguments += ["-map_metadata", "0"]
        arguments.append(output.path(percentEncoded: false))
        return arguments
    }

    private var videoCodecArguments: [String] {
        switch format {
        case .mp4H264:
            let crf = switch quality { case .high: 18; case .medium: 23; case .small: 28 }
            return ["-c:v", "libx264", "-preset", "medium", "-crf", "\(crf)", "-pix_fmt", "yuv420p"]
        case .mp4HEVC:
            // The Mac's own encoder: fast, and with the hvc1 tag Apple's apps need.
            let value = switch quality { case .high: 70; case .medium: 55; case .small: 40 }
            return ["-c:v", "hevc_videotoolbox", "-q:v", "\(value)", "-tag:v", "hvc1", "-pix_fmt", "yuv420p"]
        case .webmVP9:
            let crf = switch quality { case .high: 28; case .medium: 34; case .small: 40 }
            return ["-c:v", "libvpx-vp9", "-crf", "\(crf)", "-b:v", "0", "-row-mt", "1", "-deadline", "good", "-cpu-used", "2"]
        case .movProRes:
            return ["-c:v", "prores_ks", "-profile:v", "2", "-pix_fmt", "yuv422p10le"]
        default:
            return []
        }
    }

    private static func seconds(_ value: Double) -> String {
        String(format: "%.3f", value)
    }

    /// How long the result will be, for the progress bar.
    public func outputDuration(sourceDuration: Double) -> Double {
        let from = max(0, start ?? 0)
        let to = min(sourceDuration, end ?? sourceDuration)
        return max(0, to - from)
    }

    /// Where the result goes: next to `input` in `folder` if given, under its own name with the new extension.
    /// A name already taken gets a number, as Finder does.
    public static func outputURL(for input: URL, extension ext: String, in folder: URL? = nil, exists: (URL) -> Bool) -> URL {
        let directory = folder ?? input.deletingLastPathComponent()
        let base = input.deletingPathExtension().lastPathComponent
        var candidate = directory.appendingPathComponent(base).appendingPathExtension(ext)
        var number = 2
        while exists(candidate) || candidate.standardizedFileURL == input.standardizedFileURL {
            candidate = directory.appendingPathComponent("\(base) \(number)").appendingPathExtension(ext)
            number += 1
        }
        return candidate
    }
}

/// Reads ffmpeg's `-progress` output.
public struct ConversionProgress: Sendable, Equatable {
    /// Seconds of the result written so far.
    public private(set) var written: Double = 0
    public private(set) var isFinished = false
    private var partial = ""

    public init() {}

    /// Takes a piece of the output, which may end in the middle of a line.
    public mutating func feed(_ text: String) {
        partial += text
        while let newline = partial.firstIndex(of: "\n") {
            let line = String(partial[..<newline]).trimmingCharacters(in: .whitespaces)
            partial.removeSubrange(...newline)
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "out_time_us", "out_time_ms":
                // Both are in microseconds; the second is misnamed in ffmpeg.
                if let micro = Double(parts[1]), micro >= 0 { written = micro / 1_000_000 }
            case "progress":
                if parts[1] == "end" { isFinished = true }
            default:
                break
            }
        }
    }

    /// From 0 to 1, given how long the result will be.
    public func fraction(of total: Double) -> Double {
        if isFinished { return 1 }
        guard total > 0 else { return 0 }
        return min(1, max(0, written / total))
    }
}
