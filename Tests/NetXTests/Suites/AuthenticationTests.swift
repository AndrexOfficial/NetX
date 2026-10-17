import Foundation
import Testing
@testable import NetX

@Suite("Authentication & token refresh", .tags(.auth))
struct AuthenticationTests {
    let server = MockServer()
    let client = TestSupport.makeClient()

    private func authenticated(_ store: TokenStore, path: String = "me") -> TestRouter {
        TestRouter(server: server, path: path).with {
            $0.needAuth = true
            $0.tokenStore = store
        }
    }

    /// Answers 401 to every token except `accepted`.
    private func stubProtectedRoute(_ path: String? = nil, accepting accepted: String) {
        server.respond("GET", path) { request in
            let header = request.value(forHTTPHeaderField: "Authorization") ?? ""
            guard header == "Bearer \(accepted)" else {
                return .json(["error": true, "reason": "Unauthorized"] as [String: AnyCodable], status: 401)
            }
            return .json(Item(id: 1, name: header))
        }
    }

    @Test func sendsTheBearerToken() async throws {
        let store = TokenStore(token: "token-1")
        stubProtectedRoute(accepting: "token-1")
        let item: Item = try await client.performURLRequest(authenticated(store))
        #expect(item.name == "Bearer token-1")
    }

    @Test func refreshesOnceAndRetriesWithTheNewToken() async throws {
        let store = TokenStore(token: "token-1")
        stubProtectedRoute(accepting: "token-2")
        let item: Item = try await client.performURLRequest(authenticated(store))
        #expect(item.name == "Bearer token-2")
        #expect(store.refreshCount == 1)
        #expect(server.requestCount(path: "me") == 2)
        #expect(server.lastRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer token-2")
    }

    @Test func concurrentUnauthorizedRequestsShareASingleRefresh() async throws {
        let store = TokenStore(token: "token-1", refreshDelay: 0.1)
        stubProtectedRoute(accepting: "token-2")

        let names = try await withThrowingTaskGroup(of: String.self) { group in
            for index in 0..<10 {
                group.addTask {
                    let item: Item = try await client.performURLRequest(authenticated(store, path: "items/\(index)"))
                    return item.name
                }
            }
            var collected: [String] = []
            for try await name in group { collected.append(name) }
            return collected
        }

        #expect(names.count == 10)
        #expect(names.allSatisfy { $0 == "Bearer token-2" })
        #expect(store.refreshCount == 1, "every 401 must wait for the same refresh")
        #expect(server.receivedRequests.count == 20)
    }

    @Test func failedRefreshSurfacesTheServerMessage() async {
        let store = TokenStore(token: "token-1", refreshSucceeds: false)
        stubProtectedRoute(accepting: "never")
        let error = await #expect(throws: NetXError.self) {
            let _: Item = try await client.performURLRequest(authenticated(store))
        }
        #expect(error?.isUnauthorized == true)
        #expect(error?.statusCode == 401)
        #expect(error?.errorDescription == "Unauthorized")
        #expect(store.refreshCount == 1)
        #expect(server.requestCount(path: "me") == 1)
    }

    @Test func failedRefreshWithoutBodyIsExpiredToken() async {
        let store = TokenStore(token: "token-1", refreshSucceeds: false)
        server.stub("GET", "/me", .status(401))
        let error = await #expect(throws: NetXError.self) {
            let _: Item = try await client.performURLRequest(authenticated(store))
        }
        guard case .networkFailed(reason: .expiredToken)? = error else {
            Issue.record("Expected expiredToken, got \(String(describing: error))")
            return
        }
        #expect(error?.isUnauthorized == true)
    }

    @Test func refreshErrorsAreMapped() async {
        let store = TokenStore(token: "token-1")
        store.failRefresh(with: URLError(.timedOut))
        server.stub("GET", "/me", .status(401))
        let error = await #expect(throws: NetXError.self) {
            let _: Item = try await client.performURLRequest(authenticated(store))
        }
        #expect(error?.isTimeout == true)
    }

    @Test func tokenBelievedValidIsRetriedOnceWithoutRefreshing() async throws {
        let store = TokenStore(token: "token-1", isValid: true)
        server.stubSequence("GET", "/me", [.status(401), .json(Item(id: 1, name: "ok"))])
        let item: Item = try await client.performURLRequest(authenticated(store))
        #expect(item.name == "ok")
        #expect(store.refreshCount == 0)
        #expect(server.requestCount(path: "me") == 2)
    }

    @Test func tokenRefreshedElsewhereSkipsTheRefresh() async throws {
        let store = TokenStore(token: "token-1")
        server.respond("GET", "/me") { request in
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer token-1" {
                store.set(token: "token-9") // another flow refreshed the token meanwhile
                return .status(401)
            }
            return .json(Item(id: 1, name: request.value(forHTTPHeaderField: "Authorization") ?? ""))
        }
        let item: Item = try await client.performURLRequest(authenticated(store))
        #expect(item.name == "Bearer token-9")
        #expect(store.refreshCount == 0)
        #expect(server.requestCount(path: "me") == 2)
    }

    @Test func unauthorizedIsHandledOnlyOncePerRequest() async {
        let store = TokenStore(token: "token-1")
        server.stub("GET", "/me", .status(401))
        let error = await #expect(throws: NetXError.self) {
            let _: Item = try await client.performURLRequest(authenticated(store))
        }
        #expect(error?.isUnauthorized == true)
        #expect(store.refreshCount == 1)
        #expect(server.requestCount(path: "me") == 2)
    }

    @Test func responseAuthorizationHeaderIsForwardedToTheRouter() async throws {
        let store = TokenStore(token: "token-1")
        server.stub("GET", "/me", .json(Item(id: 1, name: "ok"), headers: ["Authorization": "Bearer rotated"]))
        let _: Item = try await client.performURLRequest(authenticated(store))
        #expect(store.receivedTokens.last == "Bearer rotated")
    }

    @Test func tokenRefreshCoordinatorIsSingleFlight() async throws {
        let coordinator = TokenRefreshCoordinator()
        let calls = Locked(0)
        let results = try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<5 {
                group.addTask {
                    try await coordinator.refresh {
                        calls.withLock { $0 += 1 }
                        try await TestSupport.sleep(0.05)
                        return true
                    }
                }
            }
            var all: [Bool] = []
            for try await result in group { all.append(result) }
            return all
        }
        #expect(results == [true, true, true, true, true])
        #expect(calls.value == 1)
        #expect(await coordinator.isRefreshing == false)
    }

    @Test func cancellingTheRequestThatStartedTheRefreshKeepsItSingleFlight() async throws {
        let store = TokenStore(token: "token-1", refreshDelay: 0.3)
        stubProtectedRoute(accepting: "token-2")

        let starter = Task { () throws -> Item in try await client.performURLRequest(authenticated(store, path: "first")) }
        await TestSupport.waitUntil { store.refreshCount == 1 }
        starter.cancel()
        _ = await #expect(throws: NetXError.self) { try await starter.value }

        // Arrives while the refresh started by the cancelled request is still running: it must join it, not start another.
        let follower: Item = try await client.performURLRequest(authenticated(store, path: "second"))
        #expect(follower.name == "Bearer token-2")
        #expect(store.refreshCount == 1, "a cancelled caller must not reset the single-flight refresh")
    }
}

/// Minimal type-erased Codable for ad-hoc JSON payloads in tests.
struct AnyCodable: Codable, Sendable, ExpressibleByBooleanLiteral, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral {
    enum Value: Sendable { case bool(Bool), string(String), int(Int) }
    let value: Value

    init(booleanLiteral value: Bool) { self.value = .bool(value) }
    init(stringLiteral value: String) { self.value = .string(value) }
    init(integerLiteral value: Int) { self.value = .int(value) }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let bool = try? container.decode(Bool.self) { value = .bool(bool) }
        else if let int = try? container.decode(Int.self) { value = .int(int) }
        else { value = .string(try container.decode(String.self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch value {
        case .bool(let bool): try container.encode(bool)
        case .string(let string): try container.encode(string)
        case .int(let int): try container.encode(int)
        }
    }
}
