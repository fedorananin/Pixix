import AppKit
import IOSurface
import PixixMedia

/// The app's end of the connection to the player service.
///
/// One connection serves every player window. If the service dies, each session hears of it and offers to
/// start again where it was; the next request starts a fresh service.
@MainActor
final class PlayerConnection {
    static let shared = PlayerConnection()

    private var connection: NSXPCConnection?
    private var sessions: [Int: WeakSession] = [:]
    private var nextID = 1
    private let receiver = Receiver()

    private struct WeakSession {
        weak var session: PlayerSession?
    }

    private init() {}

    var service: PlayerServiceProtocol? {
        let connection = connection ?? connect()
        // XPC calls this on a queue of its own, for instance when the service dies with a message of ours
        // unanswered: a closure that belonged to the main actor would stop the app there.
        return connection.remoteObjectProxyWithErrorHandler { @Sendable error in
            let message = error.localizedDescription
            DispatchQueue.main.async { MainActor.assumeIsolated { trace("player service: \(message)") } }
        } as? PlayerServiceProtocol
    }

    private func connect() -> NSXPCConnection {
        let connection = NSXPCConnection(serviceName: playerServiceName)
        connection.remoteObjectInterface = PlayerInterfaces.service()
        connection.exportedInterface = PlayerInterfaces.client()
        connection.exportedObject = receiver
        // Only the connection in use counts: an old one may report its end after a new one has started.
        let token = ObjectIdentifier(connection)
        connection.interruptionHandler = {
            DispatchQueue.main.async { MainActor.assumeIsolated { PlayerConnection.shared.serviceDied(token) } }
        }
        connection.invalidationHandler = {
            DispatchQueue.main.async { MainActor.assumeIsolated { PlayerConnection.shared.serviceDied(token) } }
        }
        connection.resume()
        self.connection = connection
        return connection
    }

    /// The service's process, while there is one. For the crash scenario.
    var servicePID: pid_t? {
        guard let connection, connection.processIdentifier > 0 else { return nil }
        return connection.processIdentifier
    }

    func register(_ session: PlayerSession) -> Int {
        let id = nextID
        nextID += 1
        sessions[id] = WeakSession(session: session)
        return id
    }

    func unregister(_ id: Int) {
        sessions[id] = nil
        // With no player left the service has nothing to do; letting go of it ends the process.
        if sessions.values.allSatisfy({ $0.session == nil }) {
            sessions = [:]
            connection?.invalidate()
            connection = nil
        }
    }

    private func serviceDied(_ dead: ObjectIdentifier) {
        guard let connection, ObjectIdentifier(connection) == dead else { return }
        trace("player service went away")
        connection.invalidate()
        self.connection = nil
        for entry in sessions.values { entry.session?.serviceDied() }
    }

    fileprivate func firstFrame(_ id: Int) {
        sessions[id]?.session?.onFirstFrame?()
    }

    fileprivate func deliver(_ id: Int, event: PlayerEvent) {
        sessions[id]?.session?.handle(event)
    }

    /// Receives calls from the service. Frames go to the layer from the connection's own queue, without
    /// waiting for the main thread, so a busy interface does not make the video stutter.
    private final class Receiver: NSObject, PlayerClientProtocol {
        func playerEvent(_ player: Int, json: Data) {
            guard let event = PlayerEvent(json: json) else { return }
            // In order: a queue keeps the events in the order they were sent, which tasks do not promise.
            DispatchQueue.main.async { MainActor.assumeIsolated { PlayerConnection.shared.deliver(player, event: event) } }
        }

        func playerFrame(_ player: Int, generation: Int, surface: Int) {
            FrameRouter.shared.show(player: player, generation: generation, surface: surface)
        }
    }
}

/// Where each player's frames go: the layer, and the surfaces of the current size.
final class FrameRouter: @unchecked Sendable {
    static let shared = FrameRouter()

    private struct Route {
        let layer: CALayer
        var generation: Int
        var surfaces: [IOSurface]
        var announced = false
        /// When each frame arrived, while a diagnostic run is counting.
        var arrivals: [CFTimeInterval]?
        /// The surface shown last, wherever it went.
        var lastShown: IOSurface?
        /// While Picture in Picture is on, where the frames go instead of the window.
        var picture: PictureFrames?
    }
    private var routes: [Int: Route] = [:]
    private let lock = NSLock()

    func attach(player: Int, layer: CALayer) {
        lock.lock()
        routes[player] = Route(layer: layer, generation: -1, surfaces: [])
        lock.unlock()
    }

    func detach(player: Int) {
        lock.lock()
        routes[player] = nil
        lock.unlock()
    }

    func setSurfaces(player: Int, generation: Int, surfaces: [IOSurface]) {
        lock.lock()
        routes[player]?.generation = generation
        routes[player]?.surfaces = surfaces
        lock.unlock()
    }

    /// The surface shown last, for a snapshot of the window.
    func currentSurface(player: Int) -> IOSurface? {
        lock.lock()
        defer { lock.unlock() }
        return routes[player]?.lastShown
    }

    /// Sends the frames to the Picture in Picture layer, or back to the window with nil. The last frame goes
    /// along at once, so that neither is left without a picture while the video is paused.
    func setPicture(player: Int, _ picture: PictureFrames?) {
        lock.lock()
        routes[player]?.picture = picture
        let route = routes[player]
        lock.unlock()
        guard let route, let last = route.lastShown else { return }
        if let picture {
            picture.show(last)
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            route.layer.contents = last
            CATransaction.commit()
        }
    }

    /// Starts noting when frames arrive, for the `video-smooth` scenario; `stopCounting` hands the times over.
    func startCounting(player: Int) {
        lock.lock()
        routes[player]?.arrivals = []
        lock.unlock()
    }

    func stopCounting(player: Int) -> [CFTimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        let arrivals = routes[player]?.arrivals ?? []
        routes[player]?.arrivals = nil
        return arrivals
    }

    func show(player: Int, generation: Int, surface: Int) {
        lock.lock()
        if routes[player]?.arrivals != nil { routes[player]?.arrivals?.append(CACurrentMediaTime()) }
        guard let route = routes[player], route.generation == generation, route.surfaces.indices.contains(surface) else {
            lock.unlock()
            return
        }
        let image = route.surfaces[surface]
        let first = !route.announced
        routes[player]?.announced = true
        routes[player]?.lastShown = image
        lock.unlock()
        if first {
            DispatchQueue.main.async { MainActor.assumeIsolated { PlayerConnection.shared.firstFrame(player) } }
        }
        if let picture = route.picture {
            picture.show(image)
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        route.layer.contents = image
        CATransaction.commit()
        // A transaction begun off the main thread is sent at once rather than at the end of a run loop turn.
        CATransaction.flush()
    }
}
