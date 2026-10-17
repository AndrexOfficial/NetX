import Foundation
import Testing
@testable import NetX

@Suite("Response cache", .tags(.cache))
struct CacheTests {
    let server = MockServer()
    let client = TestSupport.makeClient()

    private func cached(_ path: String, _ policy: ResponseCachePolicy, method: HttpMethod = .get) -> TestRouter {
        TestRouter(server: server, path: path, method: method).with {
            $0.responseCachePolicy = policy
            $0.retryPolicy = RetryPolicy.none
        }
    }

    @Test func cacheFirstServesTheSecondCallFromCache() async throws {
        server.stub("GET", "/profile", .json(Item(id: 1, name: "cached")))
        let router = cached("profile", .cacheFirst(maxAge: 60))
        let first = try await client.performRawRequest(router)
        let second = try await client.performRawRequest(router)
        #expect(!first.isFromCache)
        #expect(second.isFromCache)
        #expect(second.data == first.data)
        #expect(server.requestCount(path: "profile") == 1)
        #expect(client.metrics.snapshot().cacheHits == 1)
    }

    @Test func cacheFirstEntriesExpire() async throws {
        server.stub("GET", "/profile", .json(Item(id: 1, name: "cached")))
        let router = cached("profile", .cacheFirst(maxAge: 0.05))
        let _: Item = try await client.performURLRequest(router)
        try await TestSupport.sleep(0.1)
        let _: Item = try await client.performURLRequest(router)
        #expect(server.requestCount(path: "profile") == 2)
    }

    @Test func networkFirstFallsBackToStaleOnServerError() async throws {
        server.stubSequence("GET", "/feed", [.json(Item(id: 1, name: "fresh")), .status(500)])
        let router = cached("feed", .networkFirst(maxAge: nil))
        let first: Item = try await client.performURLRequest(router)
        let second = try await client.performRawRequest(router)
        #expect(first.name == "fresh")
        #expect(second.isFromCache)
        #expect(try second.decode(Item.self).name == "fresh")
        #expect(server.requestCount(path: "feed") == 2)
    }

    @Test func networkFirstFallsBackToStaleOnTransportError() async throws {
        server.stubSequence("GET", "/feed", [.json(Item(id: 1, name: "fresh")), .failure(.networkConnectionLost)])
        let router = cached("feed", .networkFirst(maxAge: nil))
        let _: Item = try await client.performURLRequest(router)
        let second = try await client.performRawRequest(router)
        #expect(second.isFromCache)
    }

    @Test func networkFirstServesStaleWhenGoingOffline() async throws {
        let monitor = FakeNetworkMonitor(status: NetworkStatus(isReachable: true, interface: .wifi))
        let client = TestSupport.makeClient(monitor: monitor)
        server.stub("GET", "/feed", .json(Item(id: 1, name: "fresh")))
        let router = cached("feed", .networkFirst(maxAge: nil))
        let _: Item = try await client.performURLRequest(router)

        monitor.set(.offline)
        let offlineResponse = try await client.performRawRequest(router)
        #expect(offlineResponse.isFromCache)
        #expect(server.requestCount(path: "feed") == 1)

        let error = await #expect(throws: NetXError.self) {
            let _: Item = try await client.performURLRequest(cached("other", .networkFirst(maxAge: nil)))
        }
        #expect(error?.isConnectionAbsent == true)
    }

    @Test func networkFirstRespectsMaxAgeForFallback() async throws {
        server.stubSequence("GET", "/feed", [.json(Item(id: 1, name: "fresh")), .status(500)])
        let router = cached("feed", .networkFirst(maxAge: 0.01))
        let _: Item = try await client.performURLRequest(router)
        try await TestSupport.sleep(0.05)
        let error = await #expect(throws: NetXError.self) {
            let _: Item = try await client.performURLRequest(router)
        }
        #expect(error?.statusCode == 500)
    }

    @Test func revalidateSendsValidatorsAndServes304FromCache() async throws {
        server.respond("GET", "/doc") { request in
            if request.value(forHTTPHeaderField: "If-None-Match") == "\"v1\"" {
                return .status(304)
            }
            return .json(Item(id: 1, name: "v1"), headers: ["ETag": "\"v1\"", "Last-Modified": "Wed, 21 Oct 2015 07:28:00 GMT"])
        }
        let router = cached("doc", .revalidate(maxAge: nil))
        let first = try await client.performRawRequest(router)
        let second = try await client.performRawRequest(router)

        #expect(!first.isFromCache)
        #expect(second.isFromCache)
        #expect(second.statusCode == 200)
        #expect(try second.decode(Item.self).name == "v1")
        #expect(server.requestCount(path: "doc") == 2)
        let revalidation = try #require(server.lastRequest)
        #expect(revalidation.value(forHTTPHeaderField: "If-None-Match") == "\"v1\"")
        #expect(revalidation.value(forHTTPHeaderField: "If-Modified-Since") == "Wed, 21 Oct 2015 07:28:00 GMT")
    }

    @Test func revalidateWithinMaxAgeSkipsTheNetwork() async throws {
        server.stub("GET", "/doc", .json(Item(id: 1, name: "v1"), headers: ["ETag": "\"v1\""]))
        let router = cached("doc", .revalidate(maxAge: 60))
        let _: Item = try await client.performURLRequest(router)
        let second = try await client.performRawRequest(router)
        #expect(second.isFromCache)
        #expect(server.requestCount(path: "doc") == 1)
    }

    @Test func cacheOnlyThrowsOnMiss() async {
        let error = await #expect(throws: NetXError.self) {
            let _: Item = try await client.performURLRequest(cached("missing", .cacheOnly))
        }
        guard case .networkFailed(reason: .cacheMiss)? = error else {
            Issue.record("Expected cacheMiss, got \(String(describing: error))")
            return
        }
        #expect(server.requestCount() == 0)
    }

    @Test func cacheOnlyServesPreviouslyStoredEntries() async throws {
        server.stub("GET", "/profile", .json(Item(id: 1, name: "stored")))
        let _: Item = try await client.performURLRequest(cached("profile", .cacheFirst(maxAge: 60)))
        let item: Item = try await client.performURLRequest(cached("profile", .cacheOnly))
        #expect(item.name == "stored")
        #expect(server.requestCount(path: "profile") == 1)
    }

    @Test func noStoreDirectiveIsRespected() async throws {
        server.stub("GET", "/secret", .json(Item(id: 1, name: "s"), headers: ["Cache-Control": "no-store"]))
        let router = cached("secret", .cacheFirst(maxAge: 60))
        let _: Item = try await client.performURLRequest(router)
        let _: Item = try await client.performURLRequest(router)
        #expect(server.requestCount(path: "secret") == 2)
    }

    @Test func serverMaxAgeIsUsedWhenPolicyHasNoLimit() async throws {
        let entry = CachedResponse(data: Data(), statusCode: 200, headers: ["Cache-Control": "public, max-age=60"], url: nil, mimeType: nil,
                                   storedAt: Date(timeIntervalSinceNow: -120))
        #expect(entry.cacheControlMaxAge == 60)
        #expect(!entry.isFresh(maxAge: nil))
        #expect(entry.isFresh(maxAge: 300))
        #expect(entry.isStorable)
    }

    @Test func explicitCacheIdSharesEntriesAcrossRoutes() async throws {
        server.stub("GET", nil, .json(Item(id: 1, name: "shared")))
        let _: Item = try await client.performURLRequest(cached("a", .cacheFirst(maxAge: 60)), cacheId: "profile")
        let fromB: Item = try await client.performURLRequest(cached("b", .cacheFirst(maxAge: 60)), cacheId: "profile")
        #expect(fromB.name == "shared")
        #expect(server.requestCount(path: "b") == 0)
    }

    @Test func postIsCachedOnlyWithAnExplicitCacheId() async throws {
        server.stub("POST", "/search", .json(Item(id: 1, name: "result")))
        let router = cached("search", .cacheFirst(maxAge: 60), method: .post)
        let _: Item = try await client.performURLRequest(router)
        let _: Item = try await client.performURLRequest(router)
        #expect(server.requestCount(path: "search") == 2)

        let _: Item = try await client.performURLRequest(router, cacheId: "search:q")
        let _: Item = try await client.performURLRequest(router, cacheId: "search:q")
        #expect(server.requestCount(path: "search") == 3)
    }

    @Test func clearCacheForcesANewRequest() async throws {
        server.stub("GET", "/profile", .json(Item(id: 1, name: "x")))
        let router = cached("profile", .cacheFirst(maxAge: 60))
        let _: Item = try await client.performURLRequest(router)
        await client.clearCache()
        let _: Item = try await client.performURLRequest(router)
        #expect(server.requestCount(path: "profile") == 2)
        #expect(await client.responseCache.count == 1)
    }

    @Test func routerCacheHookReceivesTheCacheId() async throws {
        let received = Locked<[String?]>([])
        server.stub("GET", "/profile", .json(Item(id: 1, name: "x")))
        let router = TestRouter(server: server, path: "profile").with {
            $0.cacheHook = { cacheId in received.withLock { $0.append(cacheId) } }
        }
        let _: Item = try await client.performURLRequest(router, cacheId: "abc")
        #expect(received.value == ["abc"])
    }

    @Test func lruEvictionHonorsCountLimit() async {
        let cache = ResponseCache(configuration: .init(countLimit: 2))
        func entry(_ name: String) -> CachedResponse {
            CachedResponse(data: Data(name.utf8), statusCode: 200, headers: [:], url: nil, mimeType: nil)
        }
        await cache.store(entry("a"), for: "a")
        await cache.store(entry("b"), for: "b")
        _ = await cache.response(for: "a", maxAge: nil) // touch "a" so "b" becomes the least recently used
        await cache.store(entry("c"), for: "c")
        #expect(await cache.count == 2)
        #expect(await cache.response(for: "b", maxAge: nil) == nil)
        #expect(await cache.response(for: "a", maxAge: nil) != nil)
        #expect(await cache.response(for: "c", maxAge: nil) != nil)
    }

    @Test func evictionHonorsTotalCostLimit() async {
        let cache = ResponseCache(configuration: .init(countLimit: 10, totalCostLimit: 10))
        await cache.store(CachedResponse(data: Data(repeating: 0, count: 6), statusCode: 200, headers: [:], url: nil, mimeType: nil), for: "first")
        await cache.store(CachedResponse(data: Data(repeating: 0, count: 6), statusCode: 200, headers: [:], url: nil, mimeType: nil), for: "second")
        #expect(await cache.count == 1)
        #expect(await cache.response(for: "second", maxAge: nil) != nil)
        await cache.store(CachedResponse(data: Data(repeating: 0, count: 11), statusCode: 200, headers: [:], url: nil, mimeType: nil), for: "huge")
        #expect(await cache.response(for: "huge", maxAge: nil) == nil)
    }
}
