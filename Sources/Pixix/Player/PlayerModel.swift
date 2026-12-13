import AppKit
import Observation
import PixixMedia

/// What a player window plays and in what order: the session in the service, the play queue, and the folder
/// the file came from. The video and the audio player each have one; neither takes the other's files.
@MainActor
@Observable
final class PlayerModel {
    let kind: MediaKind
    let session: PlayerSession
    private(set) var queue: PlayQueue
    /// Files of the playlist chosen in its list.
    var selection: Set<URL> = []
    var showsPlaylist = false
    /// The controls are up: the mouse moved, or playback is paused.
    var showsControls = true
    /// The panel of Dialogue Boost is open; the controls stay up meanwhile.
    var showsDialoguePanel = false
    /// While the seek bar is being dragged, where it is; the player follows a moment later.
    var scrubPosition: Double?
    /// A short note in the middle of the window, such as the volume after a turn of the wheel.
    private(set) var flash: String?

    /// The files of the current file's folder that this player takes, for Next and Previous in single-file mode.
    @ObservationIgnored private var folderFiles: [URL] = []
    @ObservationIgnored private var folderOf: URL?
    @ObservationIgnored private var flashTimer: Timer?
    /// Called when the file changes, so the window can follow with its title and size.
    @ObservationIgnored var onFileChange: ((URL) -> Void)?

    init(kind: MediaKind, session: PlayerSession) {
        self.kind = kind
        self.session = session
        var queue = PlayQueue()
        if !isUnattendedRun {
            queue.repeatMode = Settings.shared.playerRepeat(kind)
            queue.shuffle = Settings.shared.playerShuffles(kind)
        }
        self.queue = queue
        session.onEnd = { [weak self] in self?.fileEnded() }
    }

    var current: URL? { queue.current }

    // MARK: Opening

    /// Plays these files: one file alone, several as a playlist. Files of another kind are left out.
    func open(_ urls: [URL]) {
        let taken = urls.filter { kind.matches($0) }
        guard !taken.isEmpty else { return }
        queue.open(taken)
        if taken.count > 1 { showsPlaylist = true }
        playCurrent()
    }

    /// Adds files to the playlist; the first file added to an empty player starts playing.
    func add(_ urls: [URL]) {
        let taken = urls.filter { kind.matches($0) }
        let wasEmpty = queue.current == nil
        let added = queue.append(taken)
        if wasEmpty, queue.current != nil {
            playCurrent()
        } else {
            updateLooping()
        }
        if added > 0 { showFlash(added == 1 ? "Added to playlist" : "\(added) files added to playlist") }
    }

    func remove(_ urls: Set<URL>) {
        let offsets = IndexSet(queue.items.enumerated().filter { urls.contains($0.element) }.map(\.offset))
        queue.remove(at: offsets)
        selection.subtract(urls)
        updateLooping()
    }

    func move(from offsets: IndexSet, to destination: Int) {
        queue.move(from: offsets, to: destination)
    }

    func clearPlaylist() {
        queue.clear()
        selection = []
        updateLooping()
    }

    func play(at position: Int) {
        queue.select(position)
        playCurrent()
    }

    private func playCurrent() {
        guard let url = queue.current else { return }
        session.load(url)
        updateLooping()
        onFileChange?(url)
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        Task { await refreshFolder(for: url) }
    }

    // MARK: Moving

    func next() { step(forward: true) }
    func previous() { step(forward: false) }

    private func step(forward: Bool) {
        if queue.isPlaylist {
            if (forward ? queue.next() : queue.previous()) != nil { playCurrent() }
            return
        }
        guard let current = queue.current else { return }
        let files = folderFiles
        guard let position = files.firstIndex(of: current), files.count > 1 else {
            NSSound.beep()
            return
        }
        var target = position + (forward ? 1 : -1)
        if !files.indices.contains(target) {
            guard Settings.shared.wrapAround else {
                NSSound.beep()
                return
            }
            target = (target + files.count) % files.count
        }
        queue.replaceCurrent(with: files[target])
        playCurrent()
    }

    /// True when Next and Previous have somewhere to go.
    /// What is playing: its title tag, or else its file name without the extension.
    var title: String {
        if let title = session.tag("title") { return title }
        guard let file = current else { return "Nothing playing" }
        // Without a title tag mpv's media title is the file name; a stream or a disc has a name of its own.
        if let name = session.mediaTitle, !name.isEmpty, name != file.lastPathComponent { return name }
        return file.deletingPathExtension().lastPathComponent
    }

    var artist: String? { session.tag("artist", "album_artist", "albumartist", "performer") }

    var canStep: Bool { queue.isPlaylist || folderFiles.count > 1 }

    private func refreshFolder(for url: URL) async {
        let folder = url.deletingLastPathComponent()
        let kind = kind
        let order = Settings.shared.sortOrder, descending = Settings.shared.sortDescending
        let listed = await Task.detached(priority: .utility) {
            FolderBrowser.list(folder: folder, order: order, descending: descending) { kind.matches($0) }
        }.value
        guard queue.current == url else { return }
        folderOf = folder
        folderFiles = listed
    }

    private func fileEnded() {
        switch queue.advance() {
        case let .play(url):
            _ = url
            playCurrent()
        case .replay:
            session.seek(to: 0)
            session.setPaused(false)
        case .stop:
            break
        }
        showsControls = true
    }

    // MARK: Repeat and shuffle

    var repeatMode: PlayQueue.Repeat {
        get { queue.repeatMode }
        set {
            queue.repeatMode = newValue
            if !isUnattendedRun { Settings.shared.setPlayerRepeat(newValue, for: kind) }
            updateLooping()
        }
    }

    var shuffles: Bool {
        get { queue.shuffle }
        set {
            queue.shuffle = newValue
            if !isUnattendedRun { Settings.shared.setPlayerShuffles(newValue, for: kind) }
        }
    }

    func cycleRepeat() {
        let all = PlayQueue.Repeat.allCases
        repeatMode = all[(all.firstIndex(of: repeatMode)! + 1) % all.count]
        let note = switch repeatMode {
        case .off: "Repeat off"
        case .all: queue.isPlaylist ? "Repeat playlist" : "Repeat this file"
        case .one: "Repeat this file"
        }
        showFlash(note)
    }

    /// One file over and over is mpv's loop, which has no gap; a playlist moves on when a file ends.
    private func updateLooping() {
        let loops = queue.repeatMode == .one || (queue.repeatMode == .all && !queue.isPlaylist)
        if session.isLooping != loops { session.setLooping(loops) }
    }

    // MARK: Notes

    func showFlash(_ text: String) {
        flash = text
        flashTimer?.invalidate()
        flashTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.flash = nil }
        }
    }

    func changeVolume(by delta: Double) {
        session.setVolume(session.volume + delta)
        showFlash("Volume \(Int(session.volume.rounded()))%")
    }

    func toggleMute() {
        session.setMuted(!session.isMuted)
        showFlash(session.isMuted ? "Muted" : "Volume \(Int(session.volume.rounded()))%")
    }

    /// Switches the audio or the subtitles and says which it is now; nil turns subtitles off.
    func chooseTrack(_ kind: PlayerSession.Track.Kind, id: Int?) {
        session.selectTrack(kind, id: id)
        let name = id.flatMap { id in session.tracks.first { $0.kind == kind && $0.id == id }?.label } ?? "Off"
        showFlash(kind == .sub ? "Subtitles: \(name)" : "Audio: \(name)")
    }

    func toggleDialogueBoost() {
        var boost = session.dialogueBoost
        boost.isOn.toggle()
        session.setDialogueBoost(boost)
        showFlash(boost.isOn ? "Dialogue Boost on" : "Dialogue Boost off")
    }

    func changeSpeed(to value: Double) {
        session.setSpeed(value)
        showFlash(String(format: "Speed %gx", value))
    }

    func jump(by seconds: Double) {
        session.seek(by: seconds)
        let amount = abs(seconds).rounded()
        // A minute or more as minutes and seconds: a share of a long film is "+1:12".
        let text = amount >= 60 ? MediaTime.format(amount, showingHoursFor: amount) : "\(Int(amount)) s"
        showFlash(seconds > 0 ? "+\(text)" : "−\(text)")
    }

    static let speeds: [Double] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3]

    func faster() {
        changeSpeed(to: Self.speeds.first { $0 > session.speed + 0.001 } ?? Self.speeds.last!)
    }

    func slower() {
        changeSpeed(to: Self.speeds.last { $0 < session.speed - 0.001 } ?? Self.speeds.first!)
    }
}
