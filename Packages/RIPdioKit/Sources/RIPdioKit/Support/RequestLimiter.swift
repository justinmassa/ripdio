import Foundation

/// At most `permits` operations in flight; later callers queue in order. One instance is shared by
/// every Spotify search and artist-album poll so discovery never has more than four requests out.
public actor RequestLimiter {
    private var permits: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(permits: Int = 4) { self.permits = permits }

    public func run<T: Sendable>(_ op: @Sendable () async throws -> T) async throws -> T {
        await acquire()
        defer { release() }
        return try await op()
    }

    private func acquire() async {
        if permits > 0 { permits -= 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { permits += 1 } else { waiters.removeFirst().resume() }
    }
}

/// True for a cancelled task or a cancelled URL load: neither is a failure to report.
func isCancellation(_ error: Error) -> Bool {
    if error is CancellationError { return true }
    if let e = error as? URLError, e.code == .cancelled { return true }
    return Task.isCancelled
}
