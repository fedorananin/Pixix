import CPlayer
import CoreGraphics
import Foundation
import IOSurface
import PixixMedia
import os

/// What the service does, for Console and `log show --predicate 'subsystem == "me.fedorananin.pixix.player"'`.
let log = Logger(subsystem: "me.fedorananin.pixix.player", category: "player")

/// libmpv's functions, once loaded.
private var mpvAPI: PixixMpv { pixix_mpv_api().pointee }

private func mpvError(_ code: Int32) -> String {
    mpvAPI.error_string(code).map { String(cString: $0) } ?? "error \(code)"
}

/// One mpv instance with the surfaces it draws into.
///
/// mpv's OpenGL renderer draws each frame into one of three IOSurfaces the app was given, in turn, skipping
/// any the window server is still showing. The app puts the surface on screen as the contents of a layer, so a
/// frame crosses the process boundary without being copied.
final class Player: @unchecked Sendable {
    let id: Int
    private let client: PlayerClientProtocol
    private var mpv: OpaquePointer?
    private var render: OpaquePointer?
    private var gl: OpaquePointer?

    /// mpv's events are read here, one at a time.
    private let eventQueue: DispatchQueue
    /// Everything that touches OpenGL or the surfaces happens here.
    private let renderQueue: DispatchQueue

    private struct Target {
        let surface: IOSurface
        let framebuffer: UInt32
        let texture: UInt32
    }
    private var targets: [Target] = []
    private var size = (width: 0, height: 0)
    private var generation = 0
    private var nextTarget = 0
    private var closed = false

    /// The playback position is reported a few times a second, not with every frame.
    private var lastTimeSent = Date.distantPast
    private var pendingTime: PlayerValue?

    private static let observed: [String] = [
        "time-pos", "duration", "pause", "eof-reached", "idle-active", "volume", "mute", "speed", "loop-file",
        "dwidth", "dheight", "video-params/rotate", "track-list", "metadata", "media-title", "chapter-list",
        "aid", "sid", "vid", "seekable", "file-format", "video-codec", "audio-codec-name", "audio-params",
        "video-params", "container-fps", "path", "sub-delay", "audio-delay", "ab-loop-a", "ab-loop-b", "af",
    ]

    init(id: Int, client: PlayerClientProtocol) {
        self.id = id
        self.client = client
        eventQueue = DispatchQueue(label: "player \(id) events")
        renderQueue = DispatchQueue(label: "player \(id) rendering", qos: .userInteractive)
    }

    /// Creates mpv with the app's options on top of the service's own. Returns why it failed, or nil.
    ///
    /// mpv is made on a thread of the highest priority, because every thread it starts takes the priority of the
    /// thread that started it, and its clock lives in those threads' timed waits. The service plays on its own,
    /// between messages from the app, and macOS lets the timers of a process like that fire up to a tenth of a
    /// second late to save power, but not those of a user-interactive thread. Made on the XPC queue, mpv woke too
    /// late for frame after frame, found them overdue and dropped them, and video played at a stuttering 10 to 30
    /// frames a second whatever its own rate.
    func start(options: [String: String]) -> String? {
        var failure: String?
        let finished = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            failure = startHere(options: options)
            finished.signal()
        }
        thread.qualityOfService = .userInteractive
        thread.start()
        finished.wait()
        return failure
    }

    private func startHere(options: [String: String]) -> String? {
        if let error = Self.loadLibrary() { return error }
        guard let handle = mpvAPI.create() else { return "mpv could not be created." }
        mpv = handle
        let defaults: [(String, String)] = [
            ("vo", "libmpv"),
            ("hwdec", "auto-safe"),
            ("keep-open", "yes"),
            ("idle", "yes"),
            ("osd-level", "0"),
            ("input-default-bindings", "no"),
            ("input-vo-keyboard", "no"),
            ("terminal", "no"),
            ("config", "no"),
            ("load-scripts", "no"),
            ("sub-auto", "fuzzy"),
            ("audio-file-auto", "no"),
            ("audio-client-name", "Pixix"),
            ("screenshot-format", "png"),
            ("hr-seek", "yes"),
            ("cover-art-auto", "exact"),
        ]
        for (name, value) in defaults where options[name] == nil {
            _ = mpvAPI.set_option_string(handle, name, value)
        }
        for (name, value) in options {
            if mpvAPI.set_option_string(handle, name, value) < 0 {
                send(.failure("mpv does not take the option \(name)=\(value)."))
            }
        }
        log.info("player \(self.id) starting")
        let initialized = mpvAPI.initialize(handle)
        guard initialized >= 0 else { return "mpv did not start: \(mpvError(initialized))." }
        for name in Self.observed {
            _ = mpvAPI.observe_property(handle, 0, name, MPV_FORMAT_NODE)
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        mpvAPI.set_wakeup_callback(handle, { context in
            guard let context else { return }
            let player = Unmanaged<Player>.fromOpaque(context).takeUnretainedValue()
            player.eventQueue.async { player.readEvents() }
        }, context)

        var failure: String?
        renderQueue.sync {
            guard let gl = pixix_gl_create() else {
                failure = "OpenGL is not available."
                return
            }
            self.gl = gl
            pixix_gl_begin(gl)
            defer { pixix_gl_end(gl) }
            var initParameters = mpv_opengl_init_params(
                get_proc_address: { pixix_gl_get_proc_address($0, $1) }, get_proc_address_ctx: nil
            )
            let apiType = strdup("opengl")
            defer { free(apiType) }
            var result: Int32 = 0
            withUnsafeMutablePointer(to: &initParameters) { initPointer in
                var parameters = [
                    mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: UnsafeMutableRawPointer(apiType)),
                    mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, data: UnsafeMutableRawPointer(initPointer)),
                    mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                ]
                var created: OpaquePointer?
                result = mpvAPI.render_context_create(&created, handle, &parameters)
                render = created
            }
            guard result >= 0, let render else {
                failure = "mpv could not draw with OpenGL: \(mpvError(result))."
                return
            }
            mpvAPI.render_context_set_update_callback(render, { context in
                guard let context else { return }
                let player = Unmanaged<Player>.fromOpaque(context).takeUnretainedValue()
                player.renderQueue.async { player.drawIfNeeded() }
            }, context)
        }
        return failure
    }

    private static let loadLock = NSLock()

    private static func loadLibrary() -> String? {
        loadLock.lock()
        defer { loadLock.unlock() }
        // Pixix.app/Contents/XPCServices/PixixPlayer.xpc → Pixix.app/Contents/Frameworks
        let frameworks = ProcessInfo.processInfo.environment["PIXIX_MEDIA_LIBRARIES"].map { URL(fileURLWithPath: $0) }
            ?? Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Frameworks")
        let path = frameworks.appendingPathComponent("libmpv.2.dylib").path
        var error = [CChar](repeating: 0, count: 512)
        guard pixix_mpv_load(path, &error, error.count) == 0 else {
            let reason = String(decoding: error.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            return "The player library could not be loaded: \(reason)"
        }
        return nil
    }

    // MARK: Commands

    func command(_ arguments: [String]) {
        guard let mpv, !closed else { return }
        var pointers = arguments.map { strdup($0) }
        defer { pointers.forEach { free($0) } }
        pointers.append(nil)
        var constPointers = pointers.map { UnsafePointer<CChar>($0) }
        let result = mpvAPI.command_async(mpv, 0, &constPointers)
        if result < 0 {
            send(.failure("\(arguments.first ?? "command") failed: \(mpvError(result))"))
        }
    }

    // MARK: Events

    private func readEvents() {
        guard let mpv else { return }
        while !closed {
            guard let event = mpvAPI.wait_event(mpv, 0) else { break }
            let id = event.pointee.event_id
            if id == MPV_EVENT_NONE { break }
            switch id {
            case MPV_EVENT_PROPERTY_CHANGE:
                guard let data = event.pointee.data else { break }
                let property = data.assumingMemoryBound(to: mpv_event_property.self).pointee
                let name = String(cString: property.name)
                var value = PlayerValue.none
                if property.format == MPV_FORMAT_NODE, let node = property.data {
                    value = Self.value(of: node.assumingMemoryBound(to: mpv_node.self).pointee)
                }
                if name == "time-pos" {
                    pendingTime = value
                } else {
                    send(.property(name, value))
                }
            case MPV_EVENT_FILE_LOADED:
                send(.fileLoaded)
            case MPV_EVENT_PLAYBACK_RESTART:
                // Going from one file to the next, mpv reports the audio format as gone and, when the next file's
                // is the same, never reports it again. It is read afresh once playback is under way.
                sendCurrent("audio-params")
            case MPV_EVENT_END_FILE:
                guard let data = event.pointee.data else { break }
                let end = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                let reason = switch end.reason {
                case MPV_END_FILE_REASON_EOF: "eof"
                case MPV_END_FILE_REASON_ERROR: "error"
                case MPV_END_FILE_REASON_STOP: "stop"
                case MPV_END_FILE_REASON_QUIT: "quit"
                case MPV_END_FILE_REASON_REDIRECT: "redirect"
                default: "unknown"
                }
                let error = end.reason == MPV_END_FILE_REASON_ERROR ? mpvError(end.error) : nil
                send(.endFile(reason: reason, error: error))
            case MPV_EVENT_COMMAND_REPLY:
                if event.pointee.error < 0 {
                    send(.failure(mpvError(event.pointee.error)))
                }
            default:
                break
            }
        }
        flushTime()
    }

    private func sendCurrent(_ name: String) {
        guard let mpv else { return }
        var node = mpv_node()
        guard mpvAPI.get_property(mpv, name, MPV_FORMAT_NODE, &node) >= 0 else { return }
        defer { mpvAPI.free_node_contents(&node) }
        let value = Self.value(of: node)
        if value != .none { send(.property(name, value)) }
    }

    private func flushTime() {
        guard let time = pendingTime else { return }
        let elapsed = Date().timeIntervalSince(lastTimeSent)
        if elapsed >= 0.1 {
            pendingTime = nil
            lastTimeSent = Date()
            send(.property("time-pos", time))
        } else {
            eventQueue.asyncAfter(deadline: .now() + (0.1 - elapsed)) { [weak self] in self?.flushTime() }
        }
    }

    private func send(_ event: PlayerEvent) {
        if case let .failure(message) = event { log.error("player \(self.id): \(message, privacy: .public)") }
        client.playerEvent(id, json: event.json)
    }

    static func value(of node: mpv_node) -> PlayerValue {
        switch node.format {
        case MPV_FORMAT_STRING:
            return node.u.string.map { .string(String(cString: $0)) } ?? .none
        case MPV_FORMAT_FLAG:
            return .flag(node.u.flag != 0)
        case MPV_FORMAT_INT64:
            return .number(Double(node.u.int64))
        case MPV_FORMAT_DOUBLE:
            return .number(node.u.double_)
        case MPV_FORMAT_NODE_ARRAY:
            guard let list = node.u.list?.pointee else { return .list([]) }
            return .list((0..<Int(list.num)).map { value(of: list.values[$0]) })
        case MPV_FORMAT_NODE_MAP:
            guard let list = node.u.list?.pointee else { return .map([:]) }
            var map: [String: PlayerValue] = [:]
            for index in 0..<Int(list.num) {
                if let key = list.keys?[index] { map[String(cString: key)] = value(of: list.values[index]) }
            }
            return .map(map)
        default:
            return .none
        }
    }

    // MARK: Drawing

    /// New surfaces at a new size. The surfaces of the old size are dropped once the app has the new ones.
    func resize(width: Int, height: Int, reply: @escaping ([IOSurface], Int) -> Void) {
        renderQueue.async { [self] in
            guard let gl, !closed, width > 0, height > 0, width <= 16384, height <= 16384 else {
                reply([], generation)
                return
            }
            pixix_gl_begin(gl)
            for target in targets { pixix_gl_delete_framebuffer(gl, target.framebuffer, target.texture) }
            targets = []
            for _ in 0..<3 {
                guard let surface = IOSurface(properties: [
                    .width: width, .height: height, .bytesPerElement: 4, .pixelFormat: 0x4247_5241, // 'BGRA'
                ]) else { continue }
                // mpv draws in sRGB; saying so keeps Core Animation from guessing.
                if let sRGB = CGColorSpace(name: CGColorSpace.sRGB)?.copyPropertyList() {
                    IOSurfaceSetValue(unsafeBitCast(surface, to: IOSurfaceRef.self), kIOSurfaceColorSpace, sRGB)
                }
                var texture: UInt32 = 0
                let framebuffer = pixix_gl_framebuffer(gl, unsafeBitCast(surface, to: IOSurfaceRef.self), Int32(width), Int32(height), &texture)
                if framebuffer != 0 { targets.append(Target(surface: surface, framebuffer: framebuffer, texture: texture)) }
            }
            pixix_gl_end(gl)
            log.info("player \(self.id) drawing at \(width)×\(height) into \(self.targets.count) surfaces")
            size = (width, height)
            generation += 1
            nextTarget = 0
            reply(targets.map(\.surface), generation)
            // What is on screen now is the old size; draw the current frame again at the new one.
            draw(force: true)
        }
    }

    private func drawIfNeeded() {
        guard let render, !closed else { return }
        let flags = mpvAPI.render_context_update(render)
        if flags & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0 { draw(force: false) }
    }

    private func draw(force: Bool) {
        guard let render, let gl, !closed, !targets.isEmpty else { return }
        // A surface the window server still shows is skipped; with three there is always one free.
        var chosen = nextTarget
        for offset in 0..<targets.count {
            let candidate = (nextTarget + offset) % targets.count
            if !targets[candidate].surface.isInUse {
                chosen = candidate
                break
            }
        }
        nextTarget = (chosen + 1) % targets.count
        let target = targets[chosen]
        pixix_gl_begin(gl)
        var fbo = mpv_opengl_fbo(fbo: Int32(target.framebuffer), w: Int32(size.width), h: Int32(size.height), internal_format: 0)
        var flip: Int32 = 0
        withUnsafeMutablePointer(to: &fbo) { fboPointer in
            withUnsafeMutablePointer(to: &flip) { flipPointer in
                var parameters = [
                    mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: UnsafeMutableRawPointer(fboPointer)),
                    mpv_render_param(type: MPV_RENDER_PARAM_FLIP_Y, data: UnsafeMutableRawPointer(flipPointer)),
                    mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                ]
                _ = mpvAPI.render_context_render(render, &parameters)
            }
        }
        pixix_gl_end(gl)
        mpvAPI.render_context_report_swap(render)
        client.playerFrame(id, generation: generation, surface: chosen)
        _ = force
    }

    // MARK: Priority

    private let holdLock = NSLock()
    private var held: (() -> Void)?

    /// Keeps the app's message unanswered, and with it the app's priority, until `release`.
    func hold(_ reply: @escaping () -> Void) {
        let previous = holdLock.withLock {
            defer { held = reply }
            return held
        }
        previous?()
    }

    func release() {
        let reply = holdLock.withLock {
            defer { held = nil }
            return held
        }
        reply?()
    }

    // MARK: Closing

    func close() {
        release()
        guard !closed else { return }
        renderQueue.sync {
            closed = true
            if let render {
                mpvAPI.render_context_set_update_callback(render, nil, nil)
                if let gl { pixix_gl_begin(gl) }
                for target in targets { pixix_gl_delete_framebuffer(gl, target.framebuffer, target.texture) }
                targets = []
                mpvAPI.render_context_free(render)
                if let gl { pixix_gl_end(gl) }
            }
            render = nil
        }
        eventQueue.sync {
            if let mpv {
                mpvAPI.set_wakeup_callback(mpv, nil, nil)
                mpvAPI.terminate_destroy(mpv)
            }
            mpv = nil
        }
        if let gl { pixix_gl_destroy(gl) }
        gl = nil
    }
}
