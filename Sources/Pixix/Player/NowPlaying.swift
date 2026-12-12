import AppKit
import MediaPlayer
import PixixMedia

/// What macOS shows as playing, in Control Center and on the lock screen, and the media keys and headphone
/// buttons that come with it. They belong to the player window that last started playing.
///
/// Nothing of this runs in an unattended run: it would put Pixix in Control Center on the author's screen and take
/// his media keys from the app he is listening to.
@MainActor
final class NowPlaying {
    static let shared = NowPlaying()

    private weak var owner: PlayerWindowController?
    private var hasCommands = false
    /// What was last told to macOS, to tell a seek from time going by and to say nothing when nothing changed.
    private var shown: (file: URL?, title: String, artist: String?, album: String?, duration: Double, rate: Double, hasArtwork: Bool)?
    private var shownElapsed = 0.0
    private var shownAt = Date.distantPast
    private var artwork: (file: URL, item: MPMediaItemArtwork)?
    private var lastArtworkTry = Date.distantPast

    /// Called whenever something a player shows changes. A player that starts playing takes Now Playing over.
    func update(from player: PlayerWindowController) {
        guard !isUnattendedRun else { return }
        let model = player.model, session = player.session
        let isPlaying = session.isLoaded && !session.isPaused && !session.isAtEnd
        if owner !== player {
            guard isPlaying else { return }
            owner = player
            shown = nil
            artwork = nil
            addCommands()
        }
        guard let file = model.current else { return }
        let rate = isPlaying ? session.speed : 0
        let album = session.tag("album")
        findArtwork(for: player, file: file)
        let hasArtwork = artwork?.file == file

        let changed = shown.map {
            $0.file != file || $0.title != model.title || $0.artist != model.artist || $0.album != album
                || abs($0.duration - session.duration) > 0.5 || $0.rate != rate || $0.hasArtwork != hasArtwork
        } ?? true
        // macOS moves the time along by itself; it is told again only when it would be wrong, after a seek.
        let expected = shownElapsed + Date().timeIntervalSince(shownAt) * (shown?.rate ?? 0)
        guard changed || abs(session.position - expected) > 1.5 else { return }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: model.title,
            MPMediaItemPropertyPlaybackDuration: session.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: session.position,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: (model.kind == .audio ? MPNowPlayingInfoMediaType.audio : .video).rawValue,
            MPNowPlayingInfoPropertyAssetURL: file,
        ]
        if let artist = model.artist { info[MPMediaItemPropertyArtist] = artist }
        if let album { info[MPMediaItemPropertyAlbumTitle] = album }
        if hasArtwork, let artwork { info[MPMediaItemPropertyArtwork] = artwork.item }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
        shown = (file, model.title, model.artist, album, session.duration, rate, hasArtwork)
        shownElapsed = session.position
        shownAt = Date()
    }

    /// Gives Now Playing up when its window closes.
    func release(_ player: PlayerWindowController) {
        guard owner === player else { return }
        owner = nil
        shown = nil
        artwork = nil
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
        removeCommands()
    }

    /// The cover of a song is the picture mpv shows for it. It is read from the player once it has been drawn,
    /// which takes a moment after the file opens, so it is tried again now and then until it is there.
    private func findArtwork(for player: PlayerWindowController, file: URL) {
        guard player.model.kind == .audio, artwork?.file != file, player.session.videoSize != nil,
              Date().timeIntervalSince(lastArtworkTry) > 1 else { return }
        lastArtworkTry = Date()
        guard let image = player.session.currentFrame() else { return }
        artwork = (file, Self.artwork(image))
    }

    /// macOS asks for the picture on a queue of its own. A closure written inside this main-actor class would be
    /// main-actor too, and Swift stops the app when it runs anywhere else; this one is made outside it.
    nonisolated static func artwork(_ image: CGImage) -> MPMediaItemArtwork {
        let size = CGSize(width: image.width, height: image.height)
        return MPMediaItemArtwork(boundsSize: size) { _ in NSImage(cgImage: image, size: size) }
    }

    // MARK: Commands

    private func addCommands() {
        guard !hasCommands else { return }
        hasCommands = true
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget(handler: Self.handler { $0.session.setPaused(false) })
        center.pauseCommand.addTarget(handler: Self.handler { $0.session.setPaused(true) })
        center.togglePlayPauseCommand.addTarget(handler: Self.handler { $0.session.togglePause() })
        center.nextTrackCommand.addTarget(handler: Self.handler { $0.model.next() })
        center.previousTrackCommand.addTarget(handler: Self.handler { $0.model.previous() })
        center.changePlaybackPositionCommand.addTarget(handler: Self.seekHandler)
    }

    private func removeCommands() {
        guard hasCommands else { return }
        hasCommands = false
        let center = MPRemoteCommandCenter.shared()
        for command in [center.playCommand, center.pauseCommand, center.togglePlayPauseCommand, center.nextTrackCommand,
                        center.previousTrackCommand, center.changePlaybackPositionCommand] {
            command.removeTarget(nil)
        }
    }

    /// The handlers are made outside the main actor: macOS does not promise to call them on the main thread.
    private nonisolated static func handler(
        _ action: @escaping @MainActor @Sendable (PlayerWindowController) -> Void
    ) -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { _ in run(action) }
    }

    private nonisolated static func seekHandler(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        guard let time = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
        return run { $0.session.seek(to: time) }
    }

    private nonisolated static func run(_ action: @escaping @MainActor @Sendable (PlayerWindowController) -> Void) -> MPRemoteCommandHandlerStatus {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { NowPlaying.shared.perform(action) }
        }
        DispatchQueue.main.async { MainActor.assumeIsolated { _ = NowPlaying.shared.perform(action) } }
        return .success
    }

    private func perform(_ action: @MainActor (PlayerWindowController) -> Void) -> MPRemoteCommandHandlerStatus {
        guard let owner else { return .noActionableNowPlayingItem }
        action(owner)
        return .success
    }
}
