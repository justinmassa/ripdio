import Foundation

/// Artist pages read this session, kept in memory for an hour, so Back to an artist, a second
/// visit or a limit lift doesn't spend its seven requests again (second review, discovery I2).
/// Only a page read in full is kept (its header and every discography group answered); a failed
/// or blocked one is asked again next time. Never written to disk; forgotten at sign-out.
@MainActor
public final class ArtistPageCache {
    public struct Entry: Sendable {
        public let artist: Artist
        public let discography: ArtistDiscography
        let at: Date
    }

    public static let maxAge: TimeInterval = 3_600
    private var entries: [String: Entry] = [:]
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    public func entry(id: String) -> Entry? {
        guard let e = entries[id] else { return nil }
        guard now().timeIntervalSince(e.at) < Self.maxAge else { entries[id] = nil; return nil }
        return e
    }

    /// Keeps a page read in full; anything with a problem isn't kept.
    public func store(id: String, artist: Artist, discography: ArtistDiscography) {
        guard discography.problem == nil else { return }
        entries[id] = Entry(artist: artist, discography: discography, at: now())
    }

    public func removeAll() { entries = [:] }
}
