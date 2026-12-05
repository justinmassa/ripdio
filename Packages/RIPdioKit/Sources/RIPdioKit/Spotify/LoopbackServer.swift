import Foundation
import Network

public enum LoopbackError: Error, Equatable, Sendable {
    case listenerFailed
    case cancelled
    case timedOut
}

/// One-shot HTTP listener bound to 127.0.0.1 that captures the OAuth redirect to `/callback`.
public final class LoopbackServer: @unchecked Sendable {
    public let port: UInt16
    private let timeout: TimeInterval
    private let queue = DispatchQueue(label: "app.ripdio.loopback")

    // All mutable state below is confined to `queue`.
    private var listener: NWListener?
    private var readyWaiters: [CheckedContinuation<Void, Error>] = []
    private var isReady = false
    private var startError: Error?
    private var callbackWaiter: CheckedContinuation<URLComponents, Error>?
    /// First outcome (callback, timeout or cancellation). Once set it never changes.
    private var settled: Result<URLComponents, Error>?

    public init(port: UInt16 = 43821, timeout: TimeInterval = 300) {
        self.port = port
        self.timeout = timeout
    }

    /// Binds the listener and returns once it is accepting connections.
    public func start() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { self.startLocked(cont) }
        }
    }

    /// Waits for the first request to `/callback` and returns its parsed URL components.
    public func waitForCallback() async throws -> URLComponents {
        try await start()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URLComponents, Error>) in
                queue.async {
                    if let r = self.settled {
                        cont.resume(with: r)
                    } else {
                        self.callbackWaiter = cont
                        self.queue.asyncAfter(deadline: .now() + self.timeout) {
                            self.finishLocked(.failure(LoopbackError.timedOut))
                        }
                    }
                }
            }
        } onCancel: {
            queue.async { self.finishLocked(.failure(LoopbackError.cancelled)) }
        }
    }

    private func startLocked(_ cont: CheckedContinuation<Void, Error>) {
        if settled != nil || isReady { cont.resume(); return }
        if let startError { cont.resume(throwing: startError); return }
        readyWaiters.append(cont)
        guard listener == nil else { return }
        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
            let l = try NWListener(using: params)
            listener = l
            l.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.isReady = true
                    let ws = self.readyWaiters; self.readyWaiters = []
                    ws.forEach { $0.resume() }
                case .failed, .cancelled:
                    if !self.isReady {
                        self.startError = LoopbackError.listenerFailed
                        let ws = self.readyWaiters; self.readyWaiters = []
                        ws.forEach { $0.resume(throwing: LoopbackError.listenerFailed) }
                    }
                default: break
                }
            }
            l.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
            l.start(queue: queue)
        } catch {
            startError = LoopbackError.listenerFailed
            let ws = readyWaiters; readyWaiters = []
            ws.forEach { $0.resume(throwing: LoopbackError.listenerFailed) }
        }
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self, let data, let text = String(data: data, encoding: .utf8) else {
                conn.cancel(); return
            }
            // Request line: "GET /callback?code=...&state=... HTTP/1.1"
            let parts = (text.components(separatedBy: "\r\n").first ?? "").split(separator: " ")
            guard parts.count >= 2, let comps = URLComponents(string: String(parts[1])),
                  comps.path == "/callback" else {
                self.respond(conn, status: "404 Not Found", body: "Not found")
                return
            }
            self.respond(conn, status: "200 OK",
                         body: "<!doctype html><html><body style=\"font-family:-apple-system,sans-serif;text-align:center;padding-top:20vh\"><h2>RIPdio</h2><p>You can close this tab.</p></body></html>",
                         html: true)
            self.finishLocked(.success(comps))
        }
    }

    private func respond(_ conn: NWConnection, status: String, body: String, html: Bool = false) {
        let payload = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(html ? "text/html" : "text/plain"); charset=utf-8\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(head.utf8) + payload, completion: .contentProcessed { _ in conn.cancel() })
    }

    /// Records the first result (callback, timeout or cancellation), wakes any waiter and shuts the listener down.
    private func finishLocked(_ result: Result<URLComponents, Error>) {
        guard settled == nil else { return }
        settled = result
        if let w = callbackWaiter {
            callbackWaiter = nil
            w.resume(with: result)
        }
        // Release anyone still waiting for the bind; they will find `settled` and return it.
        let ws = readyWaiters; readyWaiters = []
        ws.forEach { $0.resume() }
        listener?.cancel()
        listener = nil
        isReady = false
    }
}
