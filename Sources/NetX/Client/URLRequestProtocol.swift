//
//  URLRequestProtocol.swift
//  NetX
//

import Foundation
#if canImport(Combine)
import Combine
#endif

/// Abstraction implemented by ``URLRequestClient``. Depend on this protocol in your own clients so they can be
/// unit-tested with a fake.
///
/// Every requirement introduced in 1.0 has a default implementation, so 0.1.x conformers keep compiling.
public protocol URLRequestProtocol: Sendable {
    /// Performs the request described by `router` and decodes the body as `T`.
    func performURLRequest<T: Codable>(_ router: APIConfiguration, cacheId: String?) async throws -> T

    /// Loads `jsonFileName`.json from the main bundle and decodes it as `T`.
    func performMockURLRequest<T: Codable>(jsonFileName: String) async throws -> T

    /// Opens a Server-Sent Events connection and returns the first event, or `(nil, true)` when the server closed
    /// the stream before sending one. Prefer ``streamServerSentEvents(_:)``.
    func connectToSSE(router: APIConfiguration) async throws -> (ServerSentEvent?, Bool)

    /// Performs the request and returns the raw response (body, status, headers, timings).
    func performRawRequest(_ router: APIConfiguration, cacheId: String?) async throws -> NetXResponse

    /// Streams Server-Sent Events until the server closes the connection or the task is cancelled.
    func streamServerSentEvents(_ router: APIConfiguration) -> AsyncThrowingStream<ServerSentEvent, any Error>

    /// Downloads a file reporting progress.
    func download(_ router: APIConfiguration, to destination: URL?) -> AsyncThrowingStream<DownloadEvent, any Error>

    /// Cancels every task of the underlying session.
    func cancelAllRequests() async
}

// MARK: - Defaults for 2.0 requirements

public extension URLRequestProtocol {
    func performRawRequest(_ router: APIConfiguration, cacheId: String?) async throws -> NetXResponse {
        throw NetXError.generic(message: "\(Self.self) does not support performRawRequest")
    }

    func streamServerSentEvents(_ router: APIConfiguration) -> AsyncThrowingStream<ServerSentEvent, any Error> {
        AsyncThrowingStream { $0.finish(throwing: NetXError.generic(message: "\(Self.self) does not support Server-Sent Events")) }
    }

    func download(_ router: APIConfiguration, to destination: URL?) -> AsyncThrowingStream<DownloadEvent, any Error> {
        AsyncThrowingStream { $0.finish(throwing: NetXError.generic(message: "\(Self.self) does not support downloads")) }
    }

    func cancelAllRequests() async {}
}

// MARK: - Conveniences

public extension URLRequestProtocol {

    func performURLRequest<T: Codable>(_ router: APIConfiguration) async throws -> T {
        try await performURLRequest(router, cacheId: nil)
    }

    func performRawRequest(_ router: APIConfiguration) async throws -> NetXResponse {
        try await performRawRequest(router, cacheId: nil)
    }

    func download(_ router: APIConfiguration) -> AsyncThrowingStream<DownloadEvent, any Error> {
        download(router, to: nil)
    }

    /// Typed-throws variant: the compiler knows the error is a ``NetXError``, no casting needed.
    /// ```swift
    /// do {
    ///     let user: User = try await client.request(UserRouter.me)
    /// } catch {
    ///     if error.isUnauthorized { ... }   // `error` is a NetXError
    /// }
    /// ```
    func request<T: Codable>(_ router: APIConfiguration, cacheId: String? = nil) async throws(NetXError) -> T {
        do {
            return try await performURLRequest(router, cacheId: cacheId)
        } catch {
            throw NetXError.map(error)
        }
    }

    /// Fires the request and ignores the body (useful for `204 No Content` endpoints).
    func perform(_ router: APIConfiguration) async throws {
        let _: EmptyResponse = try await performURLRequest(router, cacheId: nil)
    }
}

// MARK: - Multiple requests

public extension URLRequestProtocol {

    /// Performs `routers` concurrently (at most `maxConcurrency` at a time) and returns the decoded results in the
    /// same order. Fails fast: the first error cancels the remaining requests.
    func performURLRequests<T: Codable & Sendable>(_ routers: [any APIConfiguration], maxConcurrency: Int = 4) async throws -> [T] {
        guard !routers.isEmpty else { return [] }
        let window = max(1, maxConcurrency)

        return try await withThrowingTaskGroup(of: (Int, T).self) { group in
            var results = [T?](repeating: nil, count: routers.count)
            var nextIndex = 0

            while nextIndex < min(window, routers.count) {
                let index = nextIndex
                let router = routers[index]
                nextIndex += 1
                group.addTask {
                    let value: T = try await self.performURLRequest(router, cacheId: nil)
                    return (index, value)
                }
            }

            while let (index, value) = try await group.next() {
                results[index] = value
                if nextIndex < routers.count {
                    let pendingIndex = nextIndex
                    let router = routers[pendingIndex]
                    nextIndex += 1
                    group.addTask {
                        let value: T = try await self.performURLRequest(router, cacheId: nil)
                        return (pendingIndex, value)
                    }
                }
            }
            return results.compactMap { $0 }
        }
    }

    /// Like ``performURLRequests(_:maxConcurrency:)`` but never throws: each slot holds either the value or its error.
    func performURLRequestsCollectingResults<T: Codable & Sendable>(_ routers: [any APIConfiguration], maxConcurrency: Int = 4) async -> [Result<T, NetXError>] {
        guard !routers.isEmpty else { return [] }
        let window = max(1, maxConcurrency)

        return await withTaskGroup(of: (Int, Result<T, NetXError>).self) { group in
            var results = [Result<T, NetXError>?](repeating: nil, count: routers.count)
            var nextIndex = 0

            func makeTask(_ index: Int) -> @Sendable () async -> (Int, Result<T, NetXError>) {
                let router = routers[index]
                return {
                    do {
                        let value: T = try await self.performURLRequest(router, cacheId: nil)
                        return (index, .success(value))
                    } catch {
                        return (index, .failure(NetXError.map(error)))
                    }
                }
            }

            while nextIndex < min(window, routers.count) {
                group.addTask(operation: makeTask(nextIndex))
                nextIndex += 1
            }

            while let (index, result) = await group.next() {
                results[index] = result
                if nextIndex < routers.count {
                    group.addTask(operation: makeTask(nextIndex))
                    nextIndex += 1
                }
            }
            return results.map { $0 ?? .failure(.networkFailed(reason: .cancelled)) }
        }
    }

    /// Performs two requests concurrently.
    func performURLRequests<A: Codable & Sendable, B: Codable & Sendable>(_ first: APIConfiguration, _ second: APIConfiguration) async throws -> (A, B) {
        async let a: A = performURLRequest(first, cacheId: nil)
        async let b: B = performURLRequest(second, cacheId: nil)
        return try await (a, b)
    }

    /// Performs three requests concurrently.
    func performURLRequests<A: Codable & Sendable, B: Codable & Sendable, C: Codable & Sendable>(_ first: APIConfiguration, _ second: APIConfiguration, _ third: APIConfiguration) async throws -> (A, B, C) {
        async let a: A = performURLRequest(first, cacheId: nil)
        async let b: B = performURLRequest(second, cacheId: nil)
        async let c: C = performURLRequest(third, cacheId: nil)
        return try await (a, b, c)
    }
}

// MARK: - Combine

#if canImport(Combine)
public extension URLRequestProtocol {

    /// Combine bridge (iOS 13+). The request starts on subscription and is cancelled when the subscription is.
    func publisher<T: Codable & Sendable>(for router: APIConfiguration, cacheId: String? = nil) -> AnyPublisher<T, NetXError> {
        Deferred { [self] in
            let runningTask = Locked<Task<Void, Never>?>(nil)
            return Future<T, NetXError> { promise in
                // Combine's Promise is not marked @Sendable although Future serializes its invocation.
                let fulfill = UncheckedSendable(promise)
                runningTask.value = Task {
                    do {
                        let value: T = try await self.performURLRequest(router, cacheId: cacheId)
                        fulfill.value(.success(value))
                    } catch {
                        fulfill.value(.failure(NetXError.map(error)))
                    }
                }
            }
            .handleEvents(receiveCancel: {
                runningTask.value?.cancel()
            })
        }
        .eraseToAnyPublisher()
    }
}
#endif
