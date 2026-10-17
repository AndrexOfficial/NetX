//
//  MockServer.swift
//  NetXTests
//
//  An in-process fake HTTP server. Every instance owns a unique host, so suites running in parallel
//  (Swift Testing's default) never observe each other's traffic.
//

import Foundation
@testable import NetX

/// Response produced by a mock route.
struct MockResponse: Sendable {
    var status: Int = 200
    var headers: [String: String] = [:]
    var body: Data = Data()
    /// When set, the body is delivered chunk by chunk (streaming responses).
    var chunks: [Data]? = nil
    var chunkDelay: TimeInterval = 0
    /// Latency before the response starts.
    var delay: TimeInterval = 0
    /// Simulates a transport failure instead of an HTTP response.
    var transportError: URLError.Code? = nil
    /// Streaming responses only: fail with this error after the chunks were delivered (simulates a dropped connection).
    var failAfterChunks: URLError.Code? = nil

    static func json<T: Encodable>(_ value: T, status: Int = 200, headers: [String: String] = [:]) -> MockResponse {
        var merged = ["Content-Type": "application/json"]
        headers.forEach { merged[$0.key] = $0.value }
        return MockResponse(status: status, headers: merged, body: try! JSONEncoder().encode(value))
    }

    static func text(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> MockResponse {
        MockResponse(status: status, headers: headers, body: Data(text.utf8))
    }

    static func status(_ code: Int, headers: [String: String] = [:], body: String = "") -> MockResponse {
        MockResponse(status: code, headers: headers, body: Data(body.utf8))
    }

    static func failure(_ code: URLError.Code) -> MockResponse {
        MockResponse(transportError: code)
    }

    /// `text/event-stream` response delivered chunk by chunk.
    static func eventStream(_ chunks: [String], chunkDelay: TimeInterval = 0.005, status: Int = 200) -> MockResponse {
        MockResponse(status: status,
                     headers: ["Content-Type": "text/event-stream"],
                     chunks: chunks.map { Data($0.utf8) },
                     chunkDelay: chunkDelay)
    }
}

typealias MockHandler = @Sendable (URLRequest) async throws -> MockResponse

final class MockServer: Sendable {

    private struct Route {
        let method: String?
        let path: String?
        let handler: MockHandler
    }

    private struct State {
        var routes: [Route] = []
        var recorded: [URLRequest] = []
        var concurrent = 0
        var maxConcurrent = 0
    }

    let host: String
    private let state = Locked(State())

    init() {
        host = "test-\(UUID().uuidString.lowercased()).netx.local"
        MockRegistry.register(self)
    }

    deinit {
        MockRegistry.unregister(host)
    }

    var baseURL: String { "https://\(host)/" }

    func url(_ path: String) -> URL {
        URL(string: baseURL)!.appendingPathComponent(path)
    }

    // MARK: Routing

    /// Registers a dynamic route. Later registrations take precedence over earlier ones.
    func respond(_ method: String? = nil, _ path: String? = nil, with handler: @escaping MockHandler) {
        state.withLock { $0.routes.append(Route(method: method, path: path, handler: handler)) }
    }

    func stub(_ method: String? = nil, _ path: String? = nil, _ response: MockResponse) {
        respond(method, path) { _ in response }
    }

    /// Successive calls receive successive responses; the last one repeats.
    func stubSequence(_ method: String? = nil, _ path: String? = nil, _ responses: [MockResponse]) {
        precondition(!responses.isEmpty)
        let index = Locked(0)
        respond(method, path) { _ in
            let current = index.withLock { value -> Int in
                defer { value += 1 }
                return value
            }
            return responses[min(current, responses.count - 1)]
        }
    }

    func handle(_ request: URLRequest) async throws -> MockResponse {
        let route: Route? = state.withLock { state in
            state.recorded.append(request)
            return state.routes.last { route in
                if let method = route.method, method.uppercased() != (request.httpMethod ?? "GET").uppercased() { return false }
                if let path = route.path, Self.normalize(request.url?.path) != Self.normalize(path) { return false }
                return true
            }
        }
        guard let route else {
            return .status(404, body: "no route for \(request.httpMethod ?? "GET") \(request.url?.path ?? "")")
        }
        return try await route.handler(request)
    }

    private static func normalize(_ path: String?) -> String {
        var value = path ?? ""
        if !value.hasPrefix("/") { value = "/" + value }
        if value.count > 1, value.hasSuffix("/") { value.removeLast() }
        return value
    }

    // MARK: Concurrency tracking

    func beginRequest() {
        state.withLock { state in
            state.concurrent += 1
            state.maxConcurrent = max(state.maxConcurrent, state.concurrent)
        }
    }

    func endRequest() {
        state.withLock { $0.concurrent -= 1 }
    }

    var maxObservedConcurrency: Int { state.value.maxConcurrent }

    // MARK: Introspection

    var receivedRequests: [URLRequest] { state.value.recorded }

    func requestCount(path: String? = nil, method: String? = nil) -> Int {
        receivedRequests.filter { request in
            if let path, Self.normalize(request.url?.path) != Self.normalize(path) { return false }
            if let method, method.uppercased() != (request.httpMethod ?? "GET").uppercased() { return false }
            return true
        }.count
    }

    var lastRequest: URLRequest? { receivedRequests.last }
}

/// Maps hosts to live servers (weakly, so servers die with their test).
enum MockRegistry {
    private final class WeakServer {
        weak var server: MockServer?
        init(_ server: MockServer) { self.server = server }
    }

    private static let servers = Locked<[String: WeakServer]>([:])

    static func register(_ server: MockServer) {
        servers.withLock { $0[server.host] = WeakServer(server) }
    }

    static func unregister(_ host: String) {
        servers.withLock { _ = $0.removeValue(forKey: host) }
    }

    static func server(for host: String?) -> MockServer? {
        guard let host else { return nil }
        return servers.withLock { $0[host]?.server }
    }
}

/// `URLProtocol` routing requests to the ``MockServer`` owning the request host.
final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    private let worker = Locked<Task<Void, Never>?>(nil)

    override class func canInit(with request: URLRequest) -> Bool {
        MockRegistry.server(for: request.url?.host) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let request = self.request
        guard let server = MockRegistry.server(for: request.url?.host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }

        // URLProtocol is not Sendable; the box keeps region isolation happy while the class guards its own state.
        let box = UncheckedSendable(self)
        let task = Task {
            let protocolInstance = box.value
            server.beginRequest()
            defer { server.endRequest() }
            do {
                let response = try await server.handle(request)
                if response.delay > 0 {
                    try await Task.sleep(nanoseconds: UInt64(response.delay * 1_000_000_000))
                }
                try Task.checkCancellation()

                if let code = response.transportError {
                    protocolInstance.client?.urlProtocol(protocolInstance, didFailWithError: URLError(code))
                    return
                }

                let http = HTTPURLResponse(url: request.url!, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: response.headers)!
                protocolInstance.client?.urlProtocol(protocolInstance, didReceive: http, cacheStoragePolicy: .notAllowed)

                if let chunks = response.chunks {
                    for chunk in chunks {
                        try Task.checkCancellation()
                        protocolInstance.client?.urlProtocol(protocolInstance, didLoad: chunk)
                        if response.chunkDelay > 0 {
                            try await Task.sleep(nanoseconds: UInt64(response.chunkDelay * 1_000_000_000))
                        }
                    }
                    if let code = response.failAfterChunks {
                        protocolInstance.client?.urlProtocol(protocolInstance, didFailWithError: URLError(code))
                        return
                    }
                } else if !response.body.isEmpty {
                    protocolInstance.client?.urlProtocol(protocolInstance, didLoad: response.body)
                }
                protocolInstance.client?.urlProtocolDidFinishLoading(protocolInstance)
            } catch is CancellationError {
                return
            } catch {
                protocolInstance.client?.urlProtocol(protocolInstance, didFailWithError: error)
            }
        }
        worker.value = task
    }

    override func stopLoading() {
        worker.value?.cancel()
    }
}
