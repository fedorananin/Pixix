import AppKit
import AVKit
import CoreMedia
import CoreVideo
import IOSurface

/// Frames for the Picture in Picture window. The system floats only what an `AVSampleBufferDisplayLayer`
/// shows, so while it is on, `FrameRouter` hands each IOSurface from the player service here instead of to the
/// window's layer. A surface is wrapped, not copied: the service draws into three surfaces in turn, and a
/// wrapper made for one is used again each time it comes round.
final class PictureFrames: @unchecked Sendable {
    private let renderer: AVSampleBufferVideoRenderer
    private let lock = NSLock()
    private var wrapped: [(surface: IOSurface, buffer: CVPixelBuffer, format: CMVideoFormatDescription)] = []
    private var shown = 0
    /// The size of the frames sent so far. The floating window keeps to the size it started with and shows a
    /// frame of another size unscaled, a corner of it; a new size starts the layer afresh.
    private var lastSize: (width: Int, height: Int)?

    init(renderer: AVSampleBufferVideoRenderer) {
        self.renderer = renderer
    }

    /// How many frames went to the layer, for the scenario that checks the way there.
    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return shown
    }

    /// Called on the connection's queue, for each frame as it arrives.
    func show(_ surface: IOSurface) {
        lock.lock()
        defer { lock.unlock() }
        guard let (buffer, format) = wrap(surface) else { return }
        // The time is the clock's: each frame is shown as it comes, the way the window shows it.
        var timing = CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: buffer, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample
        ) == noErr, let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        let size = (IOSurfaceGetWidth(unsafeBitCast(surface, to: IOSurfaceRef.self)), IOSurfaceGetHeight(unsafeBitCast(surface, to: IOSurfaceRef.self)))
        if renderer.status == .failed || (lastSize.map { $0 != size } ?? false) { renderer.flush() }
        lastSize = size
        renderer.enqueue(sample)
        shown += 1
    }

    private func wrap(_ surface: IOSurface) -> (CVPixelBuffer, CMVideoFormatDescription)? {
        if let known = wrapped.first(where: { $0.surface === surface }) { return (known.buffer, known.format) }
        var unmanaged: Unmanaged<CVPixelBuffer>?
        guard CVPixelBufferCreateWithIOSurface(nil, unsafeBitCast(surface, to: IOSurfaceRef.self), nil, &unmanaged) == kCVReturnSuccess,
              let buffer = unmanaged?.takeRetainedValue()
        else { return nil }
        // The service draws sRGB, as the window's layer is told through the surface itself.
        if let sRGB = CGColorSpace(name: CGColorSpace.sRGB) {
            CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, sRGB, .shouldPropagate)
        }
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format) == noErr,
              let format
        else { return nil }
        // Surfaces of an older size are gone once the service has drawn into new ones.
        if wrapped.count >= 6 { wrapped.removeFirst(wrapped.count - 5) }
        wrapped.append((surface, buffer, format))
        return (buffer, format)
    }
}

/// What the Picture in Picture window is told about playback. Read on whatever thread the system asks from.
private final class PlaybackState: @unchecked Sendable {
    private let lock = NSLock()
    private var paused = true
    private var duration: Double = 0

    func set(paused: Bool, duration: Double) {
        lock.lock()
        self.paused = paused
        self.duration = duration
        lock.unlock()
    }

    var isPaused: Bool {
        lock.lock()
        defer { lock.unlock() }
        return paused
    }

    var range: CMTimeRange {
        lock.lock()
        defer { lock.unlock() }
        // A stream with no known length is shown as live: no bar, no skipping.
        guard duration > 0 else { return CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity) }
        return CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 600))
    }
}

/// Picture in Picture for the video player, through the system's own window, which floats over every app and
/// every space and has the system's controls. The window's video view carries `layer`; while Picture in Picture
/// is on, the frames go there and the window shows a note in their place.
///
/// The system calls the delegate methods on a thread of its choosing; they read `state` and hop to the main
/// thread for anything else.
@MainActor
final class PictureInPicture: NSObject {
    let layer = AVSampleBufferDisplayLayer()
    private let player: Int
    private var controller: AVPictureInPictureController?
    private var frames: PictureFrames?
    private nonisolated let state = PlaybackState()
    private var possibleObservation: NSKeyValueObservation?
    private var startTimeout: Timer?
    private var restoring = false
    private var anchor: (position: Double, rate: Double)?
    /// The size the floating window last said it shows the video at, for the diagnostic run.
    private(set) var renderSize: (width: Int, height: Int)?

    /// True from the moment the frames go to `layer` until they come back to the window.
    private(set) var isActive = false
    var onChange: (() -> Void)?
    var onSetPlaying: ((Bool) -> Void)?
    var onSkip: ((Double) -> Void)?
    /// The floating window's button that brings the video back to the player window.
    var onRestore: (() -> Void)?
    /// Picture in Picture could not start, with what to tell the user.
    var onFailure: ((String) -> Void)?

    static var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    init(player: Int) {
        self.player = player
        super.init()
        layer.videoGravity = .resizeAspect
        layer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
        var timebase: CMTimebase?
        if CMTimebaseCreateWithSourceClock(allocator: nil, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &timebase) == noErr {
            layer.controlTimebase = timebase
        }
    }

    // MARK: Starting and stopping

    func toggle() {
        if isActive { stop() } else { start() }
    }

    func start() {
        guard !isActive, Self.isSupported else { return }
        let controller = controller ?? makeController()
        routeFrames(true)
        if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
            return
        }
        // The system allows it once the layer has a picture, which takes a frame or two.
        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] controller, _ in
            guard controller.isPictureInPicturePossible else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.startWhenPossible() } }
        }
        startTimeout = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.failed("macOS did not let the video float this time.") }
        }
    }

    func stop() {
        guard isActive else { return }
        if controller?.isPictureInPictureActive == true {
            controller?.stopPictureInPicture()
        } else {
            finish()
        }
    }

    private func startWhenPossible() {
        guard isActive, let controller, controller.isPictureInPicturePossible, !controller.isPictureInPictureActive else { return }
        possibleObservation = nil
        startTimeout?.invalidate()
        startTimeout = nil
        controller.startPictureInPicture()
    }

    private func makeController() -> AVPictureInPictureController {
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        self.controller = controller
        return controller
    }

    /// Sends the frames to `layer` or back to the window. Starting shows the last frame at once, so that a paused
    /// video has a picture to float.
    private func routeFrames(_ on: Bool) {
        guard on != isActive else { return }
        isActive = on
        if on {
            let frames = PictureFrames(renderer: layer.sampleBufferRenderer)
            self.frames = frames
            FrameRouter.shared.setPicture(player: player, frames)
        } else {
            FrameRouter.shared.setPicture(player: player, nil)
            frames = nil
            layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        }
        onChange?()
    }

    private func failed(_ message: String) {
        guard isActive else { return }
        finish()
        onFailure?(message)
    }

    private func finish() {
        possibleObservation = nil
        startTimeout?.invalidate()
        startTimeout = nil
        routeFrames(false)
    }

    /// For the scenario that checks the way the frames take, which must not put a window on the screen:
    /// the frames go to `layer` without the system's window being asked for.
    func routeFramesWithoutWindow(_ on: Bool) {
        routeFrames(on)
    }

    var framesShown: Int { frames?.count ?? 0 }
    var isFloating: Bool { controller?.isPictureInPictureActive == true }

    /// Starts the real floating window for a diagnostic run that was allowed to put it on the screen.
    func startForDiagnostics() {
        guard Self.isSupported else { return }
        start()
    }

    /// Where `layer` is and how large, up its superlayers, for the diagnostic run.
    var layerReport: String {
        var parts = ["layer \(Self.describe(layer.frame)) videoGravity \(layer.videoGravity.rawValue)"]
        var current = layer.superlayer
        var depth = 0
        while let superlayer = current, depth < 4 {
            parts.append("in \(type(of: superlayer)) \(Self.describe(superlayer.bounds))\(superlayer.delegate.map { " of \(type(of: $0))" } ?? "")")
            current = superlayer.superlayer
            depth += 1
        }
        if let renderSize { parts.append("render size \(renderSize.width)×\(renderSize.height)") }
        return parts.joined(separator: ", ")
    }

    private static func describe(_ rect: CGRect) -> String {
        "\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))×\(Int(rect.height))"
    }
    var rendererStatus: String {
        switch layer.sampleBufferRenderer.status {
        case .rendering: "rendering"
        case .failed: "failed: \(layer.sampleBufferRenderer.error?.localizedDescription ?? "-")"
        default: "unknown"
        }
    }

    // MARK: Playback

    /// Keeps the floating window's bar and its play button in step with the player.
    func update(position: Double, duration: Double, paused: Bool, speed: Double) {
        state.set(paused: paused, duration: duration)
        guard let timebase = layer.controlTimebase else { return }
        let rate = paused ? 0 : speed
        // Positions arrive several times a second; the clock runs by itself between them and is set again only
        // when the two part, after a seek or a pause.
        let current = CMTimebaseGetTime(timebase).seconds
        if anchor == nil || anchor?.rate != rate || abs(current - position) > 0.4 {
            CMTimebaseSetRate(timebase, rate: 0)
            CMTimebaseSetTime(timebase, time: CMTime(seconds: position, preferredTimescale: 600))
            CMTimebaseSetRate(timebase, rate: rate)
            anchor = (position, rate)
            controller?.invalidatePlaybackState()
        }
    }
}

extension PictureInPicture: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onChange?() } }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: any Error
    ) {
        let message = error.localizedDescription
        DispatchQueue.main.async { MainActor.assumeIsolated { self.failed(message) } }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        nonisolated(unsafe) let completion = completionHandler
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.restoring = true
                self.onRestore?()
                completion(true)
            }
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                // Closed with its own close button rather than sent back to the window: playback stops, as in
                // QuickTime Player.
                if !self.restoring { self.onSetPlaying?(false) }
                self.restoring = false
                self.finish()
            }
        }
    }
}

extension PictureInPicture: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onSetPlaying?(playing) } }
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        state.range
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        state.isPaused
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {
        // The frames keep their size; the floating window scales them (see `PictureFrames.lastSize`).
        let width = Int(newRenderSize.width), height = Int(newRenderSize.height)
        DispatchQueue.main.async { MainActor.assumeIsolated { self.renderSize = (width, height) } }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        let seconds = skipInterval.seconds
        nonisolated(unsafe) let completion = completionHandler
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.onSkip?(seconds)
                completion()
            }
        }
    }
}
