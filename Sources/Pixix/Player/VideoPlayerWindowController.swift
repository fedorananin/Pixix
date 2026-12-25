import AppKit
import PixixMedia
import SwiftUI

/// The surface a video is shown on. The frames arrive as IOSurfaces from the player service and become the
/// contents of `frameLayer`, which Core Animation scales to the view.
final class VideoView: NSView {
    let frameLayer = CALayer()
    /// The size the video wants, to draw it at the right number of pixels.
    var videoSize: CGSize? { didSet { if videoSize != oldValue { needsLayout = true } } }
    var onPixelSize: ((Int, Int) -> Void)?
    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onScroll: ((NSEvent) -> Void)?
    /// The menu of a right click or a Control-click.
    var onMenu: (() -> NSMenu?)?
    private var resizeTimer: Timer?
    private var clickTimer: Timer?
    private var mouseDownEvent: NSEvent?
    private var dragged = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        frameLayer.contentsGravity = .resizeAspect
        frameLayer.minificationFilter = .trilinear
        frameLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(frameLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frameLayer.frame = bounds
        CATransaction.commit()
        scheduleResize()
    }

    /// Tells the service the view's size again, after something else decided it for a while.
    func resendPixelSize() { sendPixelSize() }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        frameLayer.contentsScale = window?.backingScaleFactor ?? 2
        scheduleResize()
    }

    /// The service draws at the size the video takes up on screen, in pixels: sharp subtitles, no wasted work.
    /// During a live resize the old frames are stretched and the new size follows when the hand pauses.
    private func scheduleResize() {
        resizeTimer?.invalidate()
        let delay = inLiveResize ? 0.15 : 0
        resizeTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendPixelSize() }
        }
    }

    private func sendPixelSize() {
        let scale = window?.backingScaleFactor ?? 2
        var size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        if let video = videoSize, video.width > 0, video.height > 0 {
            let fit = min(size.width / video.width, size.height / video.height)
            size = CGSize(width: video.width * fit, height: video.height * fit)
        }
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        guard width >= 16, height >= 16 else { return }
        onPixelSize?(width, height)
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        scheduleResize()
    }

    // MARK: Mouse

    /// A click pauses, as in Media Player Classic; a double click is full screen. The click waits for the
    /// double-click interval to tell the two apart. Dragging moves the window. A press is remembered until its
    /// release, and a release without one is ignored.
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menu = onMenu?() {
            mouseDownEvent = nil
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        mouseDownEvent = event
        dragged = false
        if event.clickCount == 2 {
            clickTimer?.invalidate()
            clickTimer = nil
            onDoubleClick?()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragged, let down = mouseDownEvent, window?.styleMask.contains(.fullScreen) == false else { return }
        dragged = true
        window?.performDrag(with: down)
    }

    override func mouseUp(with event: NSEvent) {
        // Only the release of a press made here is a click. One that began on the controls over the video and
        // fell through to it is not, and must not pause.
        guard let down = mouseDownEvent else { return }
        mouseDownEvent = nil
        guard !dragged, event.clickCount == 1, down.clickCount == 1 else { return }
        clickTimer?.invalidate()
        clickTimer = Timer.scheduledTimer(withTimeInterval: NSEvent.doubleClickInterval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.onClick?() }
        }
    }

    override func scrollWheel(with event: NSEvent) {
        onScroll?(event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onMenu?()
    }
}

/// Lies between the video and what floats over it, the controls or the playlist, and takes the presses they do
/// not use. A hosting view hands a press that hit no button on to the view behind it, and with the video there a
/// click that missed a button paused. A click here does nothing. A drag still moves the window, and the wheel
/// and the right-click menu work as they do over the video.
final class PanelBackdrop: NSView {
    private weak var video: VideoView?
    private var mouseDownEvent: NSEvent?

    init(over video: VideoView) {
        self.video = video
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = nil
        if event.modifierFlags.contains(.control), let menu = video?.onMenu?() {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        mouseDownEvent = event
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = mouseDownEvent, window?.styleMask.contains(.fullScreen) == false else { return }
        mouseDownEvent = nil
        window?.performDrag(with: down)
    }

    override func mouseUp(with event: NSEvent) { mouseDownEvent = nil }
    override func scrollWheel(with event: NSEvent) { video?.scrollWheel(with: event) }
    override func menu(for event: NSEvent) -> NSMenu? { video?.menu(for: event) }
}

/// The video player: the picture fills the window, the controls float over its bottom edge and go away
/// while it plays, and the playlist slides over its right side.
final class VideoPlayerWindowController: PlayerWindowController {
    private let videoView = VideoView()
    private var controlsHost: NSHostingView<AnyView>!
    private var playlistHost: NSHostingView<AnyView>!
    private lazy var controlsBackdrop = PanelBackdrop(over: videoView)
    private lazy var playlistBackdrop = PanelBackdrop(over: videoView)
    private var messageHost: NSHostingView<AnyView>!
    private var flashHost: NSHostingView<AnyView>!
    private var controlsTrailing: NSLayoutConstraint!
    /// The window's title, drawn by the window itself over the middle of the picture beside the playlist; the
    /// system would center it over the whole width, under the list.
    private let titleLabel = VideoTitleView()
    private var titleTrailing: NSLayoutConstraint!
    private var hideTimer: Timer?
    private var hasSized = false
    private var isFullScreen = false
    private var didReportReady = false
    /// Picture in Picture: the window small, floating over every app and every space, with the controls cut
    /// down to what fits. Where it was before is kept to go back to.
    private(set) var isMini = false
    private var frameBeforeMini: NSRect?
    private var playlistBeforeMini = false
    private var message: (symbol: String, title: String, detail: String?, button: String?)?

    init() {
        let window = PlayerWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .black
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenPrimary]
        window.minSize = NSSize(width: 360, height: 220)
        window.title = "Pixix"
        super.init(window: window, kind: .video, layer: videoView.frameLayer)
        buildLayout()
        if !window.setFrameUsingName("VideoWindow") { window.center() }
        window.setFrameAutosaveName("VideoWindow")
        window.makeFirstResponder(videoView)
        session.onFirstFrame = { [weak self] in self?.firstFrameShown() }
        bindModel()
    }

    // MARK: Layout

    private func buildLayout() {
        guard let content = window?.contentView else { return }
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.black.cgColor

        videoView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(videoView)
        videoView.onPixelSize = { [weak self] width, height in self?.session.resize(width: width, height: height) }
        videoView.onMenu = { [weak self] in self?.contextMenu() }
        videoView.onClick = { [weak self] in
            guard let self, model.current != nil else { return }
            session.togglePause()
        }
        videoView.onDoubleClick = { [weak self] in
            guard let self else { return }
            // In Picture in Picture a double click goes back to the window, as the system's floating window does.
            if isMini { setMini(false) } else { window?.toggleFullScreen(nil) }
        }
        videoView.onScroll = { [weak self] event in self?.scrolled(event) }

        controlsHost = NSHostingView(rootView: AnyView(EmptyView()))
        playlistHost = NSHostingView(rootView: AnyView(PlaylistView(model: model, actions: self).environment(\.colorScheme, .dark)))
        messageHost = NSHostingView(rootView: AnyView(EmptyView()))
        flashHost = NSHostingView(rootView: AnyView(FlashView(model: model)))
        for view in [messageHost, flashHost, controlsBackdrop, controlsHost, playlistBackdrop, playlistHost] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        playlistHost.wantsLayer = true

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        content.addSubview(titleLabel)
        // The band of the title bar: from the top of the window to where the safe area starts.
        let titleBand = NSLayoutGuide()
        content.addLayoutGuide(titleBand)
        // The picture that is not under the playlist.
        let visible = NSLayoutGuide()
        content.addLayoutGuide(visible)
        titleTrailing = visible.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        let centered = titleLabel.centerXAnchor.constraint(equalTo: visible.centerXAnchor)
        centered.priority = .defaultHigh
        NSLayoutConstraint.activate([
            titleBand.topAnchor.constraint(equalTo: content.topAnchor),
            titleBand.bottomAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor),
            visible.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            titleTrailing,
            titleLabel.centerYAnchor.constraint(equalTo: titleBand.centerYAnchor),
            centered,
            // Clear of the close, minimize and zoom buttons.
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 78),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: visible.trailingAnchor, constant: -12),
        ])

        controlsTrailing = controlsHost.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12)
        controlsTrailing.priority = .defaultHigh
        NSLayoutConstraint.activate([
            videoView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            videoView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            videoView.topAnchor.constraint(equalTo: content.topAnchor),
            videoView.bottomAnchor.constraint(equalTo: content.bottomAnchor),

            controlsHost.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            controlsTrailing,
            controlsHost.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),

            playlistHost.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            playlistHost.topAnchor.constraint(equalTo: content.topAnchor),
            playlistHost.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            playlistHost.widthAnchor.constraint(equalToConstant: 300),

            controlsBackdrop.leadingAnchor.constraint(equalTo: controlsHost.leadingAnchor),
            controlsBackdrop.trailingAnchor.constraint(equalTo: controlsHost.trailingAnchor),
            controlsBackdrop.topAnchor.constraint(equalTo: controlsHost.topAnchor),
            controlsBackdrop.bottomAnchor.constraint(equalTo: controlsHost.bottomAnchor),
            playlistBackdrop.leadingAnchor.constraint(equalTo: playlistHost.leadingAnchor),
            playlistBackdrop.trailingAnchor.constraint(equalTo: playlistHost.trailingAnchor),
            playlistBackdrop.topAnchor.constraint(equalTo: playlistHost.topAnchor),
            playlistBackdrop.bottomAnchor.constraint(equalTo: playlistHost.bottomAnchor),

            messageHost.centerXAnchor.constraint(equalTo: videoView.centerXAnchor),
            messageHost.centerYAnchor.constraint(equalTo: videoView.centerYAnchor),
            flashHost.centerXAnchor.constraint(equalTo: videoView.centerXAnchor),
            flashHost.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor, constant: 24),
        ])
        updateControls()
        content.addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self
        ))
    }

    private func updateControls() {
        controlsHost.rootView = AnyView(VideoControlsView(
            model: model, actions: self, isFullScreen: isFullScreen, isMini: isMini
        ))
    }

    private func bindModel() {
        observe { [weak self] in
            guard let self else { return }
            let showsPlaylist = model.showsPlaylist
            playlistHost.isHidden = !showsPlaylist
            playlistBackdrop.isHidden = !showsPlaylist
            controlsTrailing.constant = showsPlaylist ? -312 : -12
            titleTrailing.constant = showsPlaylist ? -300 : 0
            videoView.videoSize = session.videoSize
            if let size = session.videoSize { sizeWindow(to: size) }
            updateMessage()
            updateSubtitlePosition()
        }
        observe { [weak self] in
            // A pause brings the controls up, as in other players; they stay while it lasts.
            guard let self, session.isPaused, model.current != nil else { return }
            setControlsVisible(true)
        }
    }

    // MARK: Messages

    private func updateMessage() {
        let current: (String, String, String?, String?)?
        if session.serviceCrashed, session.isStarting {
            current = ("arrow.clockwise", "Starting the player again…", "macOS waits a few seconds before it starts again a player that stopped soon after it started.", nil)
        } else if session.serviceCrashed {
            current = ("exclamationmark.triangle", "The player stopped", "Something in this file made the player quit. Your other windows are fine.", "Start Again")
        } else if let failure = session.failure {
            current = ("film.stack", "Can’t play this file", failure, nil)
        } else if model.current == nil {
            current = ("play.rectangle", "No video", "Drop a video here, or open one from Finder.", nil)
        } else if session.isLoaded, session.videoSize == nil, !session.tracks.isEmpty, !session.tracks.contains(where: { $0.kind == .video }) {
            current = ("waveform", "This file has no picture", "Only its sound is playing.", nil)
        } else {
            current = nil
        }
        messageHost.isHidden = current == nil
        guard let current else { return }
        messageHost.rootView = AnyView(PlayerMessageView(
            symbol: current.0, title: current.1, detail: current.2, buttonTitle: current.3,
            action: current.3 == nil ? nil : { [weak self] in self?.restartAfterCrash() }
        ))
    }

    override func showFailure(_ message: String) {
        updateMessage()
    }

    override func serviceCrashed() {
        updateMessage()
    }

    // MARK: Size

    /// The first video sets the window to its own size, as large as fits on the screen; the window then keeps
    /// the video's proportions as it is resized. A later video of other proportions keeps the window's width.
    private func sizeWindow(to video: CGSize) {
        guard let window, !isFullScreen, video.width > 0, video.height > 0 else { return }
        window.contentAspectRatio = video
        if isMini {
            // Another video in Picture in Picture keeps the width and the corner it is in.
            let width = window.contentLayoutRect.width
            var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: CGSize(width: width, height: (width * video.height / video.width).rounded())))
            frame.origin = NSPoint(x: window.frame.maxX - frame.width, y: window.frame.minY)
            window.setFrame(frame, display: true)
            return
        }
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var size: CGSize
        if hasSized {
            let width = window.contentLayoutRect.width
            size = CGSize(width: width, height: width * video.height / video.width)
        } else {
            size = video
            if size.width < 640 { size = CGSize(width: 640, height: 640 * video.height / video.width) }
        }
        let fit = min(1, screen.width * 0.85 / size.width, screen.height * 0.85 / size.height)
        size = CGSize(width: (size.width * fit).rounded(), height: (size.height * fit).rounded())
        let current = window.frame
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        if hasSized {
            // Keep the top left corner where it was.
            frame.origin = NSPoint(x: current.minX, y: current.maxY - frame.height)
        } else {
            frame.origin = NSPoint(x: current.midX - frame.width / 2, y: current.midY - frame.height / 2)
        }
        frame.origin.x = min(max(frame.origin.x, screen.minX), screen.maxX - frame.width)
        frame.origin.y = min(max(frame.origin.y, screen.minY), screen.maxY - frame.height)
        if abs(frame.width - current.width) > 1 || abs(frame.height - current.height) > 1 || !hasSized {
            window.setFrame(frame, display: true, animate: hasSized && window.isVisible && !isUnattendedRun)
        }
        hasSized = true
    }

    // MARK: For diagnostics

    func revealControlsForDiagnostics() { setControlsVisible(true) }

    /// Where the controls and the playlist are, in the window's coordinates.
    func panelFramesForDiagnostics() -> (controls: NSRect, playlist: NSRect) {
        (controlsHost.convert(controlsHost.bounds, to: nil), playlistHost.convert(playlistHost.bounds, to: nil))
    }

    /// Where the seek bar's track is, in the window's coordinates.
    func seekBarFrameForDiagnostics() -> NSRect? {
        func find(_ view: NSView) -> SeekSliderView? {
            if let slider = view as? SeekSliderView { return slider }
            return view.subviews.lazy.compactMap(find).first
        }
        guard let slider = find(controlsHost) else { return nil }
        return slider.convert(slider.bounds, to: nil)
    }

    // MARK: Controls coming and going

    override func mouseMoved(with event: NSEvent) { showControlsBriefly() }
    override func mouseEntered(with event: NSEvent) { showControlsBriefly() }

    override func mouseExited(with event: NSEvent) {
        guard !session.isPaused, !model.showsPlaylist, !model.showsDialoguePanel else { return }
        setControlsVisible(false)
    }

    private func showControlsBriefly() {
        setControlsVisible(true)
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hideControlsIfIdle() }
        }
    }

    private func hideControlsIfIdle() {
        guard let window, !session.isPaused, !session.isAtEnd, !model.showsPlaylist, !model.showsDialoguePanel,
              model.current != nil else { return }
        // Not while the pointer rests on the controls.
        let point = window.mouseLocationOutsideOfEventStream
        if controlsHost.frame.contains(point) { return }
        setControlsVisible(false)
        NSCursor.setHiddenUntilMouseMoves(true)
    }

    private func setControlsVisible(_ visible: Bool) {
        guard model.showsControls != visible || controlsHost.alphaValue != (visible ? 1 : 0) else { return }
        model.showsControls = visible
        updateSubtitlePosition()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = visible ? 0.15 : 0.35
            controlsHost.animator().alphaValue = visible ? 1 : 0
            titlebarView?.animator().alphaValue = (visible || isFullScreen) && !isMini ? 1 : 0
            titleLabel.animator().alphaValue = visible ? 1 : 0
        }
    }

    /// Lifts the subtitles above the controls while they are up, and lets them down again when they go. mpv
    /// places them in percent of the picture's height, and the picture may be letterboxed in the window.
    func updateSubtitlePosition() {
        guard let content = window?.contentView else { return }
        var percent = 100
        if model.showsControls, let video = session.videoSize, video.width > 0, video.height > 0 {
            let bounds = videoView.bounds
            let fit = min(bounds.width / video.width, bounds.height / video.height)
            let height = video.height * fit
            // The picture's bottom edge and the top of the controls, both from the bottom of the window.
            let pictureBottom = (bounds.height - height) / 2
            let controlsTop = content.convert(controlsHost.frame, from: controlsHost.superview).maxY + 8
            let covered = max(0, controlsTop - pictureBottom)
            if height > 0, covered > 0 { percent = max(50, Int((100 * (1 - covered / height)).rounded(.down))) }
        }
        session.setSubtitlePosition(percent)
    }

    private var titlebarView: NSView? {
        window?.standardWindowButton(.closeButton)?.superview?.superview
    }

    // MARK: Events

    override func fileDidChange(_ url: URL) {
        super.fileDidChange(url)
        titleLabel.stringValue = window?.title ?? url.lastPathComponent
        showControlsBriefly()
        updateMessage()
    }

    override func fileDidLoad() {
        updateMessage()
        if session.videoSize == nil { reportReady() }
    }

    override func restoredAfterCrash() {
        updateMessage()
        updateSubtitlePosition()
    }

    /// The first frame on screen, for runs that photograph or time the window.
    func firstFrameShown() {
        reportReady()
    }

    private func reportReady() {
        guard !didReportReady else { return }
        didReportReady = true
        onReady?()
    }

    private func scrolled(_ event: NSEvent) {
        if event.hasPreciseScrollingDeltas {
            // A trackpad: sideways seeks, up and down sets the volume.
            if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 1.5 {
                accumulatedSeek += event.scrollingDeltaX
                if abs(accumulatedSeek) >= 12 {
                    model.jump(by: accumulatedSeek > 0 ? -5 : 5)
                    accumulatedSeek = 0
                }
            } else if event.scrollingDeltaY != 0 {
                model.changeVolume(by: event.scrollingDeltaY * 0.25)
            }
            if event.phase == .ended || event.momentumPhase == .ended { accumulatedSeek = 0 }
        } else if event.scrollingDeltaY != 0 {
            // A mouse wheel is the volume, one notch five percent, as in Media Player Classic.
            model.changeVolume(by: event.scrollingDeltaY > 0 ? 5 : -5)
        } else if event.scrollingDeltaX != 0 {
            model.jump(by: event.scrollingDeltaX > 0 ? -5 : 5)
        }
    }

    private var accumulatedSeek: CGFloat = 0

    override func handleExtraKey(_ event: NSEvent, shift: Bool) -> Bool {
        switch event.keyCode {
        case 3:                                                           // F
            if isMini { setMini(false) }
            window?.toggleFullScreen(nil)
        case 2:                                                           // D
            model.toggleDialogueBoost()
        case 53 where isFullScreen:                                       // Escape
            window?.toggleFullScreen(nil)
        default:
            return false
        }
        return true
    }

    // MARK: Full screen

    func windowWillEnterFullScreen(_ notification: Notification) {
        isFullScreen = true
        // Full screen has no title bar band to put it in.
        titleLabel.isHidden = true
        updateControls()
    }

    func windowDidResize(_ notification: Notification) {
        updateSubtitlePosition()
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        updateSubtitlePosition()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        isFullScreen = false
        titleLabel.isHidden = false
        updateControls()
        updateSubtitlePosition()
        if entersMiniAfterFullScreen {
            entersMiniAfterFullScreen = false
            setMini(true)
        }
        if let size = session.videoSize { window?.contentAspectRatio = size }
    }

    // MARK: Menu

    @objc func saveFrame(_ sender: Any?) {
        guard let window, let current = model.current else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.directoryURL = current.deletingLastPathComponent()
        panel.nameFieldStringValue = "\(current.deletingPathExtension().lastPathComponent) \(MediaTime.format(session.position).replacingOccurrences(of: ":", with: ".")).png"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.session.saveFrame(to: url)
        }
    }

    @objc func toggleDialogueBoost(_ sender: Any?) { model.toggleDialogueBoost() }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(toggleDialogueBoost(_:)):
            menuItem.state = session.dialogueBoost.isOn ? .on : .off
            return true
        case #selector(saveFrame(_:)):
            return session.videoSize != nil
        case #selector(togglePictureInPicture(_:)):
            menuItem.title = isMini ? "Exit Picture in Picture" : "Picture in Picture"
            return isMini || session.videoSize != nil
        case #selector(togglePlaylist(_:)) where isMini:
            // No room for it in Picture in Picture.
            return false
        case #selector(toggleFullScreenFromMenu(_:)):
            menuItem.title = isFullScreen ? "Exit Full Screen" : "Full Screen"
            return true
        default:
            return super.validateMenuItem(menuItem)
        }
    }

    // MARK: Picture in Picture

    @objc func togglePictureInPicture(_ sender: Any?) {
        guard isMini || session.videoSize != nil else { return }
        if isFullScreen {
            // Out of full screen first; Picture in Picture follows once the window is back on the desktop.
            entersMiniAfterFullScreen = true
            window?.toggleFullScreen(nil)
            return
        }
        setMini(!isMini)
    }

    override func togglePictureInPictureFromControls() { togglePictureInPicture(nil) }

    @objc func toggleFullScreenFromMenu(_ sender: Any?) {
        if isMini { setMini(false) }
        window?.toggleFullScreen(nil)
    }

    private var entersMiniAfterFullScreen = false

    /// Picture in Picture, made of the player window itself: everything it does — the seek bar, the keys, the
    /// subtitles, the menu — goes on working. The window shrinks into a corner of the screen, floats over other
    /// windows, shows on every space and over apps in full screen, and loses its title bar buttons and the
    /// playlist. Its place and size are kept for the next time; the window goes back to where it was.
    func setMini(_ mini: Bool) {
        guard let window, mini != isMini else { return }
        isMini = mini
        if mini {
            frameBeforeMini = window.frame
            // The window's own place is remembered under its autosave name; the small one must not take it.
            window.setFrameAutosaveName("")
            playlistBeforeMini = model.showsPlaylist
            model.showsPlaylist = false
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.setFrame(miniFrame(for: window), display: true, animate: window.isVisible && !isUnattendedRun)
        } else {
            if !isUnattendedRun { UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: Self.miniFrameKey) }
            window.level = .normal
            window.collectionBehavior = [.fullScreenPrimary]
            if var frame = frameBeforeMini {
                if isUnattendedRun { frame.origin = window.frame.origin }
                window.setFrame(frame, display: true, animate: window.isVisible && !isUnattendedRun)
            }
            window.setFrameAutosaveName("VideoWindow")
            frameBeforeMini = nil
            model.showsPlaylist = playlistBeforeMini
        }
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = mini
        }
        titleLabel.isHidden = mini || isFullScreen
        updateControls()
        updateSubtitlePosition()
        showControlsBriefly()
    }

    private static let miniFrameKey = "VideoMiniFrame"

    /// Where Picture in Picture was last, if it still fits on a screen; else a quarter of the screen's width in
    /// its bottom right corner. A run from the terminal keeps the window where it was, out of sight.
    private func miniFrame(for window: NSWindow) -> NSRect {
        let video = session.videoSize ?? CGSize(width: 16, height: 9)
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var width = max(320, (screen.width / 4).rounded())
        var origin: NSPoint?
        if !isUnattendedRun, let saved = UserDefaults.standard.string(forKey: Self.miniFrameKey) {
            let frame = NSRectFromString(saved)
            if frame.width >= 200, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
                width = frame.width
                origin = frame.origin
            }
        }
        var frame = window.frameRect(forContentRect: NSRect(
            origin: .zero, size: CGSize(width: width, height: (width * video.height / max(video.width, 1)).rounded())
        ))
        if isUnattendedRun {
            frame.origin = window.frame.origin
        } else {
            frame.origin = origin ?? NSPoint(x: screen.maxX - frame.width - 20, y: screen.minY + 20)
        }
        return frame
    }

    override func windowWillClose(_ notification: Notification) {
        // Closed in Picture in Picture: the small place is kept, and the window's own place stays as it was.
        if isMini, let window, !isUnattendedRun {
            UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: Self.miniFrameKey)
        }
        super.windowWillClose(notification)
    }

    // MARK: Context menu

    /// What a right click on the picture offers: what the controls do, and what is otherwise only in the menu bar.
    func contextMenu() -> NSMenu? {
        guard model.current != nil else { return nil }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = [.command], to target: NSMenu? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = self
            (target ?? menu).addItem(item)
        }
        add("Play", #selector(togglePlayPause(_:)))
        menu.addItem(.separator())

        let tracks = session.tracks
        let audio = tracks.filter { $0.kind == .audio }
        if !audio.isEmpty {
            let submenu = NSMenu()
            for track in audio {
                let item = NSMenuItem(title: track.label, action: #selector(selectAudioTrack(_:)), keyEquivalent: "")
                item.target = self
                item.tag = track.id
                item.state = track.isSelected ? .on : .off
                submenu.addItem(item)
            }
            let item = NSMenuItem(title: "Audio", action: nil, keyEquivalent: "")
            item.submenu = submenu
            menu.addItem(item)
        }
        let subtitles = tracks.filter { $0.kind == .sub }
        let submenu = NSMenu()
        let off = NSMenuItem(title: "Off", action: #selector(selectSubtitleTrack(_:)), keyEquivalent: "")
        off.target = self
        off.tag = -1
        off.state = subtitles.contains { $0.isSelected } ? .off : .on
        submenu.addItem(off)
        for track in subtitles {
            let item = NSMenuItem(title: track.label, action: #selector(selectSubtitleTrack(_:)), keyEquivalent: "")
            item.target = self
            item.tag = track.id
            item.state = track.isSelected ? .on : .off
            submenu.addItem(item)
        }
        submenu.addItem(.separator())
        add("Add Subtitle File…", #selector(chooseSubtitleFile(_:)), to: submenu)
        let subtitleItem = NSMenuItem(title: "Subtitles", action: nil, keyEquivalent: "")
        subtitleItem.submenu = submenu
        menu.addItem(subtitleItem)
        let dialogue = NSMenuItem(title: "Dialogue Boost", action: #selector(toggleDialogueBoost(_:)), keyEquivalent: "d")
        dialogue.keyEquivalentModifierMask = []
        dialogue.target = self
        dialogue.state = session.dialogueBoost.isOn ? .on : .off
        menu.addItem(dialogue)
        menu.addItem(.separator())

        add(isMini ? "Exit Picture in Picture" : "Picture in Picture", #selector(togglePictureInPicture(_:)), "p", [.command, .control])
        add("Full Screen", #selector(toggleFullScreenFromMenu(_:)), "f", [])
        add("Show Playlist", #selector(togglePlaylist(_:)), "p", [.command, .option])
        menu.addItem(.separator())
        add("Save Frame As…", #selector(saveFrame(_:)), "s", [.command, .option])
        add("Convert…", #selector(exportImage(_:)), "e", [.command, .shift])
        add("Show in Finder", #selector(revealInFinder(_:)), "r", [.command, .shift])
        return menu
    }

    /// A picture of the window for a snapshot run. The frame is shown as an ordinary image, which an offscreen
    /// capture can see where it cannot see a GPU surface.
    override func writeWindowSnapshot(to url: URL) {
        guard let window, let view = window.contentView?.superview ?? window.contentView else { return }
        if let frame = session.currentFrame() { videoView.frameLayer.contents = frame }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}

/// The name of the video over the picture: white, with a thin dark outline and a soft shadow, so that it reads
/// over a bright scene as well. A text field can only stroke over its letters, which makes them thinner; here
/// the outline is drawn first and the letters on top of it.
private final class VideoTitleView: NSView {
    var stringValue = "Pixix" {
        didSet {
            guard stringValue != oldValue else { return }
            setAccessibilityValue(stringValue)
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    private static let font = NSFont.titleBarFont(ofSize: NSFont.systemFontSize)
    /// How far the outline reaches out of the letters, in points.
    private static let outline: CGFloat = 0.75
    /// Room around the text for the outline.
    private static let margin: CGFloat = 2

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.9)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        self.shadow = shadow
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue(stringValue)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func text(_ attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingMiddle
        return NSAttributedString(
            string: stringValue, attributes: attributes.merging([.font: Self.font, .paragraphStyle: style]) { $1 }
        )
    }

    override var intrinsicContentSize: NSSize {
        let size = text([:]).size()
        return NSSize(width: ceil(size.width) + 2 * Self.margin, height: ceil(size.height) + 2 * Self.margin)
    }

    override func draw(_ dirtyRect: NSRect) {
        let area = bounds.insetBy(dx: Self.margin, dy: Self.margin)
        NSGraphicsContext.current?.cgContext.setLineJoin(.round)
        // The width is in percent of the font size, and half of the stroke lies under the letters.
        let width = 2 * Self.outline / Self.font.pointSize * 100
        text([.strokeWidth: width, .strokeColor: NSColor(white: 0, alpha: 0.75)]).draw(in: area)
        text([.foregroundColor: NSColor.white]).draw(in: area)
    }
}
