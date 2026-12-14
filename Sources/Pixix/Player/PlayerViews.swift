import AppKit
import PixixMedia
import SwiftUI
import UniformTypeIdentifiers

/// Things a player's controls ask of its window, which only the window can do.
@MainActor
protocol PlayerWindowActions: AnyObject {
    func toggleFullScreenFromControls()
    func togglePictureInPictureFromControls()
    func addFilesToPlaylist()
    func addSubtitleFile()
    func convertCurrentFile()
}

// MARK: Seek bar

/// The bar with the playback position, the elapsed and the total time.
struct SeekBar: View {
    @Bindable var model: PlayerModel

    var body: some View {
        let session = model.session
        let duration = max(session.duration, 0)
        HStack(spacing: 10) {
            Text(verbatim: MediaTime.format(model.scrubPosition ?? session.position, showingHoursFor: duration))
                .monospacedDigit()
                .frame(minWidth: 44, alignment: .trailing)
            SeekSlider(
                value: min(model.scrubPosition ?? session.position, duration),
                maximum: duration,
                isEnabled: duration > 0 && session.isSeekable
            ) { phase, secondsPerPoint in
                // A click is one seek, at once, and a drag goes by keyframes to follow the hand. Where the hand
                // lands is a keyframe too when a point of the bar is a second or more of the file: mpv finds the
                // exact frame by decoding from the keyframe before it, which takes up to a second with keyframes
                // ten seconds apart, and the picture stands still meanwhile. A keyframe is at most a few points
                // off on a bar like that. On a short file, where a second is plain to see, the seek is exact.
                let exact = secondsPerPoint < 1
                switch phase {
                case let .pressed(value):
                    model.scrubPosition = value
                    session.seek(to: value, exact: exact)
                case let .dragged(value):
                    model.scrubPosition = value
                    session.seek(to: value, exact: false)
                case let .released(value, moved):
                    if moved { session.seek(to: value, exact: exact) }
                    model.scrubPosition = nil
                }
            }
            .frame(height: 20)
            Text(verbatim: MediaTime.format(duration, showingHoursFor: duration))
                .monospacedDigit()
                .frame(minWidth: 44, alignment: .leading)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.white.opacity(0.85))
    }
}

/// What the hand does to the seek bar.
enum SeekPhase {
    case pressed(Double)
    case dragged(Double)
    /// `moved` is false for a plain click, which was already seeked to when it was pressed.
    case released(Double, moved: Bool)
}

/// The track and knob of the seek bar, an AppKit view that follows the mouse itself from press to release.
///
/// SwiftUI's `Slider` lost a release now and then while mpv was busy seeking: the slider never ended its drag,
/// so the exact seek never went out, and the release fell through to the video under the controls, which took
/// it for a click and paused. A tracking loop of our own takes every event up to the release.
struct SeekSlider: NSViewRepresentable {
    var value: Double
    var maximum: Double
    var isEnabled: Bool
    /// What the hand did, and how much of the file a point of the bar is.
    var onChange: (SeekPhase, _ secondsPerPoint: Double) -> Void

    func makeNSView(context: Context) -> SeekSliderView {
        let view = SeekSliderView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: SeekSliderView, context: Context) {
        view.onChange = onChange
        view.maximum = maximum
        view.isEnabled = isEnabled
        // While the hand holds the knob, the view shows where the hand is, not what the player last said.
        if !view.isTracking { view.value = value }
    }
}

final class SeekSliderView: NSView {
    var value: Double = 0 { didSet { if value != oldValue { needsDisplay = true } } }
    var maximum: Double = 0 { didSet { if maximum != oldValue { needsDisplay = true } } }
    var isEnabled = true { didSet { if isEnabled != oldValue { needsDisplay = true } } }
    var onChange: ((SeekPhase, Double) -> Void)?
    private(set) var isTracking = false

    private static let knob = CGSize(width: 20, height: 13)
    private static let trackHeight: CGFloat = 3
    /// How far the hand must go before a press becomes a drag; a click always shakes a little.
    private static let dragThreshold: CGFloat = 3

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 20) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// The span the knob's center travels.
    private var span: (start: CGFloat, length: CGFloat) {
        let start = Self.knob.width / 2
        return (start, max(1, bounds.width - Self.knob.width))
    }

    private func value(at x: CGFloat) -> Double {
        guard maximum > 0 else { return 0 }
        let share = min(1, max(0, (x - span.start) / span.length))
        return Double(share) * maximum
    }

    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat = isEnabled ? 1 : 0.4
        let midY = bounds.midY
        let track = NSRect(x: span.start, y: midY - Self.trackHeight / 2, width: span.length, height: Self.trackHeight)
        NSColor(white: 1, alpha: 0.25 * alpha).setFill()
        NSBezierPath(roundedRect: track, xRadius: Self.trackHeight / 2, yRadius: Self.trackHeight / 2).fill()
        let share = maximum > 0 ? CGFloat(min(1, max(0, value / maximum))) : 0
        let x = span.start + span.length * share
        var filled = track
        filled.size.width = x - track.minX
        NSColor(white: 1, alpha: 0.75 * alpha).setFill()
        NSBezierPath(roundedRect: filled, xRadius: Self.trackHeight / 2, yRadius: Self.trackHeight / 2).fill()
        guard isEnabled else { return }
        let knob = NSRect(x: x - Self.knob.width / 2, y: midY - Self.knob.height / 2, width: Self.knob.width, height: Self.knob.height)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.35)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        shadow.set()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: knob, xRadius: Self.knob.height / 2, yRadius: Self.knob.height / 2).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    override func mouseDown(with event: NSEvent) {
        // Taken even when disabled, so that a press on the bar never reaches the video under it.
        guard isEnabled, maximum > 0, let window else { return }
        let startX = convert(event.locationInWindow, from: nil).x
        isTracking = true
        defer { isTracking = false }
        show(value(at: startX))
        report(.pressed(value))
        var moved = false
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let x = convert(next.locationInWindow, from: nil).x
            if !moved, abs(x - startX) >= Self.dragThreshold { moved = true }
            if next.type == .leftMouseUp {
                if moved { show(value(at: x)) }
                report(.released(value, moved: moved))
                return
            }
            guard moved else { continue }
            let target = value(at: x)
            guard target != value else { continue }
            show(target)
            report(.dragged(target))
        }
    }

    private func report(_ phase: SeekPhase) {
        onChange?(phase, maximum / Double(span.length))
    }

    private func show(_ newValue: Double) {
        value = newValue
        displayIfNeeded()
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { "Position" }
    override func accessibilityValue() -> Any? { MediaTime.format(value, showingHoursFor: maximum) }
    override func isAccessibilityEnabled() -> Bool { isEnabled }
}

/// A plain round-ish button with a symbol, for dark controls.
struct PlayerButton: View {
    let symbol: String
    let help: String
    var size: CGFloat = 15
    var isOn = false
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: size + 16, height: size + 14)
                .contentShape(Rectangle())
                .foregroundStyle(isOn ? Color.accentColor : .white)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The mute button with the volume slider beside it.
struct VolumeControl: View {
    let session: PlayerSession

    var body: some View {
        HStack(spacing: 2) {
            PlayerButton(symbol: Self.symbol(session.isMuted ? 0 : session.volume), help: session.isMuted ? "Unmute" : "Mute", size: 13) {
                session.setMuted(!session.isMuted)
            }
            Slider(value: Binding(get: { session.isMuted ? 0 : session.volume }, set: { session.setVolume($0) }), in: 0...100)
                .controlSize(.mini)
                .frame(width: 80)
        }
    }

    static func symbol(_ volume: Double) -> String {
        switch volume {
        case ..<0.5: "speaker.slash.fill"
        case ..<34: "speaker.wave.1.fill"
        case ..<67: "speaker.wave.2.fill"
        default: "speaker.wave.3.fill"
        }
    }
}

/// The speed of playback, as a menu.
struct SpeedMenu: View {
    let model: PlayerModel

    var body: some View {
        Menu {
            ForEach(PlayerModel.speeds, id: \.self) { speed in
                Button {
                    model.changeSpeed(to: speed)
                } label: {
                    if abs(model.session.speed - speed) < 0.001 { Label(Self.label(speed), systemImage: "checkmark") } else { Text(verbatim: Self.label(speed)) }
                }
            }
        } label: {
            Text(verbatim: Self.label(model.session.speed))
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Playback Speed")
    }

    static func label(_ speed: Double) -> String { String(format: "%gx", speed) }
}

/// Audio tracks and subtitles. The button says which are on: the sound when the file has more than one, and
/// the subtitles when it has any. The menu marks them with the system's own checkmarks.
struct TracksMenu: View {
    let model: PlayerModel
    weak var actions: PlayerWindowActions?

    var body: some View {
        let tracks = model.session.tracks
        let audio = tracks.filter { $0.kind == .audio }
        let subtitles = tracks.filter { $0.kind == .sub }
        let audioOn = audio.first { $0.isSelected }
        let subtitleOn = subtitles.first { $0.isSelected }
        Menu {
            if audio.count > 1 {
                Picker("Audio", selection: Binding(
                    get: { audioOn?.id ?? -1 },
                    set: { model.chooseTrack(.audio, id: $0) }
                )) {
                    ForEach(audio) { Text(verbatim: $0.label).tag($0.id) }
                }
                .pickerStyle(.inline)
            }
            Picker("Subtitles", selection: Binding(
                get: { subtitleOn?.id ?? -1 },
                set: { model.chooseTrack(.sub, id: $0 < 0 ? nil : $0) }
            )) {
                Text("Off").tag(-1)
                ForEach(subtitles) { Text(verbatim: $0.label).tag($0.id) }
            }
            .pickerStyle(.inline)
            Divider()
            Button("Add Subtitle File…") { actions?.addSubtitleFile() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: subtitleOn != nil ? "captions.bubble.fill" : "captions.bubble")
                    .font(.system(size: 14, weight: .semibold))
                if let summary = summary(audio: audio.count > 1 ? audioOn : nil, subtitles: subtitles.isEmpty ? nil : subtitleOn, hasSubtitles: !subtitles.isEmpty) {
                    Text(verbatim: summary)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 220, alignment: .leading)
                }
            }
            .foregroundStyle(.white)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: false, vertical: true)
        .help("Audio and Subtitles")
    }

    /// "Single voice, Goblin · Russian": the sound, then the subtitles, each only where there is a choice.
    private func summary(audio: PlayerSession.Track?, subtitles: PlayerSession.Track?, hasSubtitles: Bool) -> String? {
        var parts: [String] = []
        if let audio { parts.append(audio.shortLabel) }
        if hasSubtitles { parts.append(subtitles.map { "CC \($0.shortLabel)" } ?? "CC Off") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: Dialogue Boost

/// The button for Dialogue Boost: lit while it is on, and a panel with the switch and the two sliders.
struct DialogueBoostButton: View {
    @Bindable var model: PlayerModel

    var body: some View {
        let isOn = model.session.dialogueBoost.isOn
        PlayerButton(symbol: isOn ? "person.wave.2.fill" : "person.wave.2", help: "Dialogue Boost (D)", size: 14, isOn: isOn) {
            model.showsDialoguePanel.toggle()
        }
        .popover(isPresented: $model.showsDialoguePanel, arrowEdge: .top) {
            DialogueBoostPanel(session: model.session)
        }
    }
}

/// The switch and the sliders of Dialogue Boost. Every change is heard at once.
struct DialogueBoostPanel: View {
    let session: PlayerSession

    var body: some View {
        let boost = session.dialogueBoost
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Dialogue Boost").font(.system(size: 13, weight: .semibold))
                    Text("Speech you can follow at a low volume").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Toggle("Dialogue Boost", isOn: binding(\.isOn))
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            Group {
                slider("Voice", detail: "Raises speech over music and effects", value: binding(\.voice))
                slider("Even Out Loudness", detail: "Tames shots and explosions, lifts quiet lines", value: binding(\.leveling))
            }
            .disabled(!boost.isOn)
            .opacity(boost.isOn ? 1 : 0.45)
            Text(verbatim: sourceNote)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 290)
    }

    private func slider(_ title: String, detail: String, value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.system(size: 12, weight: .medium))
                Spacer()
                Text(verbatim: "\(Int((value.wrappedValue * 100).rounded()))%")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: 0...1)
                .controlSize(.small)
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func binding<Value>(_ path: WritableKeyPath<DialogueBoost, Value>) -> Binding<Value> {
        Binding(
            get: { session.dialogueBoost[keyPath: path] },
            set: { value in
                var boost = session.dialogueBoost
                boost[keyPath: path] = value
                session.setDialogueBoost(boost)
            }
        )
    }

    /// What the boost can work with in this file.
    private var sourceNote: String {
        guard let count = session.channelCount else { return "Works on the sound as it plays." }
        switch count {
        case 1: return "Mono sound: only the loudness is evened out; there is no music beside the voice to lower."
        case 2: return "Stereo sound: the middle, where voices are mixed, is raised over the sides."
        default: return "Surround sound: the center channel, which carries the voices, is raised and the rest lowered."
        }
    }
}

// MARK: Video controls

/// The bar at the bottom of the video player.
struct VideoControlsView: View {
    @Bindable var model: PlayerModel
    weak var actions: PlayerWindowActions?
    let isFullScreen: Bool
    /// Picture in Picture: the window is small, and the bar keeps only the seek bar, Play and the way back.
    var isMini = false

    var body: some View {
        let session = model.session
        VStack(spacing: 4) {
            SeekBar(model: model)
            if isMini {
                HStack(spacing: 4) {
                    PlayerButton(symbol: session.isPaused || session.isAtEnd ? "play.fill" : "pause.fill", help: "Play or Pause (Space)", size: 16) {
                        session.togglePause()
                    }
                    Spacer(minLength: 8)
                    PlayerButton(symbol: "pip.exit", help: "Back to the Window (⌃⌘P)", size: 13) {
                        actions?.togglePictureInPictureFromControls()
                    }
                }
            } else {
                fullRow
            }
        }
        .padding(.horizontal, isMini ? 10 : 14)
        .padding(.top, isMini ? 8 : 10)
        .padding(.bottom, isMini ? 4 : 6)
        .background(.ultraThinMaterial.opacity(0.92), in: RoundedRectangle(cornerRadius: isMini ? 10 : 14))
        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: isMini ? 10 : 14))
        .environment(\.colorScheme, .dark)
    }

    private var fullRow: some View {
        let session = model.session
        return HStack(spacing: 4) {
                PlayerButton(symbol: "backward.end.fill", help: "Previous File (Page Up)", size: 13, isEnabled: model.canStep) { model.previous() }
                PlayerButton(symbol: session.isPaused || session.isAtEnd ? "play.fill" : "pause.fill", help: "Play or Pause (Space)", size: 18) {
                    session.togglePause()
                }
                PlayerButton(symbol: "forward.end.fill", help: "Next File (Page Down)", size: 13, isEnabled: model.canStep) { model.next() }
                VolumeControl(session: session)
                    .padding(.leading, 8)
                Spacer(minLength: 8)
                if model.flash == nil, let note = statusNote {
                    Text(verbatim: note)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                DialogueBoostButton(model: model)
                SpeedMenu(model: model)
                TracksMenu(model: model, actions: actions)
                    .padding(.leading, 6)
                PlayerButton(
                    symbol: "arrow.left.arrow.right", help: "Convert to Another Format (⇧⌘E)", size: 13,
                    isEnabled: model.current != nil && session.isLoaded
                ) { actions?.convertCurrentFile() }
                    .padding(.trailing, 2)
                PlayerButton(symbol: model.repeatMode == .one ? "repeat.1" : "repeat", help: "Repeat", size: 13, isOn: model.repeatMode != .off) {
                    model.cycleRepeat()
                }
                PlayerButton(symbol: "shuffle", help: "Shuffle", size: 13, isOn: model.shuffles) { model.shuffles.toggle() }
                PlayerButton(symbol: "list.bullet", help: "Playlist (⌥⌘P)", size: 14, isOn: model.showsPlaylist) {
                    model.showsPlaylist.toggle()
                }
                PlayerButton(
                    symbol: "pip.enter", help: "Picture in Picture (⌃⌘P)", size: 13, isEnabled: session.videoSize != nil
                ) { actions?.togglePictureInPictureFromControls() }
                PlayerButton(
                    symbol: isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    help: isFullScreen ? "Exit Full Screen (F)" : "Full Screen (F)", size: 13
                ) { actions?.toggleFullScreenFromControls() }
        }
    }

    /// The playlist position, when there is a playlist.
    private var statusNote: String? {
        guard model.queue.isPlaylist, let index = model.queue.index else { return nil }
        return "\(index + 1) of \(model.queue.items.count)"
    }
}

/// A note in the middle of the window, such as the volume after a turn of the wheel.
struct FlashView: View {
    let model: PlayerModel

    var body: some View {
        if let text = model.flash {
            Text(verbatim: text)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(Color.black.opacity(0.6), in: Capsule())
                .transition(.opacity)
                .allowsHitTesting(false)
        }
    }
}

// MARK: Playlist

/// The playlist: what plays after what. Files are added with the + button or by dropping them on the list,
/// put in order by dragging, and played with a double click.
struct PlaylistView: View {
    @Bindable var model: PlayerModel
    weak var actions: PlayerWindowActions?
    /// The video player lays the list over the picture, the audio player under the controls.
    var isOverlay = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("Playlist").font(.system(size: 13, weight: .semibold))
                if model.queue.items.count > 1 {
                    Text(verbatim: "\(model.queue.items.count)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.shuffles.toggle() } label: {
                    Image(systemName: "shuffle").foregroundStyle(model.shuffles ? Color.accentColor : .primary)
                }
                .buttonStyle(.borderless)
                .help(model.shuffles ? "Shuffle is on" : "Shuffle")
                Button { model.cycleRepeat() } label: {
                    Image(systemName: model.repeatMode == .one ? "repeat.1" : "repeat")
                        .foregroundStyle(model.repeatMode == .off ? .primary : Color.accentColor)
                }
                .buttonStyle(.borderless)
                .help(repeatHelp)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            Divider()
            List(selection: $model.selection) {
                ForEach(Array(model.queue.items.enumerated()), id: \.element) { position, url in
                    PlaylistRow(url: url, isCurrent: position == model.queue.index, isPlaying: !model.session.isPaused)
                        .tag(url)
                }
                .onMove { model.move(from: $0, to: $1) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: URL.self) { urls in
                Button("Play") { play(urls) }.disabled(urls.count != 1)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(urls)) }
                Divider()
                Button("Remove from Playlist") { model.remove(urls) }
            } primaryAction: { urls in
                play(urls)
            }
            .onDeleteCommand { model.remove(model.selection) }
            .overlay {
                if model.queue.items.count <= 1 {
                    Text("Drop files here or press + to play them one after another. Until then, Next and Previous go through the folder.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(20)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .allowsHitTesting(false)
                }
            }
            Divider()
            HStack(spacing: 2) {
                Button { actions?.addFilesToPlaylist() } label: { Image(systemName: "plus").frame(width: 22, height: 18) }
                    .help("Add Files…")
                Button { model.remove(model.selection) } label: { Image(systemName: "minus").frame(width: 22, height: 18) }
                    .help("Remove from Playlist")
                    .disabled(model.selection.isEmpty)
                Spacer()
                Button("Clear") { model.clearPlaylist() }
                    .disabled(model.queue.items.count <= 1)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        // Over the video the list runs the whole height of the window, up under the transparent title bar;
        // its rows keep below the bar.
        .background {
            if isOverlay { Rectangle().fill(.ultraThickMaterial).ignoresSafeArea() }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            Self.loadURLs(providers) { model.add($0) }
            return true
        }
    }

    private var repeatHelp: String {
        switch model.repeatMode {
        case .off: "Repeat"
        case .all: "Repeating the playlist"
        case .one: "Repeating this file"
        }
    }

    private func play(_ urls: Set<URL>) {
        guard urls.count == 1, let url = urls.first, let position = model.queue.items.firstIndex(of: url) else { return }
        model.play(at: position)
    }

    /// File URLs from a drop, in the order they came, handed over on the main thread.
    static func loadURLs(_ providers: [NSItemProvider], then deliver: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        let collector = URLCollector(count: providers.count)
        for (index, provider) in providers.enumerated() {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                collector.set(url, at: index)
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let urls = collector.urls
            MainActor.assumeIsolated { deliver(urls) }
        }
    }
}

private final class URLCollector: @unchecked Sendable {
    private var slots: [URL?]
    private let lock = NSLock()
    init(count: Int) { slots = Array(repeating: nil, count: count) }
    func set(_ url: URL?, at index: Int) {
        lock.lock()
        slots[index] = url
        lock.unlock()
    }
    var urls: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return slots.compactMap { $0 }
    }
}

struct PlaylistRow: View {
    let url: URL
    let isCurrent: Bool
    let isPlaying: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                .font(.system(size: 10))
                .foregroundStyle(Color.accentColor)
                .opacity(isCurrent ? 1 : 0)
                .frame(width: 14)
            Text(verbatim: url.deletingPathExtension().lastPathComponent)
                .font(.system(size: 12, weight: isCurrent ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Text(verbatim: url.pathExtension.uppercased())
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .help(url.path(percentEncoded: false))
    }
}

/// A panel that explains why nothing is playing.
struct PlayerMessageView: View {
    let symbol: String
    let title: String
    let detail: String?
    var buttonTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 34, weight: .light))
            Text(verbatim: title).font(.system(size: 15, weight: .semibold))
            if let detail {
                Text(verbatim: detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }
            if let buttonTitle, let action {
                Button(buttonTitle, action: action).padding(.top, 4)
            }
        }
        .foregroundStyle(.white)
        .padding(24)
        .environment(\.colorScheme, .dark)
    }
}
