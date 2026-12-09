import Foundation
import os

let libraryDiskLog = Logger(subsystem: "app.ripdio", category: "library-disk")

/// The signed-in user's library as it was after the last sync: saved albums and songs (with when
/// each was added, the key incremental sync compares against), followed artists, playlists, and
/// when the slow-changing parts were last fetched in full.
public struct LibraryDiskSnapshot: Codable, Sendable, Equatable {
    public var userID: String
    public var albums: [SavedAlbum]
    public var tracks: [SavedTrack]
    public var artists: [Artist]
    public var playlists: [Playlist]
    /// The list matched Spotify's count at the last sync. Once Liked Songs is complete, a song
    /// not in it counts as not liked.
    public var albumsComplete: Bool
    public var tracksComplete: Bool
    public var artistsFetchedAt: Date?
    /// "albums" / "tracks" → last full reload, for the once-a-day limit.
    public var fullReloadAt: [String: Date]
    /// "albums" / "tracks" → null rows the last whole read skipped (Spotify's count includes
    /// them). Optional so files written before it existed still load.
    public var skippedRows: [String: Int]?
    /// "albums" / "tracks" → true when the last whole read failed partway and wasn't stamped:
    /// the next failure is stamped, so a read that keeps failing isn't retried at every sync.
    /// Optional so older files still load.
    public var wholeReadFailed: [String: Bool]?
    /// "albums" / "tracks" → where a whole read that stopped partway got to, when the rows saved
    /// are its first pages: the next whole read carries on from there. Optional so older files
    /// still load.
    public var wholeReadResume: [String: WholeReadResume]?
    /// "albums" / "tracks" → when a list that is still empty may be read whole again, set only when
    /// its whole read failed twice for a reason other than Spotify's daily limit. Stamps in
    /// `fullReloadAt` never hold an empty list back (older builds stamped daily-limit stops too).
    /// Optional so older files still load.
    public var emptyReadWaitsUntil: [String: Date]?

    public init(userID: String, albums: [SavedAlbum] = [], tracks: [SavedTrack] = [], artists: [Artist] = [],
                playlists: [Playlist] = [], albumsComplete: Bool = false, tracksComplete: Bool = false,
                artistsFetchedAt: Date? = nil, fullReloadAt: [String: Date] = [:], skippedRows: [String: Int]? = nil,
                wholeReadFailed: [String: Bool]? = nil, wholeReadResume: [String: WholeReadResume]? = nil,
                emptyReadWaitsUntil: [String: Date]? = nil) {
        self.userID = userID; self.albums = albums; self.tracks = tracks; self.artists = artists
        self.playlists = playlists; self.albumsComplete = albumsComplete; self.tracksComplete = tracksComplete
        self.artistsFetchedAt = artistsFetchedAt; self.fullReloadAt = fullReloadAt; self.skippedRows = skippedRows
        self.wholeReadFailed = wholeReadFailed
        self.wholeReadResume = wholeReadResume
        self.emptyReadWaitsUntil = emptyReadWaitsUntil
    }
}

/// The library on disk, so a launch shows it at once and a refresh only asks Spotify what changed.
/// Everything lives in its own `library` folder under the directory (the queue and play log next
/// to it are never touched): `snapshot.json`, plus each playlist's rows and mosaic covers keyed
/// by the playlist's snapshot ID, so an unchanged playlist costs no request. Files that are
/// missing, unreadable or another user's load as nil.
///
/// Writes and deletes run on one serial queue, off the main thread, in the order they were asked
/// for, so a sign-out's `removeAll` always runs after writes queued before it. Reads wait for that
/// queue, so they see every write asked for earlier.
public struct LibraryDiskStore: Sendable {
    /// Shared by every instance: two stores on one directory still write in call order.
    private static let queue = DispatchQueue(label: "app.ripdio.library-disk")

    /// ~/Library/Application Support/RIPdio
    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RIPdio", isDirectory: true)
    }

    public let directory: URL
    private var root: URL { directory.appendingPathComponent("library", isDirectory: true) }
    private var snapshotURL: URL { root.appendingPathComponent("snapshot.json") }
    private var itemsDirectory: URL { root.appendingPathComponent("playlists", isDirectory: true) }
    private var coversDirectory: URL { root.appendingPathComponent("covers", isDirectory: true) }

    public init(directory: URL = defaultDirectory) {
        self.directory = directory
    }

    // MARK: Snapshot

    /// The saved library, or nil when there is none, it can't be read, or it is another user's.
    public func load(userID: String) -> LibraryDiskSnapshot? {
        guard let s: LibraryDiskSnapshot = read(snapshotURL), s.userID == userID else { return nil }
        return s
    }

    /// Encodes now (throws if it can't) and writes in the background; a failed write is logged.
    public func save(_ snapshot: LibraryDiskSnapshot) throws {
        try write(snapshot, to: snapshotURL)
    }

    /// Returns once every write and delete asked for so far has finished.
    public func flush() {
        Self.queue.sync {}
    }

    // MARK: Playlists

    private struct Keyed<T: Codable>: Codable {
        var snapshotID: String
        var value: T
    }

    /// The rows stored for this playlist version; nil when none are, or they belong to another version.
    public func playlistItems(id: String, snapshotID: String) -> [PlaylistItem]? {
        keyed(itemsDirectory, id: id, snapshotID: snapshotID)
    }

    /// Replaces whatever was stored for the playlist (any older version).
    public func storePlaylistItems(_ items: [PlaylistItem], id: String, snapshotID: String) {
        storeKeyed(items, in: itemsDirectory, id: id, snapshotID: snapshotID)
    }

    public func mosaicCovers(id: String, snapshotID: String) -> [URL]? {
        keyed(coversDirectory, id: id, snapshotID: snapshotID)
    }

    public func storeMosaicCovers(_ covers: [URL], id: String, snapshotID: String) {
        storeKeyed(covers, in: coversDirectory, id: id, snapshotID: snapshotID)
    }

    /// Deletes the snapshot and every cached playlist (sign-out).
    public func removeAll() {
        let root = root
        Self.queue.async { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: Files

    private func keyed<T: Codable>(_ dir: URL, id: String, snapshotID: String) -> T? {
        guard !snapshotID.isEmpty, let url = fileURL(dir, id),
              let k: Keyed<T> = read(url), k.snapshotID == snapshotID else { return nil }
        return k.value
    }

    private func storeKeyed<T: Codable>(_ value: T, in dir: URL, id: String, snapshotID: String) {
        guard !snapshotID.isEmpty, let url = fileURL(dir, id) else { return }
        do { try write(Keyed(snapshotID: snapshotID, value: value), to: url) } catch {
            libraryDiskLog.error("Couldn't encode playlist \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Spotify IDs are base-62; anything else is refused rather than turned into a path.
    private func fileURL(_ dir: URL, _ id: String) -> URL? {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return dir.appendingPathComponent(id + ".json")
    }

    private func read<T: Decodable>(_ url: URL) -> T? {
        guard let data = Self.queue.sync(execute: { try? Data(contentsOf: url) }) else { return nil }
        return try? Self.decoder.decode(T.self, from: data)
    }

    /// Encodes here, writes on the queue.
    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        let data = try Self.encoder.encode(value)
        Self.queue.async {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch {
                libraryDiskLog.error("Couldn't write \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }
}
