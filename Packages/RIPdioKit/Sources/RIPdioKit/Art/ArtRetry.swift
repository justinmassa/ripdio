import Foundation

/// Loads a cover without letting one failed fetch be final (F91). A cover view used to try its
/// URL once: a fetch that failed (a network blip at launch or after the screen woke) left the
/// grey square until the URL changed, and a paused song's URL never does. The URLs are tried in
/// order (a cover's other sizes, largest first), then all of them again after each delay. Art
/// comes from Spotify's image servers, which aren't counted against the Web API's daily limit.
@MainActor public enum ArtRetry {
    /// About 40 seconds in all, then the view waits for its URL to change or for it to reappear.
    public static let delays: [Duration] = [.seconds(2), .seconds(8), .seconds(30)]

    /// The first of `urls` that loads, with the URL it came from; nil when none did after the
    /// last delay, or the wait was cancelled (the view's URL changed or it went away).
    public static func load<Image>(_ urls: [URL], delays: [Duration] = delays,
                                   sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                                   load: @MainActor (URL) async -> Image?) async -> (url: URL, image: Image)? {
        guard !urls.isEmpty else { return nil }
        var waits = delays[...]
        while true {
            for url in urls {
                if Task.isCancelled { return nil }
                if let image = await load(url) { return (url, image) }
            }
            guard let wait = waits.popFirst() else { return nil }
            do { try await sleep(wait) } catch { return nil }
        }
    }
}
