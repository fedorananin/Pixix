import Foundation
import IOSurface
import PixixMedia

/// The XPC service that plays video and audio for Pixix.
///
/// It runs in a process of its own so that a file FFmpeg cannot cope with takes down the players and nothing
/// else: the picture editor, with its unsaved edits, lives in the app. It has no windows; frames go to the
/// app as IOSurfaces and sound goes straight to Core Audio.
final class ServiceHost: NSObject, PlayerServiceProtocol, @unchecked Sendable {
    private let connection: NSXPCConnection
    private var players: [Int: Player] = [:]
    private let lock = NSLock()

    init(connection: NSXPCConnection) {
        self.connection = connection
    }

    private var client: PlayerClientProtocol? {
        connection.remoteObjectProxyWithErrorHandler { _ in } as? PlayerClientProtocol
    }

    private func player(_ id: Int) -> Player? {
        lock.lock()
        defer { lock.unlock() }
        return players[id]
    }

    func open(player id: Int, options: [String: String], reply: @escaping (String?) -> Void) {
        guard let client else {
            reply("The app is gone.")
            return
        }
        let player = Player(id: id, client: client)
        if let failure = player.start(options: options) {
            log.error("player \(id) did not start: \(failure, privacy: .public)")
            player.close()
            reply(failure)
            return
        }
        lock.lock()
        players[id]?.close()
        players[id] = player
        lock.unlock()
        reply(nil)
    }

    func command(player id: Int, arguments: [String]) {
        player(id)?.command(arguments)
    }

    func resize(player id: Int, width: Int, height: Int, reply: @escaping ([IOSurface], Int) -> Void) {
        guard let player = player(id) else {
            reply([], 0)
            return
        }
        player.resize(width: width, height: height, reply: reply)
    }

    func hold(player id: Int, reply: @escaping () -> Void) {
        guard let player = player(id) else { return reply() }
        player.hold(reply)
    }

    func release(player id: Int) {
        player(id)?.release()
    }

    func close(player id: Int) {
        lock.lock()
        let player = players.removeValue(forKey: id)
        lock.unlock()
        player?.close()
    }

    func closeAll() {
        lock.lock()
        let all = Array(players.values)
        players = [:]
        lock.unlock()
        all.forEach { $0.close() }
    }
}

final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let host = ServiceHost(connection: connection)
        connection.exportedInterface = PlayerInterfaces.service()
        connection.exportedObject = host
        connection.remoteObjectInterface = PlayerInterfaces.client()
        // When the app goes, so do its players; mpv would otherwise go on playing sound to nobody.
        connection.invalidationHandler = { host.closeAll() }
        connection.interruptionHandler = { host.closeAll() }
        connection.resume()
        return true
    }
}

let delegate = ListenerDelegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
