import Foundation
import IOSurface

/// The name of the XPC service that runs mpv, inside Pixix.app/Contents/XPCServices.
public let playerServiceName = "me.fedorananin.pixix.player"

/// What the app asks of the player service. Every player window is one `player` id in the one service
/// process; a crash there takes down the players and nothing else.
@objc public protocol PlayerServiceProtocol {
    /// Starts a player with mpv options. Replies with nil, or why it could not.
    func open(player: Int, options: [String: String], reply: @escaping (String?) -> Void)
    /// Runs an mpv command, such as `["loadfile", path]` or `["set", "pause", "yes"]`.
    func command(player: Int, arguments: [String])
    /// Gives the player a new size to draw at, in pixels. Replies with the surfaces it will draw into, in turn,
    /// and a number that the frames drawn into them will carry.
    func resize(player: Int, width: Int, height: Int, reply: @escaping ([IOSurface], Int) -> Void)
    func close(player: Int)
    /// Keeps the service at the app's priority while the player plays. A service runs at the priority of the app
    /// only while it holds a message from it; between messages macOS counts it as background work, slows its
    /// timers and gives it the CPU last, and video stutters. The service holds this one, unanswered, until the
    /// player pauses (`release`), closes or is held again.
    func hold(player: Int, reply: @escaping () -> Void)
    func release(player: Int)
}

/// What the player service tells the app.
@objc public protocol PlayerClientProtocol {
    /// A change of state, as JSON: see `PlayerEvent`.
    func playerEvent(_ player: Int, json: Data)
    /// A frame is ready in surface number `surface` of the set numbered `generation`.
    func playerFrame(_ player: Int, generation: Int, surface: Int)
}

public enum PlayerInterfaces {
    public static func service() -> NSXPCInterface {
        let interface = NSXPCInterface(with: PlayerServiceProtocol.self)
        let classes = NSSet(array: [NSArray.self, IOSurface.self]) as! Set<AnyHashable>
        interface.setClasses(
            classes, for: #selector(PlayerServiceProtocol.resize(player:width:height:reply:)), argumentIndex: 0,
            ofReply: true
        )
        return interface
    }

    public static func client() -> NSXPCInterface {
        NSXPCInterface(with: PlayerClientProtocol.self)
    }
}

/// A change in a player, as the service reports it.
public enum PlayerEvent: Equatable, Sendable {
    /// An mpv property has a new value: a number, a string, a flag, a list or a map, or nil when it has none.
    case property(String, PlayerValue)
    case fileLoaded
    /// A file stopped playing: `eof` at its end, `error` when it could not be played, `stop` when replaced.
    case endFile(reason: String, error: String?)
    /// The service could not do something, said in words.
    case failure(String)

    public var json: Data {
        var object: [String: Any]
        switch self {
        case let .property(name, value): object = ["type": "property", "name": name, "value": value.object]
        case .fileLoaded: object = ["type": "file-loaded"]
        case let .endFile(reason, error): object = ["type": "end-file", "reason": reason, "error": error ?? NSNull()]
        case let .failure(message): object = ["type": "failure", "message": message]
        }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed])) ?? Data()
    }

    public init?(json: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: json, options: [.fragmentsAllowed]) as? [String: Any],
              let type = object["type"] as? String else { return nil }
        switch type {
        case "property":
            guard let name = object["name"] as? String else { return nil }
            self = .property(name, PlayerValue(object: object["value"]))
        case "file-loaded":
            self = .fileLoaded
        case "end-file":
            self = .endFile(reason: object["reason"] as? String ?? "", error: object["error"] as? String)
        case "failure":
            self = .failure(object["message"] as? String ?? "")
        default:
            return nil
        }
    }
}

/// A value of an mpv property.
public indirect enum PlayerValue: Equatable, Sendable {
    case none
    case flag(Bool)
    case number(Double)
    case string(String)
    case list([PlayerValue])
    case map([String: PlayerValue])

    public var double: Double? {
        switch self {
        case let .number(value): value
        case let .flag(value): value ? 1 : 0
        case let .string(text): Double(text)
        default: nil
        }
    }

    public var int: Int? { double.map { Int($0) } }

    public var bool: Bool? {
        switch self {
        case let .flag(value): value
        case let .number(value): value != 0
        case let .string(text): text == "yes" ? true : (text == "no" ? false : nil)
        default: nil
        }
    }

    public var string: String? {
        switch self {
        case let .string(text): text
        case let .number(value): value == value.rounded() ? String(Int(value)) : String(value)
        case let .flag(value): value ? "yes" : "no"
        default: nil
        }
    }

    public var list: [PlayerValue] {
        if case let .list(items) = self { return items }
        return []
    }

    public var map: [String: PlayerValue] {
        if case let .map(items) = self { return items }
        return [:]
    }

    public subscript(key: String) -> PlayerValue { map[key] ?? .none }

    var object: Any {
        switch self {
        case .none: NSNull()
        case let .flag(value): value
        case let .number(value): value.isFinite ? value : 0
        case let .string(text): text
        case let .list(items): items.map(\.object)
        case let .map(items): items.mapValues(\.object)
        }
    }

    init(object: Any?) {
        switch object {
        case let number as NSNumber:
            // JSON keeps true and false apart from 1 and 0 only in the type of the number.
            if CFGetTypeID(number) == CFBooleanGetTypeID() { self = .flag(number.boolValue) } else { self = .number(number.doubleValue) }
        case let text as String: self = .string(text)
        case let items as [Any]: self = .list(items.map { PlayerValue(object: $0) })
        case let items as [String: Any]: self = .map(items.mapValues { PlayerValue(object: $0) })
        default: self = .none
        }
    }
}
