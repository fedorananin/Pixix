import Foundation

/// What a player plays next, the way Media Player Classic does it.
///
/// Opening a file plays just that file. While the playlist holds one file, Next and Previous step through the
/// folder of the file instead (the player asks the folder; the queue only says it has nothing of its own),
/// and the end of a file is the end of playback. Once more files are added, the playlist takes over: Next and
/// Previous move inside it, and one file follows another. Repeat and Shuffle apply to the playlist.
public struct PlayQueue: Sendable, Equatable {
    public enum Repeat: String, Sendable, CaseIterable {
        /// Stop after the last file.
        case off
        /// Start the playlist over after its last file.
        case all
        /// Play the current file again and again.
        case one
    }

    /// What to do when a file has played to its end.
    public enum Advance: Equatable, Sendable {
        case play(URL)
        case replay
        case stop
    }

    public private(set) var items: [URL] = []
    /// Position of the file being played in `items`.
    public private(set) var index: Int?
    public var repeatMode: Repeat = .off
    public var shuffle = false {
        didSet { if shuffle != oldValue { reshuffle() } }
    }
    /// The order of `items` when shuffling, as indices, with the current file first.
    private var order: [Int] = []
    private var seed: UInt64

    public init(seed: UInt64 = UInt64.random(in: 1...UInt64.max)) {
        self.seed = seed
    }

    /// The file being played.
    public var current: URL? { index.flatMap { items.indices.contains($0) ? items[$0] : nil } }
    /// True when Next and Previous move inside the playlist rather than through the folder.
    public var isPlaylist: Bool { items.count > 1 }

    // MARK: Changing the list

    /// Plays these files, dropping whatever was queued: one file is just that file, several make a playlist.
    public mutating func open(_ urls: [URL]) {
        items = Self.unique(urls)
        index = items.isEmpty ? nil : 0
        reshuffle()
    }

    /// Replaces the one file being played, as stepping through the folder does.
    public mutating func replaceCurrent(with url: URL) {
        if let index, items.indices.contains(index), !isPlaylist {
            items[index] = url
        } else {
            open([url])
        }
    }

    /// Adds files to the end of the playlist, skipping any already in it. Returns how many were added.
    @discardableResult
    public mutating func append(_ urls: [URL]) -> Int {
        let new = Self.unique(urls).filter { !items.contains($0) }
        items += new
        if index == nil, !items.isEmpty { index = 0 }
        reshuffle()
        return new.count
    }

    /// Takes files out of the playlist. The file being played stays playing even when it is removed; it is
    /// simply no longer part of the list, unless the list would be left empty.
    public mutating func remove(at offsets: IndexSet) {
        let playing = current
        let kept = items.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        if kept.isEmpty {
            items = playing.map { [$0] } ?? []
        } else if let playing, !kept.contains(playing) {
            // Keep it in the list so Next knows where it was: right before the file that followed it.
            let following = items[(index ?? 0)...].first { kept.contains($0) }
            var list = kept
            list.insert(playing, at: following.flatMap { list.firstIndex(of: $0) } ?? list.count)
            items = list
        } else {
            items = kept
        }
        index = playing.flatMap { items.firstIndex(of: $0) } ?? (items.isEmpty ? nil : 0)
        reshuffle()
    }

    /// Moves files inside the playlist, as dragging them in the list does.
    public mutating func move(from offsets: IndexSet, to destination: Int) {
        let playing = current
        let moving = offsets.sorted().map { items[$0] }
        var list = items
        for offset in offsets.sorted(by: >) { list.remove(at: offset) }
        let shift = offsets.filter { $0 < destination }.count
        list.insert(contentsOf: moving, at: max(0, min(list.count, destination - shift)))
        items = list
        index = playing.flatMap { items.firstIndex(of: $0) }
        reshuffle()
    }

    /// Leaves only the file being played.
    public mutating func clear() {
        items = current.map { [$0] } ?? []
        index = items.isEmpty ? nil : 0
        reshuffle()
    }

    /// Makes a file of the playlist the current one, as a double click in the list does.
    public mutating func select(_ position: Int) {
        guard items.indices.contains(position) else { return }
        index = position
        // Shuffling goes on from the chosen file, without playing it again later in the round.
        if shuffle, let place = order.firstIndex(of: position) {
            order.remove(at: place)
            order.insert(position, at: 0)
        }
    }

    // MARK: Moving

    /// The playlist file after the current one, for the Next button. Nil in single-file mode, where the
    /// folder decides. The button goes round from the last file to the first.
    public mutating func next() -> URL? {
        step(by: 1, wrap: true)
    }

    public mutating func previous() -> URL? {
        step(by: -1, wrap: true)
    }

    /// What follows the end of the current file.
    public mutating func advance() -> Advance {
        if repeatMode == .one || (repeatMode == .all && !isPlaylist) { return current == nil ? .stop : .replay }
        guard isPlaylist else { return .stop }
        if let url = step(by: 1, wrap: repeatMode == .all) { return .play(url) }
        return .stop
    }

    private mutating func step(by offset: Int, wrap: Bool) -> URL? {
        guard isPlaylist, let index else { return nil }
        let sequence = shuffle ? order : Array(items.indices)
        guard let place = sequence.firstIndex(of: index) else { return nil }
        var target = place + offset
        if !sequence.indices.contains(target) {
            guard wrap else { return nil }
            if shuffle, offset > 0 {
                // A new round of shuffling, which does not start with the file that just played.
                reshuffle(startingWith: nil, avoiding: index)
                target = 0
            } else {
                target = (target % sequence.count + sequence.count) % sequence.count
            }
        }
        let chosen = (shuffle ? order : Array(items.indices))[target]
        self.index = chosen
        return items[chosen]
    }

    private mutating func reshuffle() {
        reshuffle(startingWith: index, avoiding: nil)
    }

    private mutating func reshuffle(startingWith first: Int?, avoiding last: Int?) {
        guard shuffle else {
            order = []
            return
        }
        var generator = SplitMix(state: seed)
        var rest = items.indices.filter { $0 != first }
        rest.shuffle(using: &generator)
        if let last, rest.first == last, rest.count > 1 { rest.swapAt(0, rest.count - 1) }
        seed = generator.state
        order = (first.map { [$0] } ?? []) + rest
    }

    private static func unique(_ urls: [URL]) -> [URL] {
        var seen = Set<URL>()
        return urls.filter { seen.insert($0).inserted }
    }

    /// A small seeded generator, so that tests can predict a shuffle.
    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
