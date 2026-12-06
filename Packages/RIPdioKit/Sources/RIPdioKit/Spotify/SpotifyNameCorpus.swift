import Foundation

/// Every track, album, artist and playlist name decoded from any Spotify response this session.
/// rAIdio's request guard reads it: none of these may reach an AI provider unless the user typed
/// it or ListenBrainz returned it.
public final class SpotifyNameCorpus: @unchecked Sendable {
    private let lock = NSLock()
    private var _names: Set<String> = []

    public init() {}

    public var names: Set<String> { lock.withLock { _names } }

    /// Records names from one raw Spotify response body.
    public func record(_ data: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return }
        var found: [String] = []
        Self.collect(root, into: &found)
        guard !found.isEmpty else { return }
        lock.withLock { _names.formUnion(found) }
    }

    /// Adds names directly (tests, or data that didn't come through `SpotifyAPI`).
    public func insert<S: Sequence>(_ names: S) where S.Element == String {
        lock.withLock { _names.formUnion(names) }
    }

    /// A Spotify object is anything with a `spotify:` URI; its `name` is what we keep.
    private static func collect(_ value: Any, into out: inout [String]) {
        if let dict = value as? [String: Any] {
            if let uri = dict["uri"] as? String, uri.hasPrefix("spotify:"),
               let name = dict["name"] as? String, !name.isEmpty {
                out.append(name)
            }
            for v in dict.values { collect(v, into: &out) }
        } else if let array = value as? [Any] {
            for v in array { collect(v, into: &out) }
        }
    }
}
