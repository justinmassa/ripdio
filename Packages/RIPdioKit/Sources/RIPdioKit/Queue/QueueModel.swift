import Foundation

/// RIPdio's own album-first queue. Items are whole albums, playlists, tracks or stations;
/// Spotify is fed one track URI at a time via `advance()` / `back()`.
public struct QueueModel: Codable, Equatable, Sendable {
    public private(set) var current: QueueItem?
    /// Track index (into `current.trackURIs`) currently playing.
    public private(set) var currentIndex: Int = 0
    public private(set) var upNext: [QueueItem] = []
    public private(set) var history: [QueueItem] = []
    public private(set) var shuffle: Bool = false
    public var repeatMode: QueueRepeatMode = .off

    /// Permutation of the current item's track indices; empty unless shuffle is on.
    /// Stored so a shuffled item keeps its order across relaunch.
    public private(set) var shuffleOrder: [Int] = []
    /// Track index to resume at when an interrupted item (Cmd-click) comes back.
    private var resumeIndices: [UUID: Int] = [:]
    /// The file format. Saved with the queue; see `init(from:)`.
    public private(set) var version: Int = QueueModel.formatVersion

    /// Bump when the saved shape changes. Every field still decodes with a default, so an older
    /// or newer file loads instead of being replaced.
    public static let formatVersion = 1

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case current, currentIndex, upNext, history, shuffle, repeatMode, shuffleOrder, resumeIndices, version
    }

    /// Tolerant: missing fields take their defaults, an item this version can't read (a kind from
    /// a newer RIPdio) is dropped, and an unknown repeat mode is off. Only JSON that isn't a queue
    /// at all throws (`QueueStore` then moves the file aside).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        current = (try? c.decodeIfPresent(QueueItem.self, forKey: .current)) ?? nil
        currentIndex = (try? c.decodeIfPresent(Int.self, forKey: .currentIndex)) ?? 0
        upNext = (try? c.decodeIfPresent(Lossy<QueueItem>.self, forKey: .upNext))?.items ?? []
        history = (try? c.decodeIfPresent(Lossy<QueueItem>.self, forKey: .history))?.items ?? []
        shuffle = (try? c.decodeIfPresent(Bool.self, forKey: .shuffle)) ?? false
        repeatMode = (try? c.decodeIfPresent(QueueRepeatMode.self, forKey: .repeatMode)) ?? .off
        shuffleOrder = (try? c.decodeIfPresent([Int].self, forKey: .shuffleOrder)) ?? []
        resumeIndices = (try? c.decodeIfPresent([UUID: Int].self, forKey: .resumeIndices)) ?? [:]
        version = Self.formatVersion
        repairAfterDecode()
    }

    /// Keeps the indices consistent with what survived decoding.
    private mutating func repairAfterDecode() {
        let count = current?.trackURIs.count ?? 0
        if !(0..<max(count, 1)).contains(currentIndex) || current == nil { currentIndex = 0 }
        if shuffleOrder.count != count || Set(shuffleOrder) != Set(0..<count) || current == nil { shuffleOrder = [] }
        let waiting = Set(upNext.map(\.id))
        resumeIndices = resumeIndices.filter { waiting.contains($0.key) && $0.value >= 0 }
    }

    public var currentTrackURI: String? {
        guard let current, current.trackURIs.indices.contains(currentIndex) else { return nil }
        return current.trackURIs[currentIndex]
    }

    // MARK: - Adding

    /// Play B now. The previous current item goes to the front of history; upNext is unchanged.
    public mutating func playNow(_ item: QueueItem) {
        var g = SystemRandomNumberGenerator()
        playNow(item, using: &g)
    }
    public mutating func playNow(_ item: QueueItem, using g: inout some RandomNumberGenerator) {
        if let c = current {
            history.insert(c, at: 0)
            resumeIndices[c.id] = nil
        }
        start(item, at: nil, using: &g)
    }

    /// Cmd-click: play B now, then resume the interrupted item at the track it was on.
    public mutating func playNowThenResume(_ item: QueueItem) {
        var g = SystemRandomNumberGenerator()
        playNowThenResume(item, using: &g)
    }
    public mutating func playNowThenResume(_ item: QueueItem, using g: inout some RandomNumberGenerator) {
        if let c = current {
            upNext.insert(c, at: 0)
            resumeIndices[c.id] = currentIndex
        }
        start(item, at: nil, using: &g)
    }

    /// Shift-click: put B first in upNext. If nothing is current, B becomes current.
    public mutating func addToTop(_ item: QueueItem) {
        var g = SystemRandomNumberGenerator()
        addToTop(item, using: &g)
    }
    public mutating func addToTop(_ item: QueueItem, using g: inout some RandomNumberGenerator) {
        if current == nil { start(item, at: nil, using: &g) } else { upNext.insert(item, at: 0) }
    }

    /// Append to upNext. If nothing is current, B becomes current.
    public mutating func playLater(_ item: QueueItem) {
        var g = SystemRandomNumberGenerator()
        playLater(item, using: &g)
    }
    public mutating func playLater(_ item: QueueItem, using g: inout some RandomNumberGenerator) {
        if current == nil { start(item, at: nil, using: &g) } else { upNext.append(item) }
    }

    // MARK: - Editing upNext

    /// Same semantics as SwiftUI's `move(fromOffsets:toOffset:)`.
    public mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let valid = source.filter { upNext.indices.contains($0) }
        guard !valid.isEmpty else { return }
        let moving = valid.sorted().map { upNext[$0] }
        let below = valid.filter { $0 < destination }.count
        for i in valid.sorted(by: >) { upNext.remove(at: i) }
        let target = max(0, min(upNext.count, destination - below))
        upNext.insert(contentsOf: moving, at: target)
    }

    /// Removes an item from upNext. The current item is not affected.
    public mutating func remove(id: UUID) {
        upNext.removeAll { $0.id == id }
        resumeIndices[id] = nil
    }

    public mutating func moveToTop(id: UUID) {
        guard let i = upNext.firstIndex(where: { $0.id == id }) else { return }
        upNext.insert(upNext.remove(at: i), at: 0)
    }

    // MARK: - Stations

    /// Adds tracks to the end of an item that is current or waiting in upNext (a station being
    /// refilled). Tracks the item already has are skipped. An item that has since been removed or
    /// has already played: no change.
    public mutating func appendTracks(_ uris: [String], toItem id: UUID) {
        var g = SystemRandomNumberGenerator()
        appendTracks(uris, toItem: id, using: &g)
    }
    public mutating func appendTracks(_ uris: [String], toItem id: UUID, using g: inout some RandomNumberGenerator) {
        func fresh(for item: QueueItem) -> [String] {
            var seen = Set(item.trackURIs)
            return uris.filter { seen.insert($0).inserted }
        }
        if var c = current, c.id == id {
            let added = fresh(for: c)
            guard !added.isEmpty else { return }
            let oldCount = c.trackURIs.count
            c.trackURIs += added
            current = c
            // A shuffled item keeps its order so far; the new tracks are shuffled among themselves at the end.
            if shuffle, shuffleOrder.count == oldCount {
                shuffleOrder += (oldCount..<(oldCount + added.count)).shuffled(using: &g)
            }
        } else if let i = upNext.firstIndex(where: { $0.id == id }) {
            upNext[i].trackURIs += fresh(for: upNext[i])
        }
    }

    /// Tracks still to play in an item: those after the current one for the current item, all of
    /// them for a queued item. Nil if the item is neither.
    public func remainingTracks(inItem id: UUID) -> Int? {
        if let c = current, c.id == id {
            let order = playOrder(for: c)
            guard let pos = order.firstIndex(of: currentIndex) else { return 0 }
            return order.count - pos - 1
        }
        return upNext.first { $0.id == id }?.trackURIs.count
    }

    // MARK: - Jumping within the current item

    /// Plays track `index` of the current item next; later tracks follow in play order.
    /// With shuffle on, the shuffled order is kept. Out of range or nothing current: no change.
    public mutating func jump(toTrack index: Int) {
        guard let current, current.trackURIs.indices.contains(index) else { return }
        currentIndex = index
    }

    // MARK: - Shuffle

    public mutating func setShuffle(_ on: Bool) {
        var g = SystemRandomNumberGenerator()
        setShuffle(on, using: &g)
    }
    /// Turning shuffle on mid-item keeps the current track first.
    public mutating func setShuffle(_ on: Bool, using g: inout some RandomNumberGenerator) {
        shuffle = on
        if on, let current, !current.trackURIs.isEmpty {
            shuffleOrder = Self.permutation(count: current.trackURIs.count, first: currentIndex, using: &g)
        } else {
            shuffleOrder = []
        }
    }

    // MARK: - Transport

    /// Next track URI to play, or nil at the very end (current moves to history).
    @discardableResult
    public mutating func advance() -> String? {
        var g = SystemRandomNumberGenerator()
        return advance(using: &g)
    }
    @discardableResult
    public mutating func advance(using g: inout some RandomNumberGenerator) -> String? {
        guard let c = current else {
            return startNextFromUpNext(using: &g)
        }
        if repeatMode == .track { return currentTrackURI }
        let order = playOrder(for: c)
        if let pos = order.firstIndex(of: currentIndex), pos + 1 < order.count {
            currentIndex = order[pos + 1]
            return currentTrackURI
        }
        // End of item.
        if repeatMode == .item, !c.trackURIs.isEmpty {
            start(c, at: nil, using: &g)
            return currentTrackURI
        }
        history.insert(c, at: 0)
        resumeIndices[c.id] = nil
        current = nil
        currentIndex = 0
        shuffleOrder = []
        return startNextFromUpNext(using: &g)
    }

    /// Previous track in the current item; at the first track it returns the current URI (restart).
    /// Never pulls from history.
    @discardableResult
    public mutating func back() -> String? {
        guard let c = current else { return nil }
        let order = playOrder(for: c)
        if let pos = order.firstIndex(of: currentIndex), pos > 0 {
            currentIndex = order[pos - 1]
        }
        return currentTrackURI
    }

    /// Call when the current track can't be played. Moves on without removing any later items.
    @discardableResult
    public mutating func skipUnplayable() -> String? {
        var g = SystemRandomNumberGenerator()
        return skipUnplayable(using: &g)
    }
    @discardableResult
    public mutating func skipUnplayable(using g: inout some RandomNumberGenerator) -> String? {
        // A broken track must never loop on itself under repeat-track.
        let saved = repeatMode
        if saved == .track { repeatMode = .off }
        defer { if saved == .track { repeatMode = .track } }
        return advance(using: &g)
    }

    // MARK: - Upcoming

    /// What plays after the current song, in play order (shuffle respected), at most `limit`.
    /// Later songs of the current item come first (via `playOrder`, the same order `advance()`
    /// walks), then queued items that have tracks. Repeat modes are ignored: this lists what follows.
    public func upcoming(limit: Int) -> [UpcomingEntry] {
        guard limit > 0, let c = current else { return [] }
        var out: [UpcomingEntry] = []
        let order = playOrder(for: c)
        if let pos = order.firstIndex(of: currentIndex) {
            for i in order[(pos + 1)...] where out.count < limit {
                out.append(.song(index: i, uri: c.trackURIs[i]))
            }
        }
        for item in upNext where out.count < limit && !item.trackURIs.isEmpty {
            out.append(.item(item))
        }
        return out
    }

    /// True only when nothing follows the current song: no later song of the current item (in
    /// play order) and nothing queued after it. A queued item counts even before it has songs (a
    /// station still filling). Now playing's "Nothing up next" reads this (F17).
    public var isNothingUpNext: Bool {
        upNext.isEmpty && upcoming(limit: 1).isEmpty
    }

    // MARK: - Internals

    private func playOrder(for item: QueueItem) -> [Int] {
        if shuffle, shuffleOrder.count == item.trackURIs.count { return shuffleOrder }
        return Array(item.trackURIs.indices)
    }

    /// Pops upNext until an item with at least one track becomes current; empty items
    /// (e.g. an unfilled station) go to history. Returns nil only when upNext is exhausted.
    private mutating func startNextFromUpNext(using g: inout some RandomNumberGenerator) -> String? {
        while !upNext.isEmpty {
            let next = upNext.removeFirst()
            let resume = resumeIndices.removeValue(forKey: next.id)
            if next.trackURIs.isEmpty {
                history.insert(next, at: 0)
                continue
            }
            start(next, at: resume, using: &g)
            return currentTrackURI
        }
        return nil
    }

    /// Makes `item` current at `index` (or its first track in play order), generating its shuffle order.
    private mutating func start(_ item: QueueItem, at index: Int?, using g: inout some RandomNumberGenerator) {
        let count = item.trackURIs.count
        let resume = (index ?? item.startIndex).flatMap { (0..<count).contains($0) ? $0 : nil }
        // A picked song only applies the first time: repeat-item and replays start at the top.
        var item = item
        item.startIndex = nil
        current = item
        if shuffle, count > 0 {
            shuffleOrder = Self.permutation(count: count, first: resume, using: &g)
            currentIndex = shuffleOrder[0]
        } else {
            shuffleOrder = []
            currentIndex = resume ?? 0
        }
    }

    private static func permutation(count: Int, first: Int?, using g: inout some RandomNumberGenerator) -> [Int] {
        var rest = Array(0..<count)
        if let first { rest.remove(at: first) }
        rest.shuffle(using: &g)
        return (first.map { [$0] } ?? []) + rest
    }
}

/// An array that skips elements it can't decode instead of failing as a whole.
struct Lossy<Element: Decodable>: Decodable {
    var items: [Element]
    /// How many elements the array had, readable or not.
    var listed = 0

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        var out: [Element] = []
        while !c.isAtEnd {
            // Decoding `Slot` always succeeds, so the container always moves on.
            if let e = try c.decode(Slot.self).value { out.append(e) }
            listed += 1
        }
        items = out
    }

    private struct Slot: Decodable {
        let value: Element?
        init(from decoder: Decoder) throws { value = try? Element(from: decoder) }
    }
}

public enum UpcomingEntry: Equatable, Sendable {
    /// A later song of the current item: its index in `current.trackURIs` and its URI.
    case song(index: Int, uri: String)
    /// A later queue item, shown by its title and subtitle.
    case item(QueueItem)
}
