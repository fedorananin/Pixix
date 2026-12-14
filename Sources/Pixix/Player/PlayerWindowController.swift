import AppKit
import PixixMedia
import SwiftUI
import UniformTypeIdentifiers

/// A window that hands key presses to its player before any control inside gets them, so Space and the arrows
/// always mean play and seek, whatever button or slider was clicked last.
final class PlayerWindow: NSWindow {
    var keyHandler: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, !(firstResponder is NSText), keyHandler?(event) == true { return }
        super.sendEvent(event)
    }
}

/// What the video and the audio player have in common: the model, the menu commands, the keys, opening files.
@MainActor
class PlayerWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation, PlayerWindowActions {
    let model: PlayerModel
    var session: PlayerSession { model.session }
    /// Called once, when the first frame is on screen or, for sound, when the file is open. For diagnostics.
    var onReady: (() -> Void)?
    var onClose: ((PlayerWindowController) -> Void)?
    private var observing = true

    init(window: PlayerWindow, kind: MediaKind, layer: CALayer) {
        model = PlayerModel(kind: kind, session: PlayerSession(layer: layer))
        super.init(window: window)
        window.delegate = self
        window.keyHandler = { [weak self] event in self?.handleKey(event) ?? false }
        window.registerForDraggedTypes([.fileURL])
        model.onFileChange = { [weak self] url in self?.fileDidChange(url) }
        session.onCrash = { [weak self] in self?.serviceCrashed() }
        session.onLoad = { [weak self] in self?.fileDidLoad() }
        Task { [weak self] in
            guard let self else { return }
            if let failure = await session.start() { showFailure(failure) }
        }
        observe { [weak self] in
            guard let self else { return }
            NowPlaying.shared.update(from: self)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func open(_ urls: [URL]) {
        model.open(urls)
    }

    /// The kinds that have a player in this version.
    static func make(_ kind: MediaKind) -> PlayerWindowController {
        switch kind {
        case .video: VideoPlayerWindowController()
        case .audio: AudioPlayerWindowController()
        }
    }

    /// A picture of the window for a snapshot run, or of the dialog or the panel on it when one is open.
    final func writeSnapshot(to url: URL) {
        if let popover = NSApp.windows.first(where: { $0.isVisible && $0 !== window && String(describing: type(of: $0)).contains("Popover") }),
           let view = popover.contentView?.superview ?? popover.contentView {
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
            return
        }
        guard let sheet = window?.attachedSheet, let view = sheet.contentView?.superview ?? sheet.contentView else {
            return writeWindowSnapshot(to: url)
        }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }

    func writeWindowSnapshot(to url: URL) {}

    // MARK: For subclasses

    func fileDidChange(_ url: URL) {
        window?.title = url.lastPathComponent
        window?.representedURL = url
    }

    func fileDidLoad() {}
    func showFailure(_ message: String) {}
    func serviceCrashed() {}

    /// Re-runs `apply` whenever something it read from an observable model changes, while the window is open.
    func observe(_ apply: @escaping @MainActor () -> Void) {
        withObservationTracking {
            apply()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.observing else { return }
                self.observe(apply)
            }
        }
    }

    /// Starts again after the service died, at the same place in the same file.
    func restartAfterCrash() {
        let url = model.current, position = session.position
        Task { [weak self] in
            guard let self else { return }
            if let failure = await session.start() {
                showFailure(failure)
                return
            }
            if let url { session.load(url, at: position) }
            restoredAfterCrash()
        }
    }

    func restoredAfterCrash() {}

    // MARK: Window

    func windowWillClose(_ notification: Notification) {
        observing = false
        NowPlaying.shared.release(self)
        session.close()
        onClose?(self)
    }

    // MARK: Keys

    /// Keys are read by key code, so they work with any keyboard layout.
    func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // ⌥← and ⌥→ step a frame, playing or paused.
        if modifiers == .option, event.keyCode == 123 || event.keyCode == 124 {
            guard model.kind == .video, session.videoSize != nil else { return true }
            session.stepFrame(forward: event.keyCode == 124)
            return true
        }
        guard modifiers.subtracting(.shift).isEmpty else { return false }
        let shift = modifiers.contains(.shift)
        switch event.keyCode {
        case 49: session.togglePause()                                   // Space
        case 123: arrow(forward: false, shift: shift)                   // ←
        case 124: arrow(forward: true, shift: shift)                    // →
        case 126: model.changeVolume(by: 5)                              // ↑
        case 125: model.changeVolume(by: -5)                             // ↓
        case 43: session.stepFrame(forward: false)                       // ,
        case 47: session.stepFrame(forward: true)                        // .
        case 46: model.toggleMute()                                      // M
        case 33: model.slower()                                          // [
        case 30: model.faster()                                          // ]
        case 29 where !shift: model.changeSpeed(to: 1)                   // 0
        case 116: model.previous()                                       // Page Up
        case 121: model.next()                                           // Page Down
        case 115: session.seek(to: 0)                                    // Home
        default: return handleExtraKey(event, shift: shift)
        }
        return true
    }

    func handleExtraKey(_ event: NSEvent, shift: Bool) -> Bool { false }

    /// ← and →: the step of Settings, playing or paused, 30 seconds with ⇧. A frame is ⌥← and ⌥→, or , and .
    private func arrow(forward: Bool, shift: Bool) {
        let sign: Double = forward ? 1 : -1
        if shift { return model.jump(by: 30 * sign) }
        // A run from the terminal keeps to the standard step, whatever the author set.
        let step = isUnattendedRun ? SeekStep.standard : Settings.shared.seekStep
        model.jump(by: sign * step.seconds(in: session.duration))
    }

    // MARK: Menu commands

    @objc func togglePlayPause(_ sender: Any?) { session.togglePause() }
    @objc func nextFile(_ sender: Any?) { model.next() }
    @objc func previousFile(_ sender: Any?) { model.previous() }
    @objc func jumpForward(_ sender: Any?) { model.jump(by: 30) }
    @objc func jumpBackward(_ sender: Any?) { model.jump(by: -30) }
    @objc func volumeUp(_ sender: Any?) { model.changeVolume(by: 10) }
    @objc func volumeDown(_ sender: Any?) { model.changeVolume(by: -10) }
    @objc func toggleMute(_ sender: Any?) { model.toggleMute() }
    @objc func playFaster(_ sender: Any?) { model.faster() }
    @objc func playSlower(_ sender: Any?) { model.slower() }
    @objc func playNormalSpeed(_ sender: Any?) { model.changeSpeed(to: 1) }
    @objc func togglePlaylist(_ sender: Any?) { model.showsPlaylist.toggle() }
    @objc func addToPlaylist(_ sender: Any?) { addFilesToPlaylist() }
    @objc func cycleRepeat(_ sender: Any?) { model.cycleRepeat() }
    @objc func toggleShuffle(_ sender: Any?) {
        model.shuffles.toggle()
        model.showFlash(model.shuffles ? "Shuffle on" : "Shuffle off")
    }
    @objc func revealInFinder(_ sender: Any?) {
        guard let url = model.current else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    @objc func exportImage(_ sender: Any?) { convertCurrentFile() }
    @objc func chooseSubtitleFile(_ sender: Any?) { addSubtitleFile() }
    /// A track chosen in a menu that lists them; the item's tag is the track's id, -1 for no subtitles.
    @objc func selectAudioTrack(_ sender: NSMenuItem) { model.chooseTrack(.audio, id: sender.tag) }
    @objc func selectSubtitleTrack(_ sender: NSMenuItem) { model.chooseTrack(.sub, id: sender.tag < 0 ? nil : sender.tag) }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(togglePlayPause(_:)):
            menuItem.title = session.isPaused || session.isAtEnd ? "Play" : "Pause"
            return model.current != nil
        case #selector(nextFile(_:)), #selector(previousFile(_:)):
            return model.canStep
        case #selector(togglePlaylist(_:)):
            menuItem.title = model.showsPlaylist ? "Hide Playlist" : "Show Playlist"
            return true
        case #selector(toggleMute(_:)):
            menuItem.title = session.isMuted ? "Unmute" : "Mute"
            return true
        case #selector(toggleShuffle(_:)):
            menuItem.state = model.shuffles ? .on : .off
            return true
        case #selector(cycleRepeat(_:)):
            menuItem.title = switch model.repeatMode {
            case .off: "Repeat: Off"
            case .all: "Repeat: All"
            case .one: "Repeat: One"
            }
            return true
        case #selector(exportImage(_:)):
            menuItem.title = "Convert…"
            return model.current != nil && canConvert
        case #selector(revealInFinder(_:)):
            return model.current != nil
        default:
            return true
        }
    }

    /// Off without the bundled converter, and until the file is open.
    var canConvert: Bool { ConversionJob.converterURL != nil && session.isLoaded }

    // MARK: PlayerWindowActions

    func toggleFullScreenFromControls() { window?.toggleFullScreen(nil) }
    func togglePictureInPictureFromControls() {}

    func addFilesToPlaylist() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = MediaTypes.contentTypes(for: model.kind)
        panel.message = model.kind == .video ? "Choose videos to add to the playlist" : "Choose music to add to the playlist"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self else { return }
            self.model.add(MediaTypes.expandFolders(panel.urls, kind: self.model.kind))
            self.model.showsPlaylist = true
        }
    }

    func addSubtitleFile() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = MediaTypes.subtitleTypes
        panel.directoryURL = model.current?.deletingLastPathComponent()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.session.addSubtitles(url)
        }
    }

    /// The Convert dialog, as a sheet on the player. Playback goes on underneath.
    func convertCurrentFile() {
        guard let window, window.attachedSheet == nil, let url = model.current else { return }
        let convert = ConvertModel(
            kind: model.kind, source: url, session: session, initial: Settings.shared.conversion(for: model.kind)
        )
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        let view = ConvertView(
            model: convert,
            onClose: { [weak window, weak sheet] in
                convert.cancel()
                if let sheet { window?.endSheet(sheet) }
            },
            onConvert: { [weak self, weak sheet] choosing in
                guard let self, let sheet else { return }
                // A time typed into a field reaches the model only once the field lets go of the keyboard.
                sheet.makeFirstResponder(nil)
                if !isUnattendedRun { Settings.shared.setConversion(convert.settings, for: model.kind) }
                startConversion(convert, on: sheet, choosingLocation: choosing)
            },
            onOpen: { [weak window, weak sheet] url in
                if let sheet { window?.endSheet(sheet) }
                (NSApp.delegate as? AppDelegate)?.open([url])
            }
        )
        sheet.contentViewController = NSHostingController(rootView: view)
        conversion = convert
        window.beginSheet(sheet) { [weak self] _ in self?.conversion = nil }
    }

    /// The dialog that is open, for the run scripts.
    private(set) var conversion: ConvertModel?

    private func startConversion(_ convert: ConvertModel, on sheet: NSWindow, choosingLocation: Bool) {
        guard choosingLocation else {
            convert.start(output: convert.outputURL, replacing: false)
            return
        }
        let panel = NSSavePanel()
        let proposed = convert.outputURL
        panel.directoryURL = proposed.deletingLastPathComponent()
        panel.nameFieldStringValue = proposed.lastPathComponent
        if let type = UTType(filenameExtension: convert.fileExtension) { panel.allowedContentTypes = [type] }
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: sheet) { response in
            guard response == .OK, let chosen = panel.url else { return }
            if chosen.standardizedFileURL == convert.source.standardizedFileURL {
                convert.stage = .failed("That is the file being converted. Choose another name.")
                return
            }
            // The panel has already asked whether to replace a file of that name.
            convert.start(output: chosen, replacing: true)
        }
    }

    // MARK: Dropping files

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        let files = MediaTypes.expandFolders(urls, kind: model.kind)
        // ⌥ adds to the playlist; a plain drop plays what was dropped, as opening it would.
        if NSEvent.modifierFlags.contains(.option) {
            model.add(files)
        } else if !files.isEmpty {
            model.open(files)
        } else {
            (NSApp.delegate as? AppDelegate)?.open(urls)
        }
        return true
    }
}

/// File types and folders, for the Open panels and for drops.
enum MediaTypes {
    static func contentTypes(for kind: MediaKind) -> [UTType] {
        var types: [UTType] = [kind == .video ? .movie : .audio, .folder]
        types += kind.extensions.sorted().compactMap { UTType(filenameExtension: $0) }
        return types
    }

    static let subtitleTypes: [UTType] = ["srt", "ass", "ssa", "vtt", "sub", "idx", "sup", "smi", "txt"]
        .compactMap { UTType(filenameExtension: $0) }

    /// Folders become the files of that kind inside them, sorted by name.
    static func expandFolders(_ urls: [URL], kind: MediaKind) -> [URL] {
        urls.flatMap { url -> [URL] in
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
            guard isDirectory.boolValue else { return kind.matches(url) ? [url] : [] }
            return FolderBrowser.list(folder: url, order: .name, descending: false) { kind.matches($0) }
        }
    }
}
