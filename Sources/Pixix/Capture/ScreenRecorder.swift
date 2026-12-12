import AppKit
import AVFoundation
import PixixCodec
import ScreenCaptureKit
import SwiftUI

/// How screen recordings are made. The format, the clicks and what happens afterwards are set in Settings; the
/// sound is chosen in the overlay before each recording, and the choice is remembered for the next.
struct RecordingOptions: Sendable {
    enum Format: String, CaseIterable, Identifiable, Sendable {
        case mp4H264, mp4HEVC
        var id: String { rawValue }
        var title: String { self == .mp4H264 ? "MP4 — H.264" : "MP4 — HEVC" }
    }

    var format: Format = .mp4H264
    var recordsSound = false
    var recordsMicrophone = false
    var showsClicks = true

    var sources: [RecordingWriter.Source] {
        (recordsSound ? [.system] : []) + (recordsMicrophone ? [.microphone] : [])
    }
}

/// Records a part of one display into a video file, from the moment Record is pressed in the screenshot overlay
/// until the Stop button beside the recorded part, the menu bar icon or the screenshot shortcut stops it.
///
/// ScreenCaptureKit hands over the frames and the sound, and `RecordingWriter` encodes them with the Mac's
/// hardware. A scripted run never records the screen: it gets a stand-in that writes the frozen picture and
/// made-up sound through the same writer, which exercises everything but the capture itself.
@MainActor
final class ScreenRecorder {
    static let shared = ScreenRecorder()

    private(set) var isRecording = false
    private(set) var startedAt: Date?
    /// Told when recording starts and stops, so that the menu bar icon can change.
    var onChange: (() -> Void)?
    private var backend: RecordingBackend?
    private(set) var indicator: RecordingIndicator?
    private var output: URL?
    private var isStopping = false
    private var stopHandlers: [@MainActor (Result<URL, Error>) -> Void] = []

    /// A name like the one macOS gives: "Screen Recording 2026-12-12 at 20.53.04.mp4".
    static func fileName(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Screen Recording \(formatter.string(from: date)).mp4"
    }

    /// Starts recording `selection`, in image pixels of `shot`, into `folder`. A scripted run passes
    /// `unattended`, and the frozen picture is recorded in place of the screen, with nothing put on screen.
    func start(shot: ScreenShot, selection: CGRect, folder: URL, options: RecordingOptions, unattended: Bool) async throws {
        guard !isRecording else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = FileWriter.uniqueURL(near: folder.appendingPathComponent(Self.fileName()))
        // Video encoders want even sizes; the selection loses a pixel at most.
        var pixels = selection.integral
        pixels.size.width -= pixels.width.truncatingRemainder(dividingBy: 2)
        pixels.size.height -= pixels.height.truncatingRemainder(dividingBy: 2)
        guard pixels.width >= 2, pixels.height >= 2 else { throw RecordingError.tooSmall }

        let backend: RecordingBackend
        let indicator = RecordingIndicator(shot: shot, selection: pixels, shows: !unattended)
        if unattended {
            guard let still = shot.image.cropping(to: pixels) else { throw RecordingError.tooSmall }
            backend = StillRecorder(image: still, url: url, options: options)
        } else {
            guard let display = shot.displayID else { throw RecordingError.noDisplay }
            // ScreenCaptureKit takes the part of the display in points, from its top-left corner.
            let points = CGRect(
                x: pixels.minX / shot.scale, y: pixels.minY / shot.scale,
                width: pixels.width / shot.scale, height: pixels.height / shot.scale
            )
            backend = StreamRecorder(
                display: display, rect: points, pixelSize: Self.encodableSize(pixels.size, format: options.format),
                url: url, options: options, excluding: indicator.windowNumbers
            ) { error in
                // The stream ended by itself: the display went away, or the system's own Stop was clicked.
                Task { @MainActor in ScreenRecorder.shared.stop(endedWith: error) }
            }
        }
        do {
            try await backend.start()
        } catch {
            indicator.close()
            throw error
        }
        let now = Date()
        self.backend = backend
        self.indicator = indicator
        output = url
        startedAt = now
        isRecording = true
        indicator.start(from: now)
        onChange?()
    }

    /// H.264 encodes nothing wider or taller than 4096 pixels; a larger part of a 5K or 6K display is recorded
    /// a little smaller in that format, at the same proportions.
    static func encodableSize(_ size: CGSize, format: RecordingOptions.Format) -> CGSize {
        let limit: CGFloat = format == .mp4H264 ? 4096 : 8192
        let scale = min(1, limit / max(size.width, size.height))
        func even(_ value: CGFloat) -> CGFloat { max(2, (value * scale / 2).rounded(.down) * 2) }
        return CGSize(width: even(size.width), height: even(size.height))
    }

    /// Stops recording; `then` gets the finished file, or what went wrong.
    func stop(then: (@MainActor (Result<URL, Error>) -> Void)? = nil) {
        stop(endedWith: nil, then: then)
    }

    private func stop(endedWith streamError: Error?, then: (@MainActor (Result<URL, Error>) -> Void)? = nil) {
        if let then { stopHandlers.append(then) }
        guard isRecording, !isStopping, let backend, let output else { return }
        isStopping = true
        indicator?.close()
        indicator = nil
        Task {
            var result: Result<URL, Error>
            do {
                try await backend.stop()
                result = FileManager.default.fileExists(atPath: output.path) ? .success(output) : .failure(streamError ?? RecordingError.noFile)
            } catch {
                result = .failure(error)
            }
            self.backend = nil
            self.output = nil
            startedAt = nil
            isRecording = false
            isStopping = false
            onChange?()
            let handlers = stopHandlers
            stopHandlers = []
            if handlers.isEmpty { Self.finished(result) }
            for handler in handlers { handler(result) }
        }
    }

    /// What happens with a recording nobody else asked for: it is announced, and opened in the video player.
    private static func finished(_ result: Result<URL, Error>) {
        switch result {
        case let .success(url):
            CaptureOutput.announce("Saved to \(url.deletingLastPathComponent().lastPathComponent)")
            if Settings.shared.opensRecordings, !CaptureAgent.shared.isUnattended {
                (NSApp.delegate as? AppDelegate)?.open([url])
            }
        case let .failure(error):
            guard !CaptureAgent.shared.isUnattended else { return }
            let alert = NSAlert(error: error)
            alert.messageText = "The recording could not be saved"
            alert.informativeText = error.localizedDescription
            NSApp.activate()
            alert.runModal()
        }
    }

    /// "0:12", for the menu bar and beside the Stop button.
    var elapsedText: String {
        guard let startedAt else { return "0:00" }
        return Self.elapsedText(since: startedAt)
    }

    nonisolated static func elapsedText(since start: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

enum RecordingError: LocalizedError {
    case tooSmall, noDisplay, noFile, noFrames

    var errorDescription: String? {
        switch self {
        case .tooSmall: "The part of the screen is too small to record."
        case .noDisplay: "The display is no longer there."
        case .noFile: "macOS wrote no file."
        case .noFrames: "macOS sent no picture of the screen."
        }
    }
}

private protocol RecordingBackend: AnyObject, Sendable {
    func start() async throws
    func stop() async throws
}

// MARK: The file

/// Writes a recording: the picture, and the sound in a track per source. With both the Mac's sound and the
/// microphone, the first sound track is the two mixed, which is what a player plays; each source follows in a
/// track of its own, for an editor that wants them apart. The three are one group of alternatives, so a player
/// that plays every track it is given does not play the voice three times over.
///
/// Every call comes on `queue`, one after another; the times are those of the host clock, as ScreenCaptureKit
/// stamps them. The file starts at the first frame, and sound from before it is left out.
final class RecordingWriter: @unchecked Sendable {
    enum Source: Int, CaseIterable, Sendable {
        case system, microphone
    }

    let queue = DispatchQueue(label: "me.fedorananin.pixix.recording", qos: .userInitiated)
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let sources: [Source: AVAssetWriterInput]
    private let mixInput: AVAssetWriterInput?
    private let mixer: AudioMixer?
    private let isRealTime: Bool
    private var sessionStart: CMTime?
    private var lastTime = CMTime.zero
    private var failure: Error?

    init(url: URL, size: CGSize, format: RecordingOptions.Format, sources wanted: [Source], realTime: Bool) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        isRealTime = realTime
        let codec: AVVideoCodecType = format == .mp4HEVC ? .hevc : .h264
        // Screens are mostly still and sharp-edged: this keeps text crisp at a size close to what macOS makes.
        let bitsPerPixel = format == .mp4HEVC ? 0.06 : 0.1
        let bitRate = Int(min(max(size.width * size.height * 60 * bitsPerPixel, 2_000_000), 80_000_000))
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoExpectedSourceFrameRateKey: 60,
                AVVideoMaxKeyFrameIntervalDurationKey: 2,
            ],
        ])
        video.expectsMediaDataInRealTime = realTime
        writer.add(video)

        func soundTrack(channels: Int) -> AVAssetWriterInput {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: AudioMixer.sampleRate,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: channels == 1 ? 96_000 : 160_000,
            ])
            input.expectsMediaDataInRealTime = realTime
            return input
        }
        var tracks: [AVAssetWriterInput] = []
        if wanted.count > 1 {
            let mix = soundTrack(channels: 2)
            mixInput = mix
            mixer = AudioMixer(sources: wanted)
            tracks.append(mix)
        } else {
            mixInput = nil
            mixer = nil
        }
        var sources: [Source: AVAssetWriterInput] = [:]
        for source in wanted {
            let input = soundTrack(channels: source == .system ? 2 : 1)
            sources[source] = input
            tracks.append(input)
        }
        self.sources = sources
        for track in tracks { writer.add(track) }
        if tracks.count > 1 {
            let group = AVAssetWriterInputGroup(inputs: tracks, defaultInput: tracks[0])
            if writer.canAdd(group) { writer.add(group) }
        }
        guard writer.startWriting() else { throw writer.error ?? RecordingError.noFile }
    }

    func appendVideo(_ buffer: CMSampleBuffer) {
        guard failure == nil else { return }
        let time = buffer.presentationTimeStamp
        if sessionStart == nil {
            writer.startSession(atSourceTime: time)
            sessionStart = time
            mixer?.origin = time
        }
        append(buffer, to: video)
        lastTime = max(lastTime, time)
    }

    func appendAudio(_ buffer: CMSampleBuffer, from source: Source) {
        guard failure == nil, let start = sessionStart, buffer.presentationTimeStamp >= start else { return }
        if let input = sources[source] { append(buffer, to: input) }
        if let mixer, let mixInput {
            mixer.add(buffer, from: source)
            while let mixed = mixer.take(all: false) { append(mixed, to: mixInput) }
        }
        lastTime = max(lastTime, buffer.presentationTimeStamp + buffer.duration)
    }

    /// Ends the file at `end`, or at the last thing written. A picture that stood still at the end stays on screen
    /// until then.
    func finish(at end: CMTime?) async throws {
        if let mixer, let mixInput {
            while let mixed = mixer.take(all: true) { append(mixed, to: mixInput) }
        }
        guard sessionStart != nil, failure == nil else {
            writer.cancelWriting()
            throw failure ?? RecordingError.noFrames
        }
        video.markAsFinished()
        mixInput?.markAsFinished()
        sources.values.forEach { $0.markAsFinished() }
        writer.endSession(atSourceTime: max(end ?? lastTime, lastTime))
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? RecordingError.noFile }
    }

    func cancel() {
        writer.cancelWriting()
    }

    private func append(_ buffer: CMSampleBuffer, to input: AVAssetWriterInput) {
        if !input.isReadyForMoreMediaData {
            // Live, a sample the encoder has no room for is dropped rather than hold up the capture. Written
            // from a file, it waits its turn.
            guard !isRealTime else { return }
            let deadline = Date().addingTimeInterval(2)
            while !input.isReadyForMoreMediaData, Date() < deadline { usleep(1000) }
        }
        if !input.append(buffer), writer.status == .failed {
            failure = writer.error ?? RecordingError.noFile
        }
    }
}

/// Adds the Mac's sound and the microphone into one stereo track, lined up by the time each part was heard.
///
/// The two come from different clocks, at their own rates and in parts of their own sizes. Each is turned into
/// 48 kHz floats and laid on a common timeline at the sample its time stamp names; a part that follows the last
/// one within 50 ms is laid straight after it, so small wobbles in the stamps make no clicks. What both sources
/// have reached is handed on; a source that falls silent for half a second is taken to be silent.
final class AudioMixer {
    static let sampleRate = 48_000.0
    private static let maxWobble: Int64 = 2400
    private static let maxWait: Int64 = 24_000

    var origin = CMTime.zero
    private let sources: [RecordingWriter.Source]
    private var left: [Float] = []
    private var right: [Float] = []
    /// The sample of the timeline `left[0]` and `right[0]` stand for.
    private var base: Int64 = 0
    private var next: [RecordingWriter.Source: Int64] = [:]
    private var converters: [RecordingWriter.Source: AVAudioConverter] = [:]
    private var outputFormat: CMAudioFormatDescription?

    init(sources: [RecordingWriter.Source]) {
        self.sources = sources
    }

    func add(_ buffer: CMSampleBuffer, from source: RecordingWriter.Source) {
        guard let samples = Self.floats(of: buffer, converter: &converters[source]), let first = samples.first, !first.isEmpty else { return }
        var start = Int64(((buffer.presentationTimeStamp - origin).seconds * Self.sampleRate).rounded())
        if let expected = next[source], abs(start - expected) <= Self.maxWobble { start = expected }
        next[source] = start + Int64(first.count)
        // Whatever falls before what has been handed on already is too late to be heard.
        let skip = Int(max(0, base - start))
        guard skip < first.count else { return }
        let offset = Int(start - base) + skip
        let needed = offset + first.count - skip
        if left.count < needed {
            left.append(contentsOf: repeatElement(0, count: needed - left.count))
            right.append(contentsOf: repeatElement(0, count: needed - right.count))
        }
        let second = samples.count > 1 ? samples[1] : first
        for index in skip..<first.count {
            left[offset + index - skip] += first[index]
            right[offset + index - skip] += second[index]
        }
    }

    /// The mixed sound up to where every source has reached, or with `all` everything there is.
    func take(all: Bool) -> CMSampleBuffer? {
        let furthest = base + Int64(left.count)
        let reached = sources.map { next[$0] ?? base }.min() ?? base
        let upTo = all ? furthest : min(furthest, max(reached, furthest - Self.maxWait))
        let count = Int(upTo - base)
        guard count > 0 else { return nil }
        var interleaved = [Float](repeating: 0, count: count * 2)
        for index in 0..<count {
            interleaved[index * 2] = max(-1, min(1, left[index]))
            interleaved[index * 2 + 1] = max(-1, min(1, right[index]))
        }
        let time = origin + CMTime(value: base, timescale: CMTimeScale(Self.sampleRate))
        left.removeFirst(count)
        right.removeFirst(count)
        base += Int64(count)
        return Self.sampleBuffer(interleaved: interleaved, channels: 2, rate: Self.sampleRate, time: time, format: &outputFormat)
    }

    /// The samples of a buffer as 48 kHz floats, one array per channel.
    private static func floats(of buffer: CMSampleBuffer, converter: inout AVAudioConverter?) -> [[Float]]? {
        guard let description = buffer.formatDescription else { return nil }
        let inFormat = AVAudioFormat(cmAudioFormatDescription: description)
        let frames = AVAudioFrameCount(buffer.numSamples)
        guard frames > 0, let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: frames) else { return nil }
        input.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(buffer, at: 0, frameCount: Int32(frames), into: input.mutableAudioBufferList) == noErr else { return nil }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: inFormat.channelCount, interleaved: false) else { return nil }
        var output = input
        if inFormat != target {
            if converter?.inputFormat != inFormat { converter = AVAudioConverter(from: inFormat, to: target) }
            guard let converter else { return nil }
            let capacity = AVAudioFrameCount((Double(frames) * sampleRate / inFormat.sampleRate).rounded(.up)) + 64
            guard let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
            var given = false
            var error: NSError?
            converter.convert(to: converted, error: &error) { _, status in
                if given {
                    status.pointee = .noDataNow
                    return nil
                }
                given = true
                status.pointee = .haveData
                return input
            }
            if error != nil { return nil }
            output = converted
        }
        guard let channels = output.floatChannelData else { return nil }
        let count = Int(output.frameLength)
        return (0..<Int(output.format.channelCount)).map { Array(UnsafeBufferPointer(start: channels[$0], count: count)) }
    }

    /// A buffer of interleaved 32-bit float samples.
    static func sampleBuffer(interleaved: [Float], channels: Int, rate: Double, time: CMTime, format: inout CMAudioFormatDescription?) -> CMSampleBuffer? {
        if format == nil {
            var description = AudioStreamBasicDescription(
                mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
                mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0
            )
            CMAudioFormatDescriptionCreate(
                allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                extensions: nil, formatDescriptionOut: &format
            )
        }
        guard let format else { return nil }
        let bytes = interleaved.count * 4
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == noErr, let block else { return nil }
        let copied = interleaved.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
        }
        guard copied == noErr else { return nil }
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: interleaved.count / channels,
            presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &buffer
        )
        return buffer
    }
}

// MARK: The screen

/// A ScreenCaptureKit stream of one display, cut to a rectangle, with the Mac's sound and the microphone as
/// asked, handed to a `RecordingWriter`.
private final class StreamRecorder: NSObject, RecordingBackend, SCStreamDelegate, SCStreamOutput, @unchecked Sendable {
    private let display: CGDirectDisplayID
    private let rect: CGRect
    private let pixelSize: CGSize
    private let url: URL
    private let options: RecordingOptions
    private let excluded: [Int]
    private let onEnd: @Sendable (Error?) -> Void
    private var stream: SCStream?
    private var writer: RecordingWriter?

    init(
        display: CGDirectDisplayID, rect: CGRect, pixelSize: CGSize, url: URL, options: RecordingOptions,
        excluding windows: [Int], onEnd: @escaping @Sendable (Error?) -> Void
    ) {
        self.display = display
        self.rect = rect
        self.pixelSize = pixelSize
        self.url = url
        self.options = options
        excluded = windows
        self.onEnd = onEnd
    }

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == self.display }) else { throw RecordingError.noDisplay }
        // Every window is recorded, Pixix's own too, as a player or the editor may be what is being shown; only
        // the frame around the recorded part and its Stop button are left out.
        let filter = SCContentFilter(display: display, excludingWindows: content.windows.filter { excluded.contains(Int($0.windowID)) })
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = rect
        configuration.width = Int(pixelSize.width)
        configuration.height = Int(pixelSize.height)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.queueDepth = 6
        // The encoder's own format, so the frames go to it as they come.
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.showsCursor = true
        configuration.showMouseClicks = options.showsClicks
        configuration.capturesAudio = options.recordsSound
        configuration.sampleRate = Int(AudioMixer.sampleRate)
        configuration.channelCount = 2
        configuration.excludesCurrentProcessAudio = false
        configuration.captureMicrophone = options.recordsMicrophone

        let writer = try RecordingWriter(url: url, size: pixelSize, format: options.format, sources: options.sources, realTime: true)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: writer.queue)
        if options.recordsSound { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: writer.queue) }
        if options.recordsMicrophone { try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: writer.queue) }
        self.writer = writer
        do {
            try await stream.startCapture()
        } catch {
            writer.cancel()
            throw error
        }
        self.stream = stream
    }

    func stop() async throws {
        let end = CMClockGetTime(CMClockGetHostTimeClock())
        if let stream { try? await stream.stopCapture() }
        stream = nil
        guard let writer else { return }
        try await Self.finish(writer, at: end)
    }

    /// Finishes the file after whatever the stream still had under way on the writer's queue.
    static func finish(_ writer: RecordingWriter, at end: CMTime) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writer.queue.async {
                Task {
                    do {
                        try await writer.finish(at: end)
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let writer, sampleBuffer.isValid else { return }
        switch type {
        case .screen:
            // A frame that says the screen did not change carries no picture.
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let status = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: status) == .complete else { return }
            writer.appendVideo(sampleBuffer)
        case .audio:
            writer.appendAudio(sampleBuffer, from: .system)
        case .microphone:
            writer.appendAudio(sampleBuffer, from: .microphone)
        @unknown default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onEnd(error)
    }
}

// MARK: The stand-in

/// For scripted runs: the frozen picture as a video of ten frames a second for as long as the recording lasted,
/// and, in place of the Mac's sound and the microphone, a 440 Hz tone at 48 kHz in stereo and a 660 Hz tone at
/// 44.1 kHz in mono, three milliseconds late. They go through the same writer and mixer as a real recording;
/// nothing of the screen is seen and nothing is asked of macOS.
private final class StillRecorder: RecordingBackend, @unchecked Sendable {
    private let image: CGImage
    private let url: URL
    private let options: RecordingOptions
    private var startedAt = Date()

    init(image: CGImage, url: URL, options: RecordingOptions) {
        self.image = image
        self.url = url
        self.options = options
    }

    func start() async throws {
        startedAt = Date()
    }

    func stop() async throws {
        let seconds = max(0.2, Date().timeIntervalSince(startedAt))
        let size = CGSize(width: image.width, height: image.height)
        let writer = try RecordingWriter(url: url, size: size, format: options.format, sources: options.sources, realTime: false)
        guard let frame = Self.sampleBuffer(of: image) else { throw RecordingError.noFile }
        let options = options
        // As a host clock would have it: not from zero.
        let origin = CMTime(seconds: 1000, preferredTimescale: 48_000)
        let steps = Int(seconds * 10)
        writer.queue.async {
            var system = Tone(frequency: 440, rate: 48_000, channels: 2)
            var microphone = Tone(frequency: 660, rate: 44_100, channels: 1)
            for step in 0..<steps {
                let time = origin + CMTime(value: CMTimeValue(step), timescale: 10)
                if let video = try? CMSampleBuffer(copying: frame, withNewTiming: [CMSampleTimingInfo(
                    duration: CMTime(value: 1, timescale: 10), presentationTimeStamp: time, decodeTimeStamp: .invalid
                )]) {
                    writer.appendVideo(video)
                }
                if options.recordsSound, let sound = system.next(seconds: 0.1, at: time) {
                    writer.appendAudio(sound, from: .system)
                }
                if options.recordsMicrophone, let voice = microphone.next(seconds: 0.1, at: time + CMTime(value: 3, timescale: 1000)) {
                    writer.appendAudio(voice, from: .microphone)
                }
            }
        }
        try await StreamRecorder.finish(writer, at: origin + CMTime(seconds: Double(steps) / 10, preferredTimescale: 600))
    }

    /// A made-up sound for a source.
    private struct Tone {
        let frequency: Double
        let rate: Double
        let channels: Int
        var phase = 0.0
        var format: CMAudioFormatDescription?

        mutating func next(seconds: Double, at time: CMTime) -> CMSampleBuffer? {
            let count = Int(seconds * rate)
            var samples = [Float](repeating: 0, count: count * channels)
            for index in 0..<count {
                let value = Float(sin(phase) * 0.25)
                phase += 2 * .pi * frequency / rate
                for channel in 0..<channels { samples[index * channels + channel] = value }
            }
            return AudioMixer.sampleBuffer(interleaved: samples, channels: channels, rate: rate, time: time, format: &format)
        }
    }

    /// The picture as a frame for the encoder.
    private static func sampleBuffer(of image: CGImage) -> CMSampleBuffer? {
        var pixels: CVPixelBuffer?
        CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, [
            kCVPixelBufferIOSurfacePropertiesKey: [:],
        ] as CFDictionary, &pixels)
        guard let pixels else { return nil }
        CVPixelBufferLockBaseAddress(pixels, [])
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixels), width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        CVPixelBufferUnlockBaseAddress(pixels, [])
        guard let format = try? CMVideoFormatDescription(imageBuffer: pixels) else { return nil }
        return try? CMSampleBuffer(
            imageBuffer: pixels, formatDescription: format,
            sampleTiming: CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 10), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        )
    }
}

// MARK: What is being recorded

/// While the screen is being recorded: a red frame just outside the recorded part, and beside it a red dot, the
/// time and a Stop button. ScreenCaptureKit is told to leave both out, so they appear in no recording, even when
/// the whole display is the part and the button has to sit inside it.
@MainActor
final class RecordingIndicator {
    @Observable
    final class Model {
        var elapsed = "0:00"
        var isLit = true
    }

    let model = Model()
    /// Where the frame and the Stop button go, in screen points.
    let frameRect: CGRect
    let controlsRect: CGRect
    private var frameWindow: NSPanel?
    private var controlsWindow: NSPanel?
    private var timer: Timer?

    var windowNumbers: [Int] { [frameWindow, controlsWindow].compactMap { $0?.windowNumber } }

    /// `selection` is in image pixels of `shot`. With `shows` false nothing is put on screen; a scripted run
    /// still learns where everything would go.
    init(shot: ScreenShot, selection: CGRect, shows: Bool) {
        let scale = shot.scale
        let part = CGRect(
            x: shot.frame.minX + selection.minX / scale, y: shot.frame.maxY - selection.maxY / scale,
            width: selection.width / scale, height: selection.height / scale
        )
        frameRect = part.insetBy(dx: -Self.border, dy: -Self.border)
        // Wide enough for an hour and more, so the button does not move as the time grows.
        let widest = Model()
        widest.elapsed = "00:00:00"
        let size = NSHostingView(rootView: RecordingControlsView(model: widest) {}).fittingSize
        let visible = NSScreen.screens.first { $0.frame.intersects(part) }?.visibleFrame ?? shot.frame
        // Under the recorded part, else over it, else inside it at the bottom.
        let below = CGRect(x: part.midX - size.width / 2, y: frameRect.minY - 8 - size.height, width: size.width, height: size.height)
        let above = CGRect(x: below.minX, y: frameRect.maxY + 8, width: size.width, height: size.height)
        let inside = CGRect(x: below.minX, y: part.minY + 16, width: size.width, height: size.height)
        var chosen = [below, above].first { visible.contains($0) } ?? inside
        chosen.origin.x = min(max(chosen.minX, visible.minX + 8), visible.maxX - 8 - size.width)
        controlsRect = chosen.integral
        guard shows else { return }
        frameWindow = Self.panel(frame: frameRect, view: FrameView(), clickable: false)
        controlsWindow = Self.panel(
            frame: controlsRect,
            view: NSHostingView(rootView: RecordingControlsView(model: model) { ScreenRecorder.shared.stop() }),
            clickable: true
        )
    }

    fileprivate static let border: CGFloat = 3

    func start(from date: Date) {
        model.elapsed = ScreenRecorder.elapsedText(since: date)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.model.elapsed = ScreenRecorder.elapsedText(since: date)
                self.model.isLit.toggle()
            }
        }
    }

    func close() {
        timer?.invalidate()
        timer = nil
        frameWindow?.orderOut(nil)
        controlsWindow?.orderOut(nil)
        frameWindow = nil
        controlsWindow = nil
    }

    private static func panel(frame: CGRect, view: NSView, clickable: Bool) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = clickable
        panel.level = .statusBar
        panel.ignoresMouseEvents = !clickable
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.contentView = view
        panel.orderFrontRegardless()
        return panel
    }

    /// A red line around the recorded part, with a dark edge that shows it on red too.
    private final class FrameView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let line = bounds.insetBy(dx: 1.5, dy: 1.5)
            NSColor.black.withAlphaComponent(0.45).setStroke()
            let edge = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
            edge.lineWidth = 1
            edge.stroke()
            NSColor.systemRed.setStroke()
            let red = NSBezierPath(rect: line)
            red.lineWidth = 2
            red.stroke()
        }
    }
}

/// The red dot, the time and the Stop button beside a recording.
struct RecordingControlsView: View {
    @Bindable var model: RecordingIndicator.Model
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Color.red.opacity(model.isLit ? 1 : 0.35))
                .frame(width: 9, height: 9)
                .animation(.easeInOut(duration: 0.4), value: model.isLit)
            Text(verbatim: "Recording")
                .foregroundStyle(.white.opacity(0.85))
                .fixedSize()
            Text(verbatim: model.elapsed)
                .monospacedDigit()
                .foregroundStyle(.white)
                .fixedSize()
            Spacer(minLength: 0)
            Button(action: stop) {
                HStack(spacing: 5) {
                    Image(systemName: "stop.fill").font(.system(size: 9))
                    Text(verbatim: "Stop")
                }
                .fixedSize()
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Color.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop Recording")
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.leading, 12)
        .padding(.trailing, 5)
        .frame(height: 34)
        .background(Color(nsColor: NSColor(white: 0.13, alpha: 0.96)), in: RoundedRectangle(cornerRadius: 10))
        .environment(\.colorScheme, .dark)
    }
}
