import AppKit
import AVFoundation
import PixixCodec
import ScreenCaptureKit

/// How screen recordings are made, as Settings has them.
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
}

/// Records a part of one display into a video file, from the moment the screenshot overlay's Record button is
/// pressed until the menu bar icon or the screenshot shortcut stops it.
///
/// ScreenCaptureKit writes the file itself (`SCRecordingOutput`), encoding with the Mac's hardware, so the app
/// never holds frames. A scripted run never records the screen: it gets a stand-in that writes the frozen
/// picture as a video instead, which exercises everything around the capture.
@MainActor
final class ScreenRecorder {
    static let shared = ScreenRecorder()

    private(set) var isRecording = false
    private(set) var startedAt: Date?
    /// Told when recording starts and stops, so that the menu bar icon can change.
    var onChange: (() -> Void)?
    private var backend: RecordingBackend?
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
    /// `unattended`, and the frozen picture is recorded in place of the screen.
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
        if unattended {
            guard let still = shot.image.cropping(to: pixels) else { throw RecordingError.tooSmall }
            backend = StillRecorder(image: still, url: url)
        } else {
            guard let display = shot.displayID else { throw RecordingError.noDisplay }
            // ScreenCaptureKit takes the part of the display in points, from its top-left corner.
            let points = CGRect(
                x: pixels.minX / shot.scale, y: pixels.minY / shot.scale,
                width: pixels.width / shot.scale, height: pixels.height / shot.scale
            )
            backend = StreamRecorder(display: display, rect: points, pixelSize: pixels.size, url: url, options: options) { error in
                // The stream ended by itself: the display went away, or the system's own Stop was clicked.
                Task { @MainActor in ScreenRecorder.shared.stop(endedWith: error) }
            }
        }
        try await backend.start()
        self.backend = backend
        output = url
        startedAt = Date()
        isRecording = true
        onChange?()
    }

    /// Stops recording; `then` gets the finished file, or what went wrong.
    func stop(then: (@MainActor (Result<URL, Error>) -> Void)? = nil) {
        stop(endedWith: nil, then: then)
    }

    private func stop(endedWith streamError: Error?, then: (@MainActor (Result<URL, Error>) -> Void)? = nil) {
        if let then { stopHandlers.append(then) }
        guard isRecording, !isStopping, let backend, let output else { return }
        isStopping = true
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

    /// "0:12", for the menu bar.
    var elapsedText: String {
        guard let startedAt else { return "0:00" }
        let seconds = Int(Date().timeIntervalSince(startedAt))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

enum RecordingError: LocalizedError {
    case tooSmall, noDisplay, noFile

    var errorDescription: String? {
        switch self {
        case .tooSmall: "The part of the screen is too small to record."
        case .noDisplay: "The display is no longer there."
        case .noFile: "macOS wrote no file."
        }
    }
}

private protocol RecordingBackend: AnyObject, Sendable {
    func start() async throws
    func stop() async throws
}

// MARK: The screen

/// A ScreenCaptureKit stream of one display, cut to a rectangle, written to a file by the system.
private final class StreamRecorder: NSObject, RecordingBackend, SCStreamDelegate, SCStreamOutput, SCRecordingOutputDelegate, @unchecked Sendable {
    private let display: CGDirectDisplayID
    private let rect: CGRect
    private let pixelSize: CGSize
    private let url: URL
    private let options: RecordingOptions
    private let onEnd: @Sendable (Error?) -> Void
    private let queue = DispatchQueue(label: "me.fedorananin.pixix.recording")
    private var stream: SCStream?
    private let lock = NSLock()
    private var finish: CheckedContinuation<Void, Error>?
    private var isFinished = false
    private var failure: Error?

    init(display: CGDirectDisplayID, rect: CGRect, pixelSize: CGSize, url: URL, options: RecordingOptions, onEnd: @escaping @Sendable (Error?) -> Void) {
        self.display = display
        self.rect = rect
        self.pixelSize = pixelSize
        self.url = url
        self.options = options
        self.onEnd = onEnd
    }

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == self.display }) else { throw RecordingError.noDisplay }
        // Every window is recorded, Pixix's own too: a player or the editor may be what is being shown.
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = rect
        configuration.width = Int(pixelSize.width)
        configuration.height = Int(pixelSize.height)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.queueDepth = 6
        configuration.showsCursor = true
        configuration.showMouseClicks = options.showsClicks
        configuration.capturesAudio = options.recordsSound
        configuration.excludesCurrentProcessAudio = false
        configuration.captureMicrophone = options.recordsMicrophone

        let recording = SCRecordingOutputConfiguration()
        recording.outputURL = url
        recording.outputFileType = .mp4
        recording.videoCodecType = options.format == .mp4HEVC ? .hevc : .h264

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        // The frames go to the file; this output only keeps the stream fed, and drops what it is given.
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try stream.addRecordingOutput(SCRecordingOutput(configuration: recording, delegate: self))
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() async throws {
        guard let stream else { return }
        try? await stream.stopCapture()
        // The file is complete once the recording output says so; a few seconds at most.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let ready: (done: Bool, error: Error?) = lock.withLock {
                if isFinished { return (true, failure) }
                finish = continuation
                return (false, nil)
            }
            if ready.done {
                if let error = ready.error { continuation.resume(throwing: error) } else { continuation.resume() }
                return
            }
            queue.asyncAfter(deadline: .now() + 8) { [weak self] in self?.complete(nil) }
        }
        self.stream = nil
    }

    private func complete(_ error: Error?) {
        let waiting: CheckedContinuation<Void, Error>? = lock.withLock {
            guard !isFinished else { return nil }
            isFinished = true
            failure = error
            defer { finish = nil }
            return finish
        }
        guard let waiting else { return }
        if let error { waiting.resume(throwing: error) } else { waiting.resume() }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {}

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onEnd(error)
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        complete(nil)
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        complete(error)
    }
}

// MARK: The stand-in

/// For scripted runs: the frozen picture, written as a video of as many tenths of a second as the recording
/// lasted. Nothing of the screen is seen and nothing is asked of macOS.
private final class StillRecorder: RecordingBackend, @unchecked Sendable {
    private let image: CGImage
    private let url: URL
    private var startedAt = Date()

    init(image: CGImage, url: URL) {
        self.image = image
        self.url = url
    }

    func start() async throws {
        startedAt = Date()
    }

    func stop() async throws {
        let frames = max(2, Int(Date().timeIntervalSince(startedAt) * 10))
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: image.width, AVVideoHeightKey: image.height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: image.width, kCVPixelBufferHeightKey as String: image.height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? RecordingError.noFile }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw RecordingError.noFile }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { throw RecordingError.noFile }
        CVPixelBufferLockBaseAddress(buffer, [])
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? RecordingError.noFile }
    }
}
