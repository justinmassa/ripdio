import Foundation

/// Walks offset-paged endpoints until `next` is nil (or a page comes back empty).
func allPages<T: Codable & Sendable>(
    startingAt start: Int = 0,
    _ fetch: (Int) async throws -> Page<T>
) async throws -> [T] {
    var out: [T] = []
    var offset = start
    while true {
        let page = try await fetch(offset)
        out += page.items
        offset += page.items.count
        if page.next == nil || page.items.isEmpty { return out }
    }
}

enum FanOut {
    /// Runs `op` over `items` with at most `limit` in flight; results keep input order.
    static func map<I: Sendable, O: Sendable>(
        _ items: [I], limit: Int = 4,
        _ op: @escaping @Sendable (I) async throws -> O
    ) async throws -> [O] {
        try await withThrowingTaskGroup(of: (Int, O).self) { group in
            var results = [O?](repeating: nil, count: items.count)
            var next = 0
            func launch() {
                guard next < items.count else { return }
                let i = next; next += 1
                let item = items[i]
                group.addTask { (i, try await op(item)) }
            }
            for _ in 0..<min(limit, items.count) { launch() }
            while let (i, value) = try await group.next() {
                results[i] = value
                launch()
            }
            return results.map { $0! }
        }
    }
}
