//
//  TestSupport.swift
//  NetXTests
//

import Foundation
import Testing
@testable import NetX

// MARK: - Tags

extension Tag {
    @Tag static var building: Self
    @Tag static var decoding: Self
    @Tag static var retry: Self
    @Tag static var auth: Self
    @Tag static var cache: Self
    @Tag static var concurrency: Self
    @Tag static var streaming: Self
    @Tag static var errors: Self
    @Tag static var observability: Self
    @Tag static var transfers: Self
}

// MARK: - Custom trait: simulated network condition

/// Runs the test with the given connectivity. Clients built with ``TestSupport/makeClient(_:)`` pick it up.
struct NetworkConditionTrait: TestTrait, TestScoping {
    let status: NetworkStatus

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        try await TestEnvironment.$networkStatus.withValue(status) {
            try await function()
        }
    }
}

extension Trait where Self == NetworkConditionTrait {
    /// The device has no connectivity.
    static var offline: Self { NetworkConditionTrait(status: .offline) }
    /// Cellular connectivity in Low Data Mode.
    static var constrainedCellular: Self {
        NetworkConditionTrait(status: NetworkStatus(isReachable: true, interface: .cellular, isExpensive: true, isConstrained: true))
    }
}

enum TestEnvironment {
    @TaskLocal static var networkStatus: NetworkStatus = NetworkStatus(isReachable: true, interface: .wifi)
}

// MARK: - Fakes

/// Records requested delays and, by default, does not actually sleep.
final class RecordingSleeper: RetrySleeping {
    private let recorded = Locked<[TimeInterval]>([])
    let actuallySleeps: Bool

    init(actuallySleeps: Bool = false) {
        self.actuallySleeps = actuallySleeps
    }

    var delays: [TimeInterval] { recorded.value }

    func sleep(seconds: TimeInterval) async throws {
        recorded.withLock { $0.append(seconds) }
        try Task.checkCancellation()
        if actuallySleeps {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    }
}

final class FakeNetworkMonitor: NetworkStatusProviding, Sendable {
    private struct State {
        var status: NetworkStatus
        var observers: [UUID: AsyncStream<NetworkStatus>.Continuation] = [:]
    }

    private let state: Locked<State>

    init(status: NetworkStatus) {
        state = Locked(State(status: status))
    }

    var currentStatus: NetworkStatus { state.value.status }

    func statusUpdates() -> AsyncStream<NetworkStatus> {
        let id = UUID()
        return AsyncStream { continuation in
            let current: NetworkStatus = state.withLock { state in
                state.observers[id] = continuation
                return state.status
            }
            continuation.onTermination = { [state] _ in
                state.withLock { _ = $0.observers.removeValue(forKey: id) }
            }
            continuation.yield(current)
        }
    }

    func set(_ status: NetworkStatus) {
        let observers: [AsyncStream<NetworkStatus>.Continuation] = state.withLock { state in
            state.status = status
            return Array(state.observers.values)
        }
        observers.forEach { $0.yield(status) }
    }
}

/// Loader presenter counting show/hide calls.
final class SpyLoaderPresenter: LoaderPresenting, @unchecked Sendable {
    private let counters = Locked((shows: 0, hides: 0))
    let onShow: (@Sendable () -> Void)?
    let onHide: (@Sendable () -> Void)?

    init(onShow: (@Sendable () -> Void)? = nil, onHide: (@Sendable () -> Void)? = nil) {
        self.onShow = onShow
        self.onHide = onHide
    }

    var shows: Int { counters.value.shows }
    var hides: Int { counters.value.hides }

    @MainActor func show(_ configuration: LoaderConfiguration) {
        counters.withLock { $0.shows += 1 }
        onShow?()
    }

    @MainActor func hide() {
        counters.withLock { $0.hides += 1 }
        onHide?()
    }
}

/// Fake auth backend shared between a router and the test.
final class TokenStore: Sendable {
    private struct State {
        var token: String?
        var refreshCount = 0
        var receivedTokens: [String?] = []
        var refreshSucceeds = true
        var refreshError: (any Error)?
        var isValid = false
        var refreshDelay: TimeInterval = 0
    }

    private let state: Locked<State>

    init(token: String? = "token-1", isValid: Bool = false, refreshSucceeds: Bool = true, refreshDelay: TimeInterval = 0) {
        state = Locked(State(token: token, refreshSucceeds: refreshSucceeds, isValid: isValid, refreshDelay: refreshDelay))
    }

    var token: String? { state.value.token }
    var refreshCount: Int { state.value.refreshCount }
    var receivedTokens: [String?] { state.value.receivedTokens }
    var isValid: Bool { state.value.isValid }

    func set(token: String?) { state.withLock { $0.token = token } }
    func failRefresh(with error: any Error) { state.withLock { $0.refreshError = error } }

    func refresh() async throws -> Bool {
        let (delay, error, succeeds): (TimeInterval, (any Error)?, Bool) = state.withLock { state in
            state.refreshCount += 1
            return (state.refreshDelay, state.refreshError, state.refreshSucceeds)
        }
        if delay > 0 {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        if let error { throw error }
        guard succeeds else { return false }
        state.withLock { state in
            state.token = "token-\(state.refreshCount + 1)"
        }
        return true
    }

    func received(_ token: String?) {
        state.withLock { $0.receivedTokens.append(token) }
    }
}

// MARK: - Router

/// Configurable router used across suites.
struct TestRouter: APIConfiguration {
    var baseURL: String
    var path: String?
    var encodedPath: String?
    var urlMethod: HttpMethod = .get
    var commonHeaders: [String: String]? = nil
    var customHeaders: [(String, String)]? = nil
    var urlParameters: [String: String]? = nil
    var urlQueryItems: [URLQueryItem]? = nil
    var jsonBody: [String: String]? = nil
    var encodableValue: (any Encodable & Sendable)? = nil
    var multipartFormDataBody: MultipartFormData? = nil
    var encodedBody: [String: String]? = nil
    var bodyAsData: Data? = nil
    var needsToPrintLogs = false
    var needsURLEncoding = true
    var needAuth = false
    var authorizationScheme: AuthorizationScheme = .bearer
    var successStatusCodes: [Int] = Array(200..<300)
    var loaderLottieConfig: (loaderName: String, backgroundDimming: Bool)? = nil
    var responseCachePolicy: ResponseCachePolicy? = nil
    var retryPolicy: RetryPolicy? = nil
    var requestTimeout: TimeInterval? = nil
    var tokenStore: TokenStore? = nil
    var cacheHook: (@Sendable (String?) -> Void)? = nil

    init(server: MockServer, path: String = "resource", method: HttpMethod = .get) {
        baseURL = server.baseURL
        self.path = path
        urlMethod = method
    }

    init(baseURL: String, path: String? = nil) {
        self.baseURL = baseURL
        self.path = path
    }

    var body: [String: Any]? {
        guard let jsonBody else { return nil }
        return jsonBody
    }

    var encodableBody: (any Encodable)? { encodableValue }

    var authToken: String? { tokenStore?.token }

    func refreshToken(oldToken: String?) async throws -> Bool {
        guard let tokenStore else { return false }
        return try await tokenStore.refresh()
    }

    func setAuthToken(token: String?) {
        tokenStore?.received(token)
    }

    func isTokenValid(token: String?) -> Bool {
        tokenStore?.isValid ?? false
    }

    func setCachedObject<T: Codable>(modelToCache: T, cacheId: String?) {
        cacheHook?(cacheId)
    }

    func with(_ mutate: (inout TestRouter) -> Void) -> TestRouter {
        var copy = self
        mutate(&copy)
        return copy
    }
}

// MARK: - Models

struct Item: Codable, Hashable, Sendable {
    var id: Int
    var name: String
}

struct Envelope<T: Codable & Sendable>: Codable, Sendable {
    var data: T
}

// MARK: - Factory

enum TestSupport {
    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        configuration.timeoutIntervalForRequest = 10
        return URLSession(configuration: configuration)
    }

    static func makeConfigurator(sleeper: RecordingSleeper = RecordingSleeper(),
                                 monitor: FakeNetworkMonitor? = nil,
                                 _ customize: (inout RequestClientConfigurator) -> Void = { _ in }) -> RequestClientConfigurator {
        var configuration = RequestClientConfigurator(urlSession: makeSession(),
                                                      needsLoader: false,
                                                      needsRetry: true,
                                                      retryLimit: 3,
                                                      timeoutInterval: 5,
                                                      cachePolicy: .reloadIgnoringLocalCacheData)
        configuration.retryPolicy = RetryPolicy(maxRetries: 3, baseDelay: 0.01, maxDelay: 0.05, jitter: 0)
        configuration.retrySleeper = sleeper
        configuration.networkMonitor = monitor ?? FakeNetworkMonitor(status: TestEnvironment.networkStatus)
        configuration.logLevel = .off
        configuration.loaderHideDelay = 0
        customize(&configuration)
        return configuration
    }

    static func makeClient(sleeper: RecordingSleeper = RecordingSleeper(),
                           monitor: FakeNetworkMonitor? = nil,
                           _ customize: (inout RequestClientConfigurator) -> Void = { _ in }) -> URLRequestClient {
        URLRequestClient(requestClientConfigurator: makeConfigurator(sleeper: sleeper, monitor: monitor, customize))
    }

    static func sleep(_ seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// Polls `condition` until it holds or `timeout` elapses. Returns the final value of the condition.
    /// Prefer this over fixed sleeps: 200 tests run in parallel on a simulator, so scheduling latency varies a lot.
    @discardableResult
    static func waitUntil(timeout: TimeInterval = 3, interval: TimeInterval = 0.01, _ condition: @Sendable () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        }
        return await condition()
    }
}
