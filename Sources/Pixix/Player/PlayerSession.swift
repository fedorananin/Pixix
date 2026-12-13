import AppKit
import IOSurface
import Observation
import PixixMedia

/// One player in the service, as the app sees it: the state mpv reports and the commands it takes.
@MainActor
@Observable
final class PlayerSession {
    struct Track: Identifiable, Equatable {
        enum Kind: String { case video, audio, sub }
        let id: Int
        let kind: Kind
        let title: String?
        let language: String?
        let codec: String?
        let isSelected: Bool
        let isExternal: Bool
        let isAlbumArt: Bool

        /// What the controls show of the track chosen: its name, or its language when it has none.
        var shortLabel: String {
            if let title, !title.isEmpty { return title }
            if let language, !language.isEmpty { return Locale.current.localizedString(forLanguageCode: language) ?? language }
            return "Track \(id)"
        }

        /// What a menu calls it: "English — Commentary (AC-3)".
        var label: String {
            var parts: [String] = []
            if let language, !language.isEmpty { parts.append(Locale.current.localizedString(forLanguageCode: language) ?? language) }
            if let title, !title.isEmpty { parts.append(title) }
            if parts.isEmpty { parts.append("Track \(id)") }
            var text = parts.joined(separator: " — ")
            if let codec, !codec.isEmpty { text += " (\(codec.uppercased()))" }
            if isExternal { text += " · file" }
            return text
        }
    }

    private(set) var id = 0
    private(set) var url: URL?
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPaused = true
    private(set) var isAtEnd = false
    private(set) var volume: Double = 100
    private(set) var isMuted = false
    private(set) var speed: Double = 1
    private(set) var isLooping = false
    /// The size the video is meant to be seen at, with its pixel aspect applied; nil for sound alone.
    private(set) var videoSize: CGSize?
    private(set) var tracks: [Track] = []
    private(set) var metadata: [String: String] = [:]
    private(set) var mediaTitle: String?
    private(set) var chapters: [(title: String, time: Double)] = []
    private(set) var fileFormat: String?
    private(set) var videoCodec: String?
    private(set) var audioCodec: String?
    private(set) var frameRate: Double?
    private(set) var sampleRate: Int?
    private(set) var channels: String?
    /// How many channels the sound has as decoded, before any filter.
    private(set) var channelCount: Int?
    /// The layout of the sound as decoded, as mpv names it: "5.1", "stereo".
    @ObservationIgnored private var channelLayout: String?
    /// Speech raised over the rest of the sound. It belongs to this player alone and stays with it from file to
    /// file; nothing of it is saved.
    private(set) var dialogueBoost = DialogueBoost.standard
    private(set) var isSeekable = true
    /// Why the last file could not be played.
    private(set) var failure: String?
    /// True after the service process died; the window offers to start again.
    private(set) var serviceCrashed = false
    /// True while the service is being asked for a player, which after a crash can take several seconds:
    /// launchd waits before it starts again a service that ran for less than ten.
    private(set) var isStarting = false
    /// True once mpv has opened the file and knows what is in it.
    private(set) var isLoaded = false

    /// Called when a file has played to its end.
    @ObservationIgnored var onEnd: (() -> Void)?
    /// Called when a file is open and its size and tracks are known.
    @ObservationIgnored var onLoad: (() -> Void)?
    /// Called when the first frame is on screen.
    @ObservationIgnored var onFirstFrame: (() -> Void)?
    /// Called when the service went away.
    @ObservationIgnored var onCrash: (() -> Void)?

    @ObservationIgnored private let layer: CALayer
    @ObservationIgnored private let options: [String: String]
    @ObservationIgnored private var started = false
    /// The service has the player: commands and sizes can go to it.
    @ObservationIgnored private var isOpen = false
    /// The service holds a message of ours while the player plays, which keeps it at the app's priority.
    @ObservationIgnored private var isHeld = false
    @ObservationIgnored private var pendingSize: (width: Int, height: Int)?
    @ObservationIgnored private var lastSize: (width: Int, height: Int)?

    /// A session draws into `layer`. Options are mpv's, on top of the service's own.
    init(layer: CALayer, options: [String: String] = [:]) {
        self.layer = layer
        var options = options
        if isUnattendedRun {
            // A run from the terminal makes no sound at the machine it runs on.
            options["ao"] = "null"
        }
        // PIXIX_MPV_LOG=/path/to/file makes mpv write a detailed log there: dropped frames, the decoder it chose.
        if let log = ProcessInfo.processInfo.environment["PIXIX_MPV_LOG"], !log.isEmpty {
            options["log-file"] = log
            options["msg-level"] = "all=v"
        }
        // PIXIX_MPV_OPTIONS="name=value,name=value" passes options to mpv, to try one without a rebuild.
        for pair in (ProcessInfo.processInfo.environment["PIXIX_MPV_OPTIONS"] ?? "").split(separator: ",") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            if parts.count == 2 { options[String(parts[0])] = String(parts[1]) }
        }
        options["volume"] = options["volume"] ?? String(Int(Settings.shared.playerVolume))
        volume = Double(options["volume"] ?? "100") ?? 100
        self.options = options
    }

    /// Starts the player in the service. Returns why it could not, or nil.
    func start() async -> String? {
        guard !started else { return nil }
        started = true
        isStarting = true
        defer { isStarting = false }
        id = PlayerConnection.shared.register(self)
        FrameRouter.shared.attach(player: id, layer: layer)
        guard let service = PlayerConnection.shared.service else { return "The player service is not available." }
        let options = options
        let id = id
        let failure: String? = await withCheckedContinuation { continuation in
            service.open(player: id, options: options) { @Sendable failure in continuation.resume(returning: failure) }
        }
        trace("player \(id) started\(failure.map { ": \($0)" } ?? "")")
        if let failure {
            self.failure = failure
            return failure
        }
        isOpen = true
        serviceCrashed = false
        // A player started again after a crash has no filters; give it back the boost before the file.
        if dialogueBoost.isOn { commitDialogueBoost() }
        for arguments in queuedCommands { PlayerConnection.shared.service?.command(player: id, arguments: arguments) }
        queuedCommands = []
        // The view asked for its size before the player existed, or before the service went away.
        if let size = pendingSize {
            pendingSize = nil
            lastSize = nil
            resize(width: size.width, height: size.height)
        }
        return nil
    }

    func close() {
        guard started else { return }
        dialogueCommitTimer?.invalidate()
        isHeld = false
        PlayerConnection.shared.service?.close(player: id)
        FrameRouter.shared.detach(player: id)
        PlayerConnection.shared.unregister(id)
        started = false
        isOpen = false
    }

    // MARK: Commands

    /// Commands given before the service has the player, such as the first file, wait for it.
    @ObservationIgnored private var queuedCommands: [[String]] = []

    private func command(_ arguments: String...) {
        guard !serviceCrashed || isStarting else { return }
        guard isOpen else {
            queuedCommands.append(arguments)
            return
        }
        PlayerConnection.shared.service?.command(player: id, arguments: arguments)
    }

    /// Opens a file. `languages` picks its audio and subtitles; by default those of Settings, and in a run from
    /// the terminal the file's own, so that what the author set does not change what a scenario prints.
    func load(_ url: URL, at start: Double? = nil, paused: Bool = false, languages: TrackLanguages? = nil) {
        commitDialogueBoostIfChanged()
        self.url = url
        failure = nil
        isLoaded = false
        isAtEnd = false
        position = start ?? 0
        duration = 0
        videoSize = nil
        tracks = []
        metadata = [:]
        mediaTitle = nil
        chapters = []
        var options = ["pause=\(paused ? "yes" : "no")"]
        if let start, start > 0 { options.append("start=\(start)") }
        options += (languages ?? (isUnattendedRun ? TrackLanguages() : Settings.shared.trackLanguages)).mpvOptions
        // `loadfile <url> replace <index> <options>`; -1 is the index mpv wants when options follow.
        command("loadfile", url.path(percentEncoded: false), "replace", "-1", options.joined(separator: ","))
    }

    func togglePause() {
        if isAtEnd {
            // Play again from the start, as players do once a file has run out.
            command("seek", "0", "absolute+exact")
            setPaused(false)
        } else {
            setPaused(!isPaused)
        }
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        command("set", "pause", paused ? "yes" : "no")
        updateHold()
    }

    /// Asks the service to keep the app's priority while something plays, and lets it go when nothing does.
    private func updateHold() {
        let wanted = isOpen && !isPaused && !isAtEnd
        guard wanted != isHeld, let service = PlayerConnection.shared.service else { return }
        isHeld = wanted
        if wanted {
            service.hold(player: id) { @Sendable in }
        } else {
            service.release(player: id)
        }
    }

    /// Seeks to a time. A drag of the bar seeks to keyframes as it goes and exactly when it lets go.
    func seek(to time: Double, exact: Bool = true) {
        commitDialogueBoostIfChanged()
        let target = max(0, duration > 0 ? min(time, duration) : time)
        position = target
        command("seek", String(target), exact ? "absolute+exact" : "absolute+keyframes")
    }

    func seek(by seconds: Double) {
        commitDialogueBoostIfChanged()
        command("seek", String(seconds), "relative+exact")
    }

    func stepFrame(forward: Bool) {
        command(forward ? "frame-step" : "frame-back-step")
    }

    func setVolume(_ value: Double) {
        let clamped = min(100, max(0, value))
        volume = clamped
        command("set", "volume", String(clamped))
        if !isUnattendedRun { Settings.shared.playerVolume = clamped }
        if isMuted, clamped > 0 { setMuted(false) }
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        command("set", "mute", muted ? "yes" : "no")
    }

    func setSpeed(_ value: Double) {
        speed = value
        command("set", "speed", String(value))
    }

    /// Repeats the current file with no gap, which mpv does better than loading it again.
    func setLooping(_ loops: Bool) {
        isLooping = loops
        command("set", "loop-file", loops ? "inf" : "no")
    }

    func selectTrack(_ kind: Track.Kind, id: Int?) {
        let property = switch kind {
        case .video: "vid"
        case .audio: "aid"
        case .sub: "sid"
        }
        command("set", property, id.map(String.init) ?? "no")
    }

    /// Where the subtitles stand, in percent of the picture's height from its top: 100 is mpv's own place at
    /// the bottom. Lower lifts them clear of the controls.
    func setSubtitlePosition(_ percent: Int) {
        guard percent != subtitlePosition else { return }
        subtitlePosition = percent
        command("set", "sub-pos", String(percent))
    }

    @ObservationIgnored private(set) var subtitlePosition = 100

    // MARK: Dialogue

    /// Turns the boost on or off, or changes how strong it is, while the sound plays.
    ///
    /// Turning it on or off puts the chain in mpv's filters or takes it out, which mpv does without stopping the
    /// sound. A slider only changes values of the running filters, with `af-command`, at once and without a gap.
    /// mpv builds its filters again from their string after a seek and with the next file, so once the sliders
    /// rest the string is set again with the new values; until then a seek would bring back the old ones, which
    /// is why that also happens at once before a seek.
    func setDialogueBoost(_ boost: DialogueBoost) {
        let old = dialogueBoost
        guard boost != old else { return }
        dialogueBoost = boost
        guard boost.isOn else {
            dialogueCommitTimer?.invalidate()
            dialogueCommitTimer = nil
            committedDialogue = nil
            command("af", "remove", "@\(DialogueBoost.label)")
            return
        }
        guard old.isOn, committedDialogue != nil else { return commitDialogueBoost() }
        // Only the values that moved: a slider changes three of the six.
        for (arguments, before) in zip(boost.commands, old.commands) where arguments != before { sendNow(arguments) }
        dialogueCommitTimer?.invalidate()
        dialogueCommitTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.commitDialogueBoostIfChanged() }
        }
    }

    /// The values in mpv's filter string, which a rebuilt chain starts from, and the layout it ends in.
    @ObservationIgnored private var committedDialogue: DialogueBoost?
    @ObservationIgnored private var committedLayout: String?
    @ObservationIgnored private var dialogueCommitTimer: Timer?

    private func commitDialogueBoost() {
        dialogueCommitTimer?.invalidate()
        dialogueCommitTimer = nil
        committedDialogue = dialogueBoost
        committedLayout = channelLayout
        // `add` with a label already in the list replaces that entry where it stands, and leaves any other.
        command("af", "add", dialogueBoost.filter(layout: channelLayout))
    }

    private func commitDialogueBoostIfChanged() {
        guard dialogueBoost.isOn, committedDialogue != dialogueBoost else { return }
        commitDialogueBoost()
    }

    /// A command for the running player only: one that means nothing to a player yet to start is dropped.
    private func sendNow(_ arguments: [String]) {
        guard isOpen else { return }
        PlayerConnection.shared.service?.command(player: id, arguments: arguments)
    }

    func addSubtitles(_ url: URL) {
        command("sub-add", url.path(percentEncoded: false), "select")
    }

    /// Writes the frame on screen, at the video's own size, to a file.
    func saveFrame(to url: URL) {
        command("screenshot-to-file", url.path(percentEncoded: false), "video")
    }

    func stop() {
        command("stop")
        url = nil
    }

    /// Tells the service how many pixels to draw. Called as the view changes size.
    func resize(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        if let lastSize, lastSize == (width, height) { return }
        guard isOpen else {
            pendingSize = (width, height)
            return
        }
        lastSize = (width, height)
        let id = id
        trace("player \(id) resized to \(width)×\(height)")
        PlayerConnection.shared.service?.resize(player: id, width: width, height: height) { @Sendable surfaces, generation in
            FrameRouter.shared.setSurfaces(player: id, generation: generation, surfaces: surfaces)
        }
    }

    /// The frame on screen, as an image; for snapshots of the window.
    /// A tag by any of its names, which differ between formats and in case.
    func tag(_ names: String...) -> String? {
        for name in names {
            if let value = metadata.first(where: { $0.key.lowercased() == name })?.value, !value.isEmpty { return value }
        }
        return nil
    }

    func currentFrame() -> CGImage? {
        guard let surface = FrameRouter.shared.currentSurface(player: id) else { return nil }
        // Pixel values as they are: no working space, so nothing is converted on the way.
        let image = CIImage(ioSurface: surface, options: [.colorSpace: NSNull()])
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        return context.createCGImage(image, from: image.extent, format: .BGRA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    // MARK: Events

    func serviceDied() {
        guard started else { return }
        serviceCrashed = true
        started = false
        isOpen = false
        dialogueCommitTimer?.invalidate()
        committedDialogue = nil
        // The player that comes back starts with the subtitles in their own place.
        subtitlePosition = 100
        isHeld = false
        queuedCommands = []
        // A new service needs to be told the size again.
        pendingSize = lastSize
        lastSize = nil
        FrameRouter.shared.detach(player: id)
        PlayerConnection.shared.unregister(id)
        onCrash?()
    }

    func handle(_ event: PlayerEvent) {
        if isTracing {
            if case let .property(name, value) = event {
                if name != "time-pos" { trace("player \(id): \(name) = \(String(describing: value).prefix(120))") }
            } else {
                trace("player \(id): \(event)")
            }
        }
        switch event {
        case let .property(name, value):
            apply(name, value)
        case .fileLoaded:
            isLoaded = true
            failure = nil
            onLoad?()
        case let .endFile(reason, error):
            if reason == "error" {
                failure = error.map { "This file could not be played: \($0)." } ?? "This file could not be played."
            }
        case let .failure(message):
            trace("player: \(message)")
            failedCommands = (failedCommands + [message]).suffix(20)
        }
        updateHold()
    }

    private func apply(_ name: String, _ value: PlayerValue) {
        switch name {
        case "time-pos": position = value.double ?? position
        case "duration": duration = value.double ?? 0
        case "pause": isPaused = value.bool ?? isPaused
        case "eof-reached":
            let ended = value.bool ?? false
            if ended, !isAtEnd {
                isAtEnd = true
                if duration > 0 { position = duration }
                onEnd?()
            } else if !ended {
                isAtEnd = false
            }
        case "volume": volume = value.double ?? volume
        case "mute": isMuted = value.bool ?? isMuted
        case "speed": speed = value.double ?? speed
        case "loop-file": isLooping = value.string.map { $0 != "no" } ?? false
        case "dwidth", "dheight", "video-params/rotate":
            updateVideoSize()
        case "track-list":
            tracks = value.list.compactMap(Self.track)
            updateVideoSize()
        case "metadata":
            metadata = value.map.compactMapValues(\.string)
        case "media-title": mediaTitle = value.string
        case "chapter-list":
            chapters = value.list.map { ($0["title"].string ?? "", $0["time"].double ?? 0) }
        case "file-format": fileFormat = value.string
        case "video-codec": videoCodec = value.string
        case "audio-codec-name": audioCodec = value.string
        case "container-fps": frameRate = value.double
        case "audio-params":
            sampleRate = value["samplerate"].int
            channels = value["hr-channels"].string ?? value["channels"].string
            channelCount = value["channel-count"].int
            // Between files mpv reports no format for a moment; the chain is rebuilt for the next one's layout.
            if let layout = value["channels"].string {
                channelLayout = layout
                if dialogueBoost.isOn, committedDialogue != nil, layout != committedLayout { commitDialogueBoost() }
            }
        case "video-params":
            videoParams = value
            updateVideoSize()
        case "seekable": isSeekable = value.bool ?? true
        case "af":
            let entry = value.list.first { $0["label"].string == DialogueBoost.label }
            dialogueGraph = entry?["params"]["graph"].string
        default: break
        }
    }

    @ObservationIgnored private var videoParams: PlayerValue = .none
    /// The graph of the boost as mpv has it in its filter list, nil when it is not there; for the run scripts.
    @ObservationIgnored private(set) var dialogueGraph: String?
    /// What mpv said when a command failed, the last twenty, for the run scripts.
    @ObservationIgnored private(set) var failedCommands: [String] = []

    private func updateVideoSize() {
        let width = videoParams["dw"].double ?? 0, height = videoParams["dh"].double ?? 0
        guard width > 0, height > 0 else {
            if tracks.allSatisfy({ $0.kind != .video }) { videoSize = nil }
            return
        }
        let rotation = videoParams["rotate"].int ?? 0
        videoSize = rotation % 180 == 0 ? CGSize(width: width, height: height) : CGSize(width: height, height: width)
    }

    private static func track(_ value: PlayerValue) -> Track? {
        guard let id = value["id"].int, let type = value["type"].string, let kind = Track.Kind(rawValue: type) else { return nil }
        // mpv takes the title from a stream's `title` tag. MP4 files made by some tools name the track in a
        // `name` tag instead ("Single voice, Goblin"), which mpv passes on only among the stream's tags.
        let title = [value["title"].string, value["metadata"]["name"].string]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        return Track(
            id: id, kind: kind, title: title, language: value["lang"].string,
            codec: value["codec"].string, isSelected: value["selected"].bool ?? false,
            isExternal: value["external"].bool ?? false, isAlbumArt: value["albumart"].bool ?? false
        )
    }
}
