import Foundation
import Testing
@testable import NetX

@Suite("Concurrency control & batching", .tags(.concurrency))
struct ConcurrencyTests {
    let server = MockServer()

    private func slowItems(delay: TimeInterval = 0.05) {
        server.respond("GET", nil) { request in
            try await TestSupport.sleep(delay)
            let id = Int(request.url!.lastPathComponent) ?? -1
            return .json(Item(id: id, name: "item-\(id)"))
        }
    }

    @Test func maxConcurrentRequestsIsEnforced() async throws {
        let client = TestSupport.makeClient { $0.maxConcurrentRequests = 2 }
        slowItems()
        let routers = (0..<6).map { TestRouter(server: server, path: "items/\($0)") }
        let items: [Item] = try await client.performURLRequests(routers, maxConcurrency: 6)
        #expect(items.map(\.id) == Array(0..<6))
        #expect(server.maxObservedConcurrency <= 2)
        #expect(server.maxObservedConcurrency >= 1)
    }

    @Test func requestsRunInParallelByDefault() async throws {
        let client = TestSupport.makeClient()
        slowItems()
        let routers = (0..<6).map { TestRouter(server: server, path: "items/\($0)") }
        let _: [Item] = try await client.performURLRequests(routers, maxConcurrency: 6)
        #expect(server.maxObservedConcurrency >= 2)
    }

    @Test func batchPreservesOrderRegardlessOfCompletionOrder() async throws {
        let client = TestSupport.makeClient()
        server.respond("GET", nil) { request in
            let id = Int(request.url!.lastPathComponent)!
            try await TestSupport.sleep(Double(10 - id) * 0.01)
            return .json(Item(id: id, name: "item-\(id)"))
        }
        let routers = (0..<10).map { TestRouter(server: server, path: "items/\($0)") }
        let items: [Item] = try await client.performURLRequests(routers, maxConcurrency: 3)
        #expect(items.map(\.id) == Array(0..<10))
    }

    @Test func batchFailsFast() async {
        let client = TestSupport.makeClient()
        slowItems()
        server.stub("GET", "/items/3", .status(500))
        let routers = (0..<6).map { TestRouter(server: server, path: "items/\($0)").with { $0.retryPolicy = RetryPolicy.none } }
        let error = await #expect(throws: NetXError.self) {
            let _: [Item] = try await client.performURLRequests(routers)
        }
        #expect(error?.statusCode == 500)
    }

    @Test func collectingResultsReportsEveryOutcome() async throws {
        let client = TestSupport.makeClient()
        slowItems(delay: 0.01)
        server.stub("GET", "/items/1", .status(404))
        let routers = (0..<3).map { TestRouter(server: server, path: "items/\($0)") }
        let results: [Result<Item, NetXError>] = await client.performURLRequestsCollectingResults(routers)
        #expect(results.count == 3)
        #expect(try results[0].get().id == 0)
        #expect(try results[2].get().id == 2)
        guard case .failure(let error) = results[1] else {
            Issue.record("Expected a failure for item 1")
            return
        }
        #expect(error.statusCode == 404)
    }

    @Test func emptyBatchReturnsEmpty() async throws {
        let client = TestSupport.makeClient()
        let items: [Item] = try await client.performURLRequests([])
        #expect(items.isEmpty)
        let results: [Result<Item, NetXError>] = await client.performURLRequestsCollectingResults([])
        #expect(results.isEmpty)
    }

    @Test func tuplesOfHeterogeneousRequests() async throws {
        let client = TestSupport.makeClient()
        server.stub("GET", "/item", .json(Item(id: 1, name: "one")))
        server.stub("GET", "/list", .json(Envelope(data: [Item(id: 2, name: "two")])))
        server.stub("GET", "/text", .text("plain"))

        let (item, list): (Item, Envelope<[Item]>) = try await client.performURLRequests(
            TestRouter(server: server, path: "item"), TestRouter(server: server, path: "list"))
        #expect(item.id == 1)
        #expect(list.data.first?.id == 2)

        let (a, b, c): (Item, Envelope<[Item]>, String) = try await client.performURLRequests(
            TestRouter(server: server, path: "item"), TestRouter(server: server, path: "list"), TestRouter(server: server, path: "text"))
        #expect(a.id == 1 && b.data.count == 1 && c == "plain")
    }

    @Test func cancellationPropagatesToTheRequest() async throws {
        let client = TestSupport.makeClient()
        let interrupted = Locked(false)
        server.respond("GET", "/slow") { _ in
            do {
                try await TestSupport.sleep(1)
            } catch {
                interrupted.value = true
                throw error
            }
            return .json(Item(id: 1, name: "late"))
        }
        let task = Task { () throws -> Item in try await client.performURLRequest(TestRouter(server: server, path: "slow")) }
        try await TestSupport.sleep(0.05)
        task.cancel()
        let error = await #expect(throws: NetXError.self) { try await task.value }
        #expect(error?.isCancelled == true)
        await TestSupport.waitUntil { interrupted.value }
        #expect(interrupted.value, "cancelling the task must cancel the underlying transfer")
        await TestSupport.waitUntil { client.metrics.snapshot().cancelled == 1 }
        #expect(client.metrics.snapshot().cancelled == 1)
    }

    @Test func typedThrowsRequestExposesNetXErrorWithoutCasting() async {
        let client = TestSupport.makeClient()
        server.stub("GET", "/missing", .status(404))
        do {
            let _: Item = try await client.request(TestRouter(server: server, path: "missing"))
            Issue.record("Expected a 404 failure")
        } catch {
            #expect(error.statusCode == 404)
            #expect(!error.isRetryable)
        }
    }

    @Test func semaphoreIsFIFOAndCancellable() async throws {
        let semaphore = AsyncSemaphore(limit: 1)
        try await semaphore.acquire()
        #expect(await semaphore.inUse == 1)

        let waiter = Task { try await semaphore.acquire() }
        try await TestSupport.sleep(0.02)
        #expect(await semaphore.waiting == 1)
        waiter.cancel()
        await #expect(throws: CancellationError.self) { try await waiter.value }
        #expect(await semaphore.waiting == 0)

        let second = Task { try await semaphore.acquire() }
        try await TestSupport.sleep(0.02)
        await semaphore.release()
        try await second.value
        #expect(await semaphore.inUse == 1)
        await semaphore.release()
        #expect(await semaphore.inUse == 0)
    }

    @Test func counterWorksAcrossThreads() async {
        let counter = NetXCounter()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<50 {
                group.addTask { for _ in 0..<100 { counter.increment() } }
            }
        }
        #expect(counter.value == 5_000)
        counter.reset()
        #expect(counter.value == 0)
    }

    @Test func cancelledWaitersDoNotLeakPermits() async throws {
        let client = TestSupport.makeClient { $0.maxConcurrentRequests = 1 }
        server.respond("GET", nil) { _ in
            try await TestSupport.sleep(0.3)
            return .json(Item(id: 1, name: "slow"))
        }
        let first = Task { () throws -> Item in try await client.performURLRequest(TestRouter(server: server, path: "a")) }
        await TestSupport.waitUntil { server.requestCount(path: "a") == 1 }

        let waiting = Task { () throws -> Item in try await client.performURLRequest(TestRouter(server: server, path: "b")) }
        try await TestSupport.sleep(0.05)
        waiting.cancel()
        _ = await #expect(throws: NetXError.self) { try await waiting.value }

        // A third request must still wait for the first one: the cancelled waiter must not have freed a permit.
        let third = Task { () throws -> Item in try await client.performURLRequest(TestRouter(server: server, path: "c")) }
        _ = try await first.value
        _ = try await third.value
        #expect(server.maxObservedConcurrency == 1)
        #expect(server.requestCount(path: "b") == 0)
    }
}
