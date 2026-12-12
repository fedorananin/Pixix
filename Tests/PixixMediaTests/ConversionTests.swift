import Foundation
import Testing
@testable import PixixMedia

@Suite struct ConversionSettingsTests {
    let input = URL(filePath: "/Movies/clip.mkv")
    let output = URL(filePath: "/Movies/clip.mp4")

    private func arguments(_ format: ConversionSettings.Format, video: String? = "h264", audio: String? = "aac",
                           change: (inout ConversionSettings) -> Void = { _ in }) -> [String] {
        var settings = ConversionSettings()
        settings.format = format
        change(&settings)
        return settings.arguments(input: input, output: output, videoCodec: video, audioCodec: audio)
    }

    /// The value that follows `option`, or nil when the option is not there.
    private func value(_ option: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: option), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    @Test func inputAndOutputComeWhereFFmpegWantsThem() {
        let args = arguments(.mp4H264)
        #expect(value("-i", in: args) == "/Movies/clip.mkv")
        #expect(args.last == "/Movies/clip.mp4")
        #expect(value("-progress", in: args) == "pipe:1")
        #expect(args.contains("-nostdin"))
    }

    @Test func aTrimSeeksBeforeTheInput() {
        let args = arguments(.mp4H264) { $0.start = 61.5; $0.end = 90 }
        let input = args.firstIndex(of: "-i")!
        #expect(value("-ss", in: args) == "61.500")
        #expect(value("-to", in: args) == "90.000")
        #expect(args.firstIndex(of: "-ss")! < input)
        #expect(args.firstIndex(of: "-to")! < input)
        #expect(!arguments(.mp4H264).contains("-ss"))
    }

    @Test func qualityAndSizeReachTheEncoder() {
        #expect(value("-crf", in: arguments(.mp4H264) { $0.quality = .high }) == "18")
        #expect(value("-crf", in: arguments(.mp4H264) { $0.quality = .small }) == "28")
        #expect(value("-c:v", in: arguments(.mp4HEVC)) == "hevc_videotoolbox")
        #expect(value("-tag:v", in: arguments(.mp4HEVC)) == "hvc1")
        #expect(value("-vf", in: arguments(.mp4H264) { $0.maxHeight = 720 }) == "scale=-2:'min(720,ih)'")
        #expect(!arguments(.mp4H264).contains("-vf"))
    }

    @Test func soundCanBeLeftOut() {
        let args = arguments(.mp4H264) { $0.removesAudio = true }
        #expect(args.contains("-an"))
        #expect(!args.contains("0:a:0?"))
        #expect(value("-c:a", in: arguments(.mp4H264)) == "aac")
        #expect(value("-c:a", in: arguments(.webmVP9)) == "libopus")
    }

    @Test func remuxCopiesAndTagsOnlyHEVC() {
        let hevc = arguments(.mp4Remux, video: "hevc")
        #expect(value("-c", in: hevc) == "copy")
        #expect(value("-tag:v", in: hevc) == "hvc1")
        // An H.264 stream cannot be tagged hvc1; ffmpeg refuses to write the file.
        #expect(!arguments(.mp4Remux, video: "h264").contains("-tag:v"))
        #expect(!arguments(.mp4Remux, video: nil).contains("-tag:v"))
        // MKV takes subtitles of any kind along.
        #expect(arguments(.mkvRemux).contains("0:s?"))
        #expect(!arguments(.mp4Remux).contains("0:s?"))
    }

    @Test func soundOnlyFormatsDropThePicture() {
        for format in ConversionSettings.Format.audio {
            let args = arguments(format)
            #expect(args.contains("-vn"), "\(format)")
            #expect(value("-map", in: args) == "0:a:0", "\(format)")
        }
        #expect(value("-c:a", in: arguments(.audioCopy)) == "copy")
        #expect(value("-b:a", in: arguments(.opus) { $0.audioBitrate = 320 }) == "256k")
        #expect(value("-b:a", in: arguments(.mp3) { $0.audioBitrate = 320 }) == "320k")
    }

    @Test func gifFindsItsOwnPalette() {
        let args = arguments(.gif) { $0.gifWidth = 480; $0.gifFrameRate = 12 }
        let filter = value("-filter_complex", in: args) ?? ""
        #expect(filter.hasPrefix("fps=12,scale='min(480,iw)'"))
        #expect(filter.contains("palettegen") && filter.contains("paletteuse"))
        #expect(args.contains("-an"))
        #expect(!(value("-filter_complex", in: arguments(.gif) { $0.gifWidth = nil }) ?? "").contains("scale"))
    }

    @Test func soundTakenOutKeepsItsOwnKindOfFile() {
        let copy = ConversionSettings.Format.audioCopy
        #expect(copy.fileExtension(audioCodec: "aac") == "m4a")
        #expect(copy.fileExtension(audioCodec: "mp3float") == "mp3")
        #expect(copy.fileExtension(audioCodec: "opus") == "opus")
        #expect(copy.fileExtension(audioCodec: "pcm_s24le") == "wav")
        #expect(copy.fileExtension(audioCodec: "dts") == "mka")
        #expect(copy.fileExtension(audioCodec: nil) == "mka")
        #expect(ConversionSettings.Format.mp4HEVC.fileExtension(audioCodec: nil) == "mp4")
    }

    @Test func theResultIsNumberedLikeFinderDoes() {
        let source = URL(filePath: "/Music/song.flac")
        let taken: Set<String> = ["/Music/song.mp3", "/Music/song 2.mp3"]
        let url = ConversionSettings.outputURL(for: source, extension: "mp3") { taken.contains($0.path) }
        #expect(url.path == "/Music/song 3.mp3")
        // The same format as the source never overwrites it.
        let same = ConversionSettings.outputURL(for: source, extension: "flac") { _ in false }
        #expect(same.path == "/Music/song 2.flac")
    }

    @Test func outputDurationFollowsTheTrim() {
        var settings = ConversionSettings()
        #expect(settings.outputDuration(sourceDuration: 100) == 100)
        settings.start = 10
        settings.end = 40
        #expect(settings.outputDuration(sourceDuration: 100) == 30)
        settings.end = 500
        #expect(settings.outputDuration(sourceDuration: 100) == 90)
    }

    @Test func settingsSurviveBeingSaved() throws {
        var settings = ConversionSettings()
        settings.format = .opus
        settings.audioBitrate = 128
        settings.maxHeight = 1080
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(ConversionSettings.self, from: data) == settings)
    }
}

@Suite struct ConversionProgressTests {
    @Test func readsTimeAcrossPieces() {
        var progress = ConversionProgress()
        progress.feed("frame=10\nout_time_us=1500")
        // The line is not finished yet.
        #expect(progress.written == 0)
        progress.feed("000\nprogress=continue\n")
        #expect(progress.written == 1.5)
        #expect(progress.fraction(of: 3) == 0.5)
        #expect(!progress.isFinished)
        progress.feed("out_time_us=N/A\nprogress=end\n")
        #expect(progress.written == 1.5)
        #expect(progress.isFinished)
        #expect(progress.fraction(of: 3) == 1)
    }

    @Test func aFractionStaysInBounds() {
        var progress = ConversionProgress()
        progress.feed("out_time_us=-5000\n")
        #expect(progress.fraction(of: 10) == 0)
        progress.feed("out_time_us=20000000\n")
        #expect(progress.fraction(of: 10) == 1)
        #expect(ConversionProgress().fraction(of: 0) == 0)
    }
}
