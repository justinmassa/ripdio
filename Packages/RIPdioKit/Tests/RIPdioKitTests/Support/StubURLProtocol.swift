import Foundation

/// One isolated stub: its own handler and request log, routed by a unique `X-Stub-ID` header
/// carried on its session. Suites using different stubs may run in parallel safely.
final class Stub: @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    let id = UUID().uuidString
    private let lock = NSLock()
    private var _handler: Handler?
    private var _requests: [URLRequest] = []

    var handler: Handler? {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    var requests: [URLRequest] { lock.withLock { _requests } }

    /// Ephemeral session routed to this stub only.
    lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        config.httpAdditionalHeaders = [StubURLProtocol.header: id]
        StubURLProtocol.register(self)
        return URLSession(configuration: config)
    }()

    fileprivate func record(_ request: URLRequest) -> Handler? {
        lock.withLock { _requests.append(request); return _handler }
    }
}

final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    static let header = "X-Stub-ID"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stubs: [String: Stub] = [:]

    fileprivate static func register(_ stub: Stub) {
        lock.withLock { stubs[stub.id] = stub }
    }

    /// Body of a request, read from `httpBody` or `httpBodyStream`.
    static func body(of request: URLRequest) -> Data {
        if let b = request.httpBody { return b }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        return data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: Self.header)
        let stub = id.flatMap { key in Self.lock.withLock { Self.stubs[key] } }
        guard let h = stub?.record(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        do {
            let (resp, data) = try h(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
