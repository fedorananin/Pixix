import Foundation

/// How far ← and → move while a file plays: a number of seconds, or a share of the file's length, which
/// suits a two-hour film and a short clip alike.
public enum SeekStep: Codable, Hashable, Sendable {
    case seconds(Int)
    case percent(Int)

    public static let standard = SeekStep.percent(1)

    /// What Settings offers.
    public static let choices: [SeekStep] = [
        .percent(1), .percent(2), .percent(5), .percent(10),
        .seconds(5), .seconds(10), .seconds(15), .seconds(20), .seconds(25), .seconds(30),
    ]

    /// The jump in seconds for a file of this length. A share is at least a second, so that a short clip still
    /// moves; with the length not known yet, it is five seconds.
    public func seconds(in duration: Double) -> Double {
        switch self {
        case let .seconds(seconds):
            Double(max(seconds, 1))
        case let .percent(percent):
            duration > 0 ? max(1, duration * Double(percent) / 100) : 5
        }
    }

    public var title: String {
        switch self {
        case let .seconds(seconds): "\(seconds) seconds"
        case let .percent(percent): "\(percent)% of the length"
        }
    }
}
