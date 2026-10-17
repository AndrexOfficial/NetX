import Foundation
import Testing
@testable import NetX

@Suite("In-flight request deduplication", .tags(.concurrency))
struct DeduplicationTests {
    let server = MockServer()

    private func fanOut(_ count: Int, _ client: URLRequestClient, _ router: @escaping @Sendable (Int) -> TestRouter) async throws -> [Item] {
        try await withThrowingTaskGroup(of: Item.self) { group in
            for index in 0..<count {
                group.addTask { try await client.performURLRequest(router(index)) }
            }
            var items: [Item] = []
            for try await item in group { items.append(item) }
            return items
        }
    }

    @Test func identicalConcurrentGETsShareOneNetworkCall() async throws {
        let client = TestSupport.makeClient()
        server.respond("GET", "/slow") { _ in
            try await TestSupport.sleep(0.1)
            return .json(Item(id: 7, name: "shared"))
        }
        let items = try await fanOut(20, client) { _ in TestRouter(server: server, path: "slow") }
        #expect(items.count == 20)
        #expect(items.allSatisfy { $0.id == 7 })
        #expect(server.requestCount(path: "slow") == 1)
        #expect(client.metrics.snapshot().deduplicated == 19)
    }

    @Test func differentURLsAreNotShared() async throws {
        let client = TestSupport.makeClient()
        server.respond("GET", nil) { request in
            try await TestSupport.sleep(0.05)
            return .json(Item(id: Int(request.url!.lastPathComponent)!, name: "x"))
        }
        let items = try await fanOut(5, client) { index in TestRouter(server: server, path: "items/\(index)") }
        #expect(Set(items.map(\.id)) == Set(0..<5))
        #expect(server.receivedRequests.count == 5)
    }

    @Test func postRequestsAreNeverShared() async throws {
        let client = TestSupport.makeClient()
        server.respond("POST", "/orders") { _ in
            try await TestSupport.sleep(0.05)
            return .json(Item(id: 1, name: "created"))
        }
        _ = try await fanOut(5, client) { _ in TestRouter(server: server, path: "orders", method: .post) }
        #expect(server.requestCount(path: "orders") == 5)
    }

    @Test func differentCredentialsAreNotShared() async throws {
        let client = TestSupport.makeClient()
        server.respond("GET", "/me") { request in
            try await TestSupport.sleep(0.05)
            return .json(Item(id: 1, name: request.value(forHTTPHeaderField: "Authorization") ?? ""))
        }
        let items = try await fanOut(2, client) { index in
            TestRouter(server: server, path: "me").with {
                $0.needAuth = true
                $0.tokenStore = TokenStore(token: "user-\(index)")
            }
        }
        #expect(Set(items.map(\.name)) == ["Bearer user-0", "Bearer user-1"])
        #expect(server.requestCount(path: "me") == 2)
    }

    @Test func deduplicationCanBeDisabled() async throws {
        let client = TestSupport.makeClient { $0.deduplicatesInFlightRequests = false }
        server.respond("GET", "/slow") { _ in
            try await TestSupport.sleep(0.05)
            return .json(Item(id: 1, name: "x"))
        }
        _ = try await fanOut(5, client) { _ in TestRouter(server: server, path: "slow") }
        #expect(server.requestCount(path: "slow") == 5)
    }

    @Test func followersCompleteEvenWhenTheLeaderIsCancelled() async throws {
        let client = TestSupport.makeClient()
        server.respond("GET", "/slow") { _ in
            try await TestSupport.sleep(0.15)
            return .json(Item(id: 42, name: "leader-free"))
        }
        let router = TestRouter(server: server, path: "slow")

        let leader = Task { () throws -> Item in try await client.performURLRequest(router) }
        try await TestSupport.sleep(0.02)
        let follower = Task { () throws -> Item in try await client.performURLRequest(router) }
        try await TestSupport.sleep(0.02)
        leader.cancel()

        let followerItem = try await follower.value
        #expect(followerItem.id == 42)
        let leaderError = await #expect(throws: NetXError.self) { try await leader.value }
        #expect(leaderError?.isCancelled == true)
        #expect(server.requestCount(path: "slow") == 1)
    }

    @Test func registryTracksInFlightKeys() async throws {
        let registry = InFlightRequestRegistry()
        let response = RawResponse(data: Data(), statusCode: 200, headers: [:], url: nil, mimeType: nil)
        let (result, shared) = try await registry.perform(key: "k") { response }
        #expect(result.statusCode == 200)
        #expect(!shared)
        #expect(await registry.count == 0)
    }
}
