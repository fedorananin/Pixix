import AppKit
import PixixMedia
import SwiftUI

/// The cover of what is playing: mpv shows a picture embedded in the file, or a cover.jpg beside it, as a
/// one-frame video, which lands in this view the way a film's frames do.
struct CoverView: NSViewRepresentable {
    let view: VideoView

    func makeNSView(context: Context) -> VideoView { view }
    func updateNSView(_ nsView: VideoView, context: Context) {}
}

/// The top of the audio player: the cover, what is playing, the controls.
struct AudioPlayerView: View {
    @Bindable var model: PlayerModel
    let cover: VideoView
    weak var actions: PlayerWindowActions?

    var body: some View {
        let session = model.session
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.15))
                    if session.videoSize == nil {
                        Image(systemName: "music.note")
                            .font(.system(size: 44, weight: .light))
                            .foregroundStyle(.secondary)
                    }
                    CoverView(view: cover)
                        .opacity(session.videoSize == nil ? 0 : 1)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .frame(width: 132, height: 132)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: model.title)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(2)
                        .textSelection(.enabled)
                    if let artist = model.artist {
                        Text(verbatim: artist).font(.system(size: 13)).lineLimit(1)
                    }
                    if let album = session.tag("album") {
                        Text(verbatim: [album, session.tag("date", "year").map { String($0.prefix(4)) }].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if let format = formatLine {
                        Text(verbatim: format)
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    if let failure = session.failure {
                        Text(verbatim: failure).font(.system(size: 11)).foregroundStyle(.red).lineLimit(2)
                    } else if session.serviceCrashed, session.isStarting {
                        // launchd holds back a service that stopped soon after it started, for up to ten seconds.
                        Text("Starting the player again…").font(.system(size: 11)).foregroundStyle(.secondary)
                    } else if session.serviceCrashed {
                        HStack {
                            Text("The player stopped.").font(.system(size: 11)).foregroundStyle(.red)
                            Button("Start Again") { (actions as? PlayerWindowController)?.restartAfterCrash() }
                                .controlSize(.small)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 132)
            }
            .padding([.horizontal, .top], 18)

            SeekBar(model: model)
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .padding(.top, 14)

            HStack(spacing: 6) {
                AudioButton(symbol: "shuffle", help: "Shuffle", isOn: model.shuffles) { model.shuffles.toggle() }
                Spacer()
                AudioButton(symbol: "backward.fill", help: "Previous (Page Up)", size: 17, isEnabled: model.canStep) { model.previous() }
                AudioButton(symbol: session.isPaused || session.isAtEnd ? "play.fill" : "pause.fill", help: "Play or Pause (Space)", size: 26) {
                    session.togglePause()
                }
                AudioButton(symbol: "forward.fill", help: "Next (Page Down)", size: 17, isEnabled: model.canStep) { model.next() }
                Spacer()
                AudioButton(symbol: model.repeatMode == .one ? "repeat.1" : "repeat", help: "Repeat", isOn: model.repeatMode != .off) {
                    model.cycleRepeat()
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 4)

            HStack(spacing: 8) {
                Image(systemName: "speaker.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                Slider(value: Binding(get: { session.isMuted ? 0 : session.volume }, set: { session.setVolume($0) }), in: 0...100)
                    .controlSize(.small)
                Image(systemName: "speaker.wave.3.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                SpeedMenu(model: model).foregroundStyle(.primary).padding(.leading, 6)
                Button { model.showsPlaylist.toggle() } label: {
                    Image(systemName: "list.bullet").foregroundStyle(model.showsPlaylist ? Color.accentColor : .primary)
                }
                .buttonStyle(.borderless)
                .help("Playlist (⌥⌘P)")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .overlay(alignment: .top) {
                FlashView(model: model).offset(y: -96)
            }
        }
    }

    private var formatLine: String? {
        let session = model.session
        var parts: [String] = []
        if let codec = session.audioCodec { parts.append(audioCodecName(codec)) }
        if let rate = session.sampleRate { parts.append(String(format: "%g kHz", Double(rate) / 1000)) }
        if let channels = session.channels { parts.append(channels == "stereo" ? "Stereo" : (channels == "mono" ? "Mono" : channels)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct AudioButton: View {
    let symbol: String
    let help: String
    var size: CGFloat = 14
    var isOn = false
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: size + 22, height: size + 16)
                .contentShape(Rectangle())
                .foregroundStyle(isOn ? Color.accentColor : .primary)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The audio player: a small window with the cover, the tags and the controls, and the playlist under them.
/// It plays sound only; videos go to the video player.
final class AudioPlayerWindowController: PlayerWindowController {
    private let cover = VideoView()
    private var playlistHost: NSHostingView<AnyView>!
    private var separator: NSBox!
    private var coverPixels: (width: Int, height: Int)?
    private var didReportReady = false
    private static let topHeight: CGFloat = 300

    init() {
        let window = PlayerWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: Self.topHeight),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.title = "Pixix"
        window.minSize = NSSize(width: 380, height: Self.topHeight)
        super.init(window: window, kind: .audio, layer: cover.frameLayer)
        cover.layer?.backgroundColor = nil
        cover.layer?.cornerRadius = 8
        cover.layer?.masksToBounds = true
        cover.frameLayer.contentsGravity = .resizeAspectFill
        cover.onPixelSize = { [weak self] width, height in
            self?.coverPixels = (width, height)
            self?.sizeCover()
        }
        cover.onDoubleClick = nil
        cover.onScroll = { [weak self] event in
            guard event.scrollingDeltaY != 0 else { return }
            self?.model.changeVolume(by: event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.25 : (event.scrollingDeltaY > 0 ? 5 : -5))
        }
        buildLayout()
        if !window.setFrameUsingName("AudioWindow") { window.center() }
        window.setFrameAutosaveName("AudioWindow")
        observe { [weak self] in
            guard let self else { return }
            setPlaylistShown(model.showsPlaylist)
        }
        observe { [weak self] in
            guard let self else { return }
            _ = session.videoSize
            sizeCover()
        }
    }

    /// mpv fits a picture into the surface it is given and fills the rest with black. A cover is drawn at its own
    /// proportions, large enough to cover the square, which then crops it as music apps do.
    private func sizeCover() {
        guard let box = coverPixels else { return }
        guard let picture = session.videoSize, picture.width > 0, picture.height > 0 else {
            session.resize(width: box.width, height: box.height)
            return
        }
        let scale = max(Double(box.width) / picture.width, Double(box.height) / picture.height)
        session.resize(width: Int((picture.width * scale).rounded()), height: Int((picture.height * scale).rounded()))
    }

    private func buildLayout() {
        guard let content = window?.contentView else { return }
        let top = NSHostingView(rootView: AudioPlayerView(model: model, cover: cover, actions: self))
        playlistHost = NSHostingView(rootView: AnyView(PlaylistView(model: model, actions: self, isOverlay: false)))
        // The window, not the list, decides how tall the playlist is; folded away it must take no room at all.
        playlistHost.sizingOptions = []
        for view in [top, playlistHost] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(separator)
        NSLayoutConstraint.activate([
            top.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            top.topAnchor.constraint(equalTo: content.topAnchor),
            top.heightAnchor.constraint(equalToConstant: Self.topHeight),
            separator.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            separator.topAnchor.constraint(equalTo: top.bottomAnchor),
            playlistHost.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            playlistHost.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            playlistHost.topAnchor.constraint(equalTo: separator.bottomAnchor),
            playlistHost.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
    }

    /// The playlist is the lower part of the window; hiding it folds the window up to the controls.
    private func setPlaylistShown(_ shown: Bool) {
        guard let window else { return }
        playlistHost.isHidden = !shown
        separator.isHidden = !shown
        let contentHeight = window.contentLayoutRect.height
        let wanted: CGFloat = shown ? max(contentHeight, Self.topHeight + 280) : Self.topHeight
        window.minSize = NSSize(width: 380, height: shown ? Self.topHeight + 120 : Self.topHeight)
        if !shown { window.maxSize = NSSize(width: 10000, height: Self.topHeight + 40) } else { window.maxSize = NSSize(width: 10000, height: 10000) }
        guard abs(contentHeight - wanted) > 1 else { return }
        var frame = window.frame
        let delta = wanted - contentHeight
        frame.size.height += delta
        frame.origin.y -= delta
        window.setFrame(frame, display: true, animate: window.isVisible && !isUnattendedRun)
    }

    override func fileDidLoad() {
        guard !didReportReady else { return }
        didReportReady = true
        // Give the cover a moment to arrive before a snapshot is taken.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.onReady?() }
    }

    override func writeWindowSnapshot(to url: URL) {
        guard let window, let view = window.contentView?.superview ?? window.contentView else { return }
        if let frame = session.currentFrame() { cover.frameLayer.contents = frame }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}
