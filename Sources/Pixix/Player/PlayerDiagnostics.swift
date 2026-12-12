import AppKit
import PixixMedia

/// Scripted scenarios for the players, run with `--snapshot out.png --demo <name> movie.mp4`. Each prints what
/// happened and calls `done` when the window is ready to be photographed. The run plays no sound.
///
/// `video` plays for a moment and prints the state; `video-keys` presses Space, the arrows, `.` and `]` and
/// prints what each did; `video-folder` steps through the folder with Next; `video-playlist` adds the other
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
                done()
            }
        case "video-keys":
            let presses: [(String, UInt16, NSEvent.ModifierFlags)] = [
                ("Space", 49, []), ("Space", 49, []), ("→", 124, []), ("⇧→", 124, .shift), ("←", 123, []),
                ("↓", 125, []), ("↓", 125, []), ("M", 46, []), ("]", 30, []), (".", 47, []), ("Home", 115, []),
            ]
            func press(_ index: Int) {
                guard index < presses.count else { return done() }
                let (label, code, modifiers) = presses[index]
                send(keyCode: code, modifiers: modifiers)
                after(0.5) { [self] in
                    print(String(format: "%@ → %@ at %.2f s, volume %.0f%@, speed %gx", label,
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
        case "video-crash", "audio-crash":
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
        if !session.metadata.isEmpty {
            print("metadata: \(session.metadata.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", "))")
        }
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
