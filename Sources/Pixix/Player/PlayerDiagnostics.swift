import AppKit
import PixixMedia

/// Scripted scenarios for the players, run with `--snapshot out.png --demo <name> movie.mp4`. Each prints what
/// happened and calls `done` when the window is ready to be photographed. The run plays no sound.
///
/// `video` plays for a moment and prints the state; `video-keys` presses Space, the arrows with and without ⌥,
/// `.` and `]` and prints what each did; `video-seekbar` clicks the controls and the seek bar and drags it, and
/// prints whether anything paused and how evenly the frames came after; `video-misses` clicks where the controls
/// and the playlist have no button; `video-folder` steps through the folder with Next; `video-playlist` adds the other
/// videos of the folder to the playlist, shows it and plays on through it; `video-crash` kills the player
/// service and starts again where it was.
extension PlayerWindowController {
    func runDemoScript(_ name: String, done: @escaping @MainActor () -> Void) {
        let after = { (delay: Double, step: @escaping @MainActor () -> Void) in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(step) }
        }
        switch name {
        case "video", "audio":
            after(1.2) { [self] in
                printState("after 1.2 s")
                guard model.kind == .audio, let frame = session.currentFrame() else { return done() }
                // macOS asks Now Playing's artwork for its picture off the main thread; ask it the same way.
                let artwork = NowPlaying.artwork(frame)
                DispatchQueue.global().async {
                    let size = artwork.image(at: CGSize(width: 300, height: 300))?.size ?? .zero
                    DispatchQueue.main.async {
                        print("artwork asked for off the main thread: \(Int(size.width))×\(Int(size.height))")
                        done()
                    }
                }
            }
        case "video-keys":
            let presses: [(String, UInt16, NSEvent.ModifierFlags)] = [
                ("Space", 49, []), ("→ paused", 124, []), ("⌥→ paused", 124, .option), ("⌥→ paused", 124, .option),
                ("⌥← paused", 123, .option), ("Space", 49, []), ("→", 124, []), ("⌥→ playing", 124, .option),
                ("Space", 49, []), ("⇧→", 124, .shift), ("←", 123, []),
                ("↓", 125, []), ("↓", 125, []), ("M", 46, []), ("]", 30, []), (".", 47, []), ("Home", 115, []),
            ]
            func press(_ index: Int) {
                guard index < presses.count else { return done() }
                let (label, code, modifiers) = presses[index]
                send(keyCode: code, modifiers: modifiers)
                after(0.5) { [self] in
                    print(String(format: "%@ → %@ at %.3f s, volume %.0f%@, speed %gx", label,
                                 session.isPaused ? "paused" : "playing", session.position, session.volume,
                                 session.isMuted ? " (muted)" : "", session.speed))
                    press(index + 1)
                }
            }
            after(0.8) { press(0) }
        case "video-folder", "audio-folder":
            after(0.8) { [self] in
                print("playing \(model.current?.lastPathComponent ?? "-")")
                model.next()
                after(0.8) { [self] in
                    print("after Next: \(model.current?.lastPathComponent ?? "-"), playlist of \(model.queue.items.count)")
                    model.previous()
                    after(0.8) { [self] in
                        print("after Previous: \(model.current?.lastPathComponent ?? "-")")
                        done()
                    }
                }
            }
        case "video-playlist", "audio-playlist":
            after(0.8) { [self] in
                guard let current = model.current else { return done() }
                let others = FolderBrowser.list(folder: current.deletingLastPathComponent(), order: .name, descending: false) {
                    self.model.kind.matches($0)
                }.filter { $0 != current }
                model.add(others)
                model.showsPlaylist = true
                print("playlist: \(model.queue.items.map(\.lastPathComponent).joined(separator: ", "))")
                model.next()
                after(0.6) { [self] in
                    print("after Next: \(model.current?.lastPathComponent ?? "-")")
                    // Play to the end of the file: the next one must follow by itself.
                    if session.duration > 0 { session.seek(to: max(0, session.duration - 0.3)) }
                    after(1.6) { [self] in
                        print("after the end of a file: \(model.current?.lastPathComponent ?? "-")")
                        model.repeatMode = .all
                        model.shuffles = true
                        print("shuffled order from here: \(shuffledOrder().joined(separator: ", "))")
                        printState("playlist")
                        done()
                    }
                }
            }
        case "video-seekbar":
            // The seek bar as a hand uses it: four clicks in a row on the bar and a drag along it, then the frames that follow, which must come
            // evenly from where the drag let go. Run it on a long file with keyframes far apart.
            guard let video = self as? VideoPlayerWindowController, let window = video.window else { return done() }
            after(1.0) { [self] in
                video.revealControlsForDiagnostics()
                window.contentView?.layoutSubtreeIfNeeded()
                guard let bar = video.seekBarFrameForDiagnostics() else {
                    print("no seek bar")
                    return done()
                }
                let hit = window.contentView?.hitTest(NSPoint(x: bar.midX, y: bar.midY))
                print("the bar's middle belongs to \(hit.map { String(describing: type(of: $0)) } ?? "nothing")")
                let x = { (share: Double) in bar.minX + bar.width * share }
                let shares = [0.2, 0.7, 0.4, 0.55]
                @MainActor func finish() {
                    // A drag from a quarter to a third, then the frames after it.
                    sendDrag(from: NSPoint(x: x(0.25), y: bar.midY), to: NSPoint(x: x(0.33), y: bar.midY))
                    print(String(format: "drag to 33%% → %@ at %.2f s, the bar %@", session.isPaused ? "paused" : "playing",
                                 session.position, model.scrubPosition == nil ? "let go" : "still held"))
                    let start = session.position
                    FrameRouter.shared.startCounting(player: session.id)
                    after(3.0) { [self] in
                        let times = FrameRouter.shared.stopCounting(player: session.id)
                        let gaps = zip(times.dropFirst(), times).map { ($0 - $1) * 1000 }
                        let nominal = 1000 / (session.frameRate ?? 60)
                        // The seek itself is the first gap; what matters is what comes after it.
                        let after = gaps.drop { $0 > nominal * 1.5 }.dropFirst()
                        print(String(format: "%d frames in the 3 s after the drag from %.2f s; first gap %.0f ms, then %d gaps over 1.5 frames, longest %.1f ms",
                                     times.count, start, gaps.first ?? 0, after.filter { $0 > nominal * 1.5 }.count, after.max() ?? 0))
                        if ProcessInfo.processInfo.environment["PIXIX_FRAME_GAPS"] != nil, let first = times.first {
                            print("frames, ms from the release: " + times.enumerated().compactMap { index, time in
                                index == 0 || (time - times[index - 1]) * 1000 > nominal * 1.5 ? String(format: "%.0f", (time - first) * 1000) : nil
                            }.joined(separator: " "))
                        }
                        printState("after the drag")
                        done()
                    }
                }
                @MainActor func click(_ index: Int) {
                    guard index < shares.count else { return finish() }
                    sendClick(at: NSPoint(x: x(shares[index]), y: bar.midY))
                    after(0.3) { [self] in
                        print(String(format: "click on %.0f%% of the bar → %@ at %.2f s", shares[index] * 100,
                                     session.isPaused ? "paused" : "playing", session.position))
                        if session.isPaused { session.setPaused(false) }
                        click(index + 1)
                    }
                }
                click(0)
            }
        case "video-misses":
            // Clicks that miss every button of the controls and the playlist, which must do nothing, in the window
            // and in Picture in Picture; then Play and the video itself, which must pause.
            guard let video = self as? VideoPlayerWindowController else { return done() }
            @MainActor func run(_ places: [(String, NSPoint, Bool)], then next: @escaping @MainActor () -> Void) {
                guard let (label, point, pauses) = places.first else { return next() }
                // A button takes the first click, and only through the window.
                if label == "Play" { sendClick(at: point) } else { pressView(at: point) }
                after(NSEvent.doubleClickInterval + 0.2) { [self] in
                    let right = session.isPaused == pauses
                    print("\(right ? "ok" : "WRONG"): click on \(label) → \(session.isPaused ? "paused" : "playing")")
                    session.setPaused(false)
                    after(0.1) { run(Array(places.dropFirst()), then: next) }
                }
            }
            after(1.0) { [self] in
                video.revealControlsForDiagnostics()
                model.showsPlaylist = true
                after(0.4) { [self] in
                    let (bar, list) = video.panelFramesForDiagnostics()
                    run([
                        ("the empty middle of the controls", NSPoint(x: bar.midX, y: bar.minY + 21), false),
                        ("the gap under the seek bar", NSPoint(x: bar.midX, y: bar.minY + 39), false),
                        ("the left edge of the controls", NSPoint(x: bar.minX + 4, y: bar.midY), false),
                        ("the bottom edge of the controls", NSPoint(x: bar.midX, y: bar.minY + 2), false),
                        ("the heading of the playlist", NSPoint(x: list.midX, y: list.maxY - 50), false),
                        ("the foot of the playlist", NSPoint(x: list.midX, y: list.minY + 14), false),
                        ("Play", NSPoint(x: bar.minX + 64, y: bar.minY + 22), true),
                        ("the video", NSPoint(x: bar.midX, y: bar.maxY + 100), true),
                    ]) { [self] in
                        video.togglePictureInPicture(nil)
                        after(0.6) {
                            let bar = video.panelFramesForDiagnostics().controls
                            run([
                                ("the controls of Picture in Picture", NSPoint(x: bar.midX, y: bar.minY + 18), false),
                                ("the video of Picture in Picture", NSPoint(x: bar.midX, y: bar.maxY + 40), true),
                            ], then: done)
                        }
                    }
                }
            }
        case "video-smooth":
            // Counts the frames that reach the window over five seconds of playback and how evenly they come.
            after(1.0) { [self] in
                FrameRouter.shared.startCounting(player: session.id)
                let start = session.position
                after(5.0) { [self] in
                    let times = FrameRouter.shared.stopCounting(player: session.id)
                    let played = session.position - start
                    let gaps = zip(times.dropFirst(), times).map { ($0 - $1) * 1000 }.sorted()
                    let expected = (session.frameRate ?? 0) * played
                    if gaps.isEmpty {
                        print("no frames arrived")
                    } else {
                        let nominal = 1000 / (session.frameRate ?? 60)
                        let late = gaps.filter { $0 > nominal * 1.5 }.count
                        print(String(format: "%d frames in %.2f s of video at %.3g fps (%.0f expected); gaps ms: median %.1f, 95%% %.1f, max %.1f; %d gaps over 1.5 frames",
                                     times.count, played, session.frameRate ?? 0, expected, gaps[gaps.count / 2],
                                     gaps[min(gaps.count - 1, gaps.count * 95 / 100)], gaps.last!, late))
                    }
                    printState("after")
                    done()
                }
            }
        case "video-pip":
            // Picture in Picture: the window small and floating, then back as it was, then small again for the
            // picture. The window stays out of sight, as every scripted window does.
            guard let video = self as? VideoPlayerWindowController, let window = video.window else { return done() }
            func describe(_ label: String) {
                let size = window.contentLayoutRect.size
                let buttons = window.standardWindowButton(.closeButton)?.isHidden == true ? "hidden" : "shown"
                print("\(label): \(Int(size.width))×\(Int(size.height)), level \(window.level.rawValue), on every space \(window.collectionBehavior.contains(.canJoinAllSpaces)), over full screen \(window.collectionBehavior.contains(.fullScreenAuxiliary)), title buttons \(buttons), playlist \(model.showsPlaylist), subtitles at \(session.subtitlePosition)%")
            }
            after(1.0) { [self] in
                model.showsPlaylist = true
                describe("window")
                video.togglePictureInPicture(nil)
                after(0.6) { [self] in
                    describe("Picture in Picture")
                    print("menu says \"\(video.contextMenu()?.items.first { $0.action == #selector(VideoPlayerWindowController.togglePictureInPicture(_:)) }?.title ?? "-")\", playing \(!session.isPaused)")
                    video.togglePictureInPicture(nil)
                    after(0.6) { [self] in
                        describe("back")
                        video.togglePictureInPicture(nil)
                        session.setPaused(true)
                        after(0.6) { done() }
                    }
                }
            }
        case "video-languages":
            // Opens the file again with each setting of Settings › Video and prints what mpv chose, then switches
            // the sound the way the menu does. Settings themselves are not touched.
            let cases: [(String, TrackLanguages)] = [
                ("as the file says", TrackLanguages()),
                ("English sound, Russian subtitles", TrackLanguages(audio: "en", subtitles: .language("ru"))),
                ("Russian sound, Russian subtitles", TrackLanguages(audio: "ru", subtitles: .language("ru"))),
                ("the same, also with matching sound", TrackLanguages(audio: "ru", subtitles: .language("ru"), subtitlesWithMatchingAudio: true)),
                ("English sound, subtitles off", TrackLanguages(audio: "en", subtitles: .off)),
                ("a language the file lacks", TrackLanguages(audio: "ja", subtitles: .language("ja"))),
            ]
            func chosen() -> String {
                let tracks = session.tracks
                let audio = tracks.first { $0.kind == .audio && $0.isSelected }
                let sub = tracks.first { $0.kind == .sub && $0.isSelected }
                return "audio \(audio.map { "#\($0.id) \($0.label)" } ?? "none"), subtitles \(sub.map { "#\($0.id) \($0.label)" } ?? "off")"
            }
            func run(_ index: Int) {
                guard index < cases.count, let url = model.current else {
                    if let other = session.tracks.first(where: { $0.kind == .audio && !$0.isSelected }) {
                        model.chooseTrack(.audio, id: other.id)
                        after(0.6) { [self] in
                            print("chose audio #\(other.id): \(chosen()); note \"\(model.flash ?? "-")\"")
                            // Paused, the controls stay up for the picture, with what the tracks button says.
                            session.setPaused(true)
                            after(0.4) { done() }
                        }
                    } else {
                        done()
                    }
                    return
                }
                session.load(url, languages: cases[index].1)
                after(0.9) { [self] in
                    print("\(cases[index].0): \(chosen())")
                    run(index + 1)
                }
            }
            after(0.9) { run(0) }
        case "video-subtitles":
            // Where the subtitles stand with the controls up and with them gone; the picture is of a pause.
            guard let video = self as? VideoPlayerWindowController else { return done() }
            after(0.6) { [self] in
                print("controls up while playing: \(model.showsControls), subtitles at \(session.subtitlePosition)%")
                // The controls go after two and a half seconds of playing.
                after(3.2) { [self] in
                    print("controls up after a while: \(model.showsControls), subtitles at \(session.subtitlePosition)%")
                    session.setPaused(true)
                    after(0.6) { [self] in
                        video.updateSubtitlePosition()
                        print("paused, controls up: \(model.showsControls), subtitles at \(session.subtitlePosition)%")
                        after(0.5) { done() }
                    }
                }
            }
        case "video-menu":
            guard let video = self as? VideoPlayerWindowController else { return done() }
            after(1.0) {
                guard let menu = video.contextMenu() else {
                    print("no menu")
                    return done()
                }
                func list(_ menu: NSMenu, indent: String) {
                    menu.update()
                    for item in menu.items {
                        if item.isSeparatorItem { print("\(indent)—"); continue }
                        let key = item.keyEquivalent.isEmpty ? "" : "  [\(KeyCombo.symbols(for: item.keyEquivalentModifierMask))\(item.keyEquivalent.uppercased())]"
                        print("\(indent)\(item.state == .on ? "✓ " : "")\(item.title)\(item.isEnabled ? "" : " (off)")\(key)")
                        if let submenu = item.submenu { list(submenu, indent: indent + "    ") }
                    }
                }
                print("while \(video.session.isPaused ? "paused" : "playing"):")
                list(menu, indent: "  ")
                // The menu bar's commands, asked the way AppKit asks the window in front.
                let validator: NSMenuItemValidation = video
                for title in ["File", "Playback"] {
                    guard let items = NSApp.mainMenu?.item(withTitle: title)?.submenu?.items else { continue }
                    let shown = items.filter { !$0.isSeparatorItem && $0.action.map { video.responds(to: $0) } == true }.map { item in
                        validator.validateMenuItem(item) ? item.title : "[\(item.title)]"
                    }
                    print("\(title): \(shown.joined(separator: ", "))")
                }
                done()
            }
        case "video-dialogue":
            runDialogueScript(done: done)
        case "video-convert", "audio-convert":
            after(0.8) { [self] in runConversionScript(done: done) }
        case "video-crash", "audio-crash":
            // The boost on before the crash must come back with the player.
            if model.kind == .video { session.setDialogueBoost(DialogueBoost(isOn: true, voice: 0.8)) }
            after(1.0) { [self] in
                printState("before")
                guard let pid = PlayerConnection.shared.servicePID else {
                    print("no service process")
                    return done()
                }
                print("killing the player service, pid \(pid)")
                kill(pid, SIGKILL)
                after(1.0) { [self] in
                    print("crashed: \(session.serviceCrashed)")
                    after(0.1) { [self] in
                        restartAfterCrash()
                        // launchd starts a service again no sooner than ten seconds after it last started.
                        after(12.0) { [self] in
                            print("service now pid \(PlayerConnection.shared.servicePID.map(String.init) ?? "-"), crashed: \(session.serviceCrashed)")
                            if model.kind == .video {
                                print("dialogue boost in mpv's filters: \(session.dialogueGraph?.contains("mlev=1.8000") == true ? "yes, voice 80%" : "no")")
                            }
                            printState("after starting again")
                            done()
                        }
                    }
                }
            }
        default:
            print("unknown scenario \(name)")
            done()
        }
    }

    /// Opens Convert and makes every format the file can become, through the dialog's own model, into a
    /// `converted` folder beside the file. One run is stopped halfway, which must leave nothing behind. The
    /// snapshot is of the dialog, set up for a part of the file.
    private func runConversionScript(done: @escaping @MainActor () -> Void) {
        let after = { (delay: Double, step: @escaping @MainActor () -> Void) in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(step) }
        }
        convertCurrentFile()
        guard let convert = conversion, let source = model.current else {
            print("no Convert dialog: \(ConversionJob.converterURL == nil ? "the app has no ffmpeg" : "nothing playing")")
            return done()
        }
        let folder = source.deletingLastPathComponent().appendingPathComponent("converted", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let formats = convert.formats.video + convert.formats.audio
        print("formats: \(formats.map(\.rawValue).joined(separator: ", "))")

        func wait(_ then: @escaping @MainActor () -> Void) {
            if convert.isRunning { after(0.1) { wait(then) } } else { then() }
        }
        func leftovers() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(".") && $0.contains(".converting-") }
        }
        func run(_ index: Int) {
            guard index < formats.count else { return stopHalfway() }
            let format = formats[index]
            convert.settings.format = format
            convert.settings.quality = .medium
            convert.settings.maxHeight = convert.heights.last
            convert.settings.gifWidth = 320
            // The first run takes a part of the file, from a second in to a second before the end.
            convert.startText = index == 0 ? "0:01" : ""
            convert.endText = index == 0 ? ConvertView.time(max(1.5, convert.sourceDuration - 1)) : ""
            let started = Date()
            convert.start(output: folder.appendingPathComponent("\(format.rawValue).\(convert.fileExtension)"), replacing: true)
            wait {
                let seconds = Date().timeIntervalSince(started)
                switch convert.stage {
                case let .finished(url):
                    print(String(format: "%@ → %@, %@, %.1f s, progress %@", format.rawValue, url.lastPathComponent,
                                 ConvertView.size(of: url), seconds, convert.written > 0 ? "reported" : "silent"))
                case let .failed(message):
                    print("\(format.rawValue) failed: \(message)")
                default:
                    print("\(format.rawValue) ended as \(convert.stage)")
                }
                run(index + 1)
            }
        }
        func stopHalfway() {
            convert.settings.format = formats.contains(.webmVP9) ? .webmVP9 : .flac
            convert.startText = ""
            convert.endText = ""
            convert.start(output: folder.appendingPathComponent("stopped.\(convert.fileExtension)"), replacing: true)
            // At once: the sample files take a tenth of a second to convert whole.
            after(0.01) {
                convert.cancel()
                wait {
                    let stopped = FileManager.default.fileExists(atPath: folder.appendingPathComponent("stopped.\(convert.fileExtension)").path)
                    print("stopped: back to \(convert.stage), result \(stopped ? "left behind" : "gone"), unfinished files \(leftovers().count)")
                    // The snapshot is of the settings, with the trim filled in and the options of a format that has many.
                    convert.settings.format = formats.contains(.mp4H264) ? .mp4H264 : .m4aAAC
                    convert.settings.maxHeight = nil
                    convert.startText = "0:01"
                    convert.endText = ConvertView.time(max(1.5, convert.sourceDuration - 1))
                    after(0.3) { done() }
                }
            }
        }
        run(0)
    }

    /// Dialogue Boost turned on, its sliders moved, a seek, off and on again, with what mpv has in its filter list
    /// at each step. Nothing may reload the file: the position goes on from step to step. The snapshot is of
    /// the panel, opened from the button, while paused.
    private func runDialogueScript(done: @escaping @MainActor () -> Void) {
        let after = { (delay: Double, step: @escaping @MainActor () -> Void) in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(step) }
        }
        func values(_ graph: String?) -> String {
            guard let graph else { return "not in the filters" }
            // The values the sliders move, as the graph string carries them.
            return ["mlev", "slev", "g", "threshold", "ratio", "makeup"].compactMap { name in
                let pattern = try? Regex<(Substring, Substring)>("[:=]\(name)=([0-9.]+)")
                return pattern.flatMap { graph.firstMatch(of: $0) }.map { "\(name) \($0.1)" }
            }.joined(separator: ", ")
        }
        func report(_ label: String) {
            let boost = session.dialogueBoost
            print(String(format: "%@: %@, voice %.2f, leveling %.2f, at %.2f s %@; mpv: %@; failed commands %d",
                         label, boost.isOn ? "on" : "off", boost.voice, boost.leveling, session.position,
                         session.isPaused ? "paused" : "playing", values(session.dialogueGraph), session.failedCommands.count))
        }
        func set(_ change: (inout DialogueBoost) -> Void) {
            var boost = session.dialogueBoost
            change(&boost)
            session.setDialogueBoost(boost)
        }
        after(0.8) { [self] in
            print("sound: \(session.channels ?? "-"), \(session.channelCount.map(String.init) ?? "-") channels, \(session.audioCodec ?? "-")")
            report("before")
            send(keyCode: 2, modifiers: [])
            after(0.6) { [self] in
                report("D pressed")
                set { $0.voice = 1 }
                after(0.3) { [self] in
                    report("voice to 100%, live")
                    after(1.2) { [self] in
                        report("a second later, written to the filter")
                        set { $0.leveling = 1 }
                        session.seek(to: 0.2)
                        after(0.6) { [self] in
                            report("leveling to 100% and a seek at once")
                            set { $0.leveling = 0; $0.voice = 0 }
                            after(1.3) { [self] in
                                report("both to 0%")
                                send(keyCode: 2, modifiers: [])
                                after(0.6) { [self] in
                                    report("D again")
                                    set { $0 = DialogueBoost(isOn: true) }
                                    after(0.6) { [self] in
                                        report("on at the middle")
                                        if !session.failedCommands.isEmpty {
                                            print("mpv said: \(session.failedCommands.joined(separator: "; "))")
                                        }
                                        session.setPaused(true)
                                        model.showsDialoguePanel = true
                                        after(0.8) { done() }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// What Next would play, without leaving the current file for good: for printing a shuffle.
    private func shuffledOrder() -> [String] {
        var copy = model.queue
        return (0..<copy.items.count).compactMap { _ in copy.next()?.lastPathComponent }
    }

    func printState(_ label: String) {
        let size = session.videoSize.map { "\(Int($0.width))×\(Int($0.height))" } ?? "no picture"
        let tracks = session.tracks.map { "\($0.kind.rawValue)#\($0.id)\($0.isSelected ? "*" : "")\($0.codec.map { " \($0)" } ?? "")" }
        print(String(format: "%@: %@ %@ at %.2f of %.2f s, %@, %@, format %@, video %@, audio %@",
                     label, model.current?.lastPathComponent ?? "-", session.isPaused ? "paused" : "playing",
                     session.position, session.duration, size, tracks.joined(separator: " "),
                     session.fileFormat ?? "-", session.videoCodec ?? "-", session.audioCodec ?? "-"))
        if let failure = session.failure { print("failure: \(failure)") }
        // What the Audio and Subtitles menu calls each track.
        for track in session.tracks where track.kind != .video { print("  \(track.kind.rawValue)#\(track.id): \(track.label)") }
        if !session.metadata.isEmpty {
            print("metadata: \(session.metadata.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", "))")
        }
    }

    /// A click as the window gets it from the hand: the release waits in the queue, for a control that tracks
    /// the mouse in a loop of its own to take.
    private func sendClick(at point: NSPoint) {
        guard let window else { return }
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
        NSApp.postEvent(up, atStart: false)
        window.sendEvent(down)
    }

    /// A click given to the view under the point itself. A scripted window is never the key one, and in such a
    /// window AppKit drops a press on a view that does not accept the first click, as the controls do not.
    private func pressView(at point: NSPoint) {
        guard let window, let content = window.contentView,
              let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point) else { return }
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        guard let down = event(.leftMouseDown) else { return }
        hit.mouseDown(with: down)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            MainActor.assumeIsolated { if let up = event(.leftMouseUp) { hit.mouseUp(with: up) } }
        }
    }

    /// A press, a few moves and a release, queued for the bar's tracking loop.
    private func sendDrag(from start: NSPoint, to end: NSPoint) {
        guard let window else { return }
        func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        for step in 1...5 {
            let share = Double(step) / 5
            let point = NSPoint(x: start.x + (end.x - start.x) * share, y: start.y)
            if let drag = event(.leftMouseDragged, point) { NSApp.postEvent(drag, atStart: false) }
        }
        guard let down = event(.leftMouseDown, start), let up = event(.leftMouseUp, end) else { return }
        NSApp.postEvent(up, atStart: false)
        window.sendEvent(down)
    }

    private func send(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        guard let window, let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: keyCode
        ) else { return }
        window.sendEvent(event)
    }
}
