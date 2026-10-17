import Foundation
import Testing
@testable import NetX

@Suite("Metrics, logging & interceptors", .tags(.observability))
struct ObservabilityTests {
    let server = MockServer()

    @Test func metricsCountEveryOutcome() async throws {
        let client = TestSupport.makeClient { $0.needsRetry = false }
        server.stub("GET", "/ok", .json(Item(id: 1, name: "ok")))
        server.stub("GET", "/missing", .status(404))

        let cachedRouter = TestRouter(server: server, path: "ok").with { $0.responseCachePolicy = .cacheFirst(maxAge: 60) }
        let _: Item = try await client.performURLRequest(cachedRouter)
        let _: Item = try await client.performURLRequest(cachedRouter)
        let _: Item = try await client.performURLRequest(TestRouter(server: server, path: "ok").with { $0.urlParameters = ["v": "2"] })
        await #expect(throws: NetXError.self) {
            let _: Item = try await client.performURLRequest(TestRouter(server: server, path: "missing"))
        }

        let snapshot = client.metrics.snapshot()
        #expect(snapshot.totalRequests == 4)
        #expect(snapshot.succeeded == 3)
        #expect(snapshot.failed == 1)
        #expect(snapshot.cacheHits == 1)
        #expect(snapshot.recent.count == 4)
        #expect(snapshot.successRate == 0.75)
        #expect(snapshot.averageDuration >= 0)
        #expect(snapshot.p95Duration >= snapshot.recent.map(\.duration).min() ?? 0)
        #expect(snapshot.recent.last?.outcome == .failure(statusCode: 404, description: snapshot.recent.last?.outcome.failureDescription ?? ""))
    }

    @Test func retriesAreCounted() async throws {
        let client = TestSupport.makeClient()
        server.stubSequence("GET", "/flaky", [.status(503), .json(Item(id: 1, name: "ok"))])
        let response = try await client.performRawRequest(TestRouter(server: server, path: "flaky"))
        #expect(response.retryCount == 1)
        #expect(client.metrics.snapshot().retries == 1)
    }

    @Test func transportMetricsAreCollectedOnTheModernPath() async throws {
        guard #available(iOS 15, *) else { return }
        let client = TestSupport.makeClient()
        server.stub("GET", "/ok", .json(Item(id: 1, name: "ok")))
        let response = try await client.performRawRequest(TestRouter(server: server, path: "ok"))
        let metrics = try #require(response.transportMetrics)
        #expect(metrics.taskDuration >= 0)
        #expect(!metrics.summary.isEmpty)
    }

    @Test func legacyTransportPathWorks() async throws {
        let client = TestSupport.makeClient { $0.forcesLegacyTransport = true }
        server.stub("GET", "/ok", .json(Item(id: 1, name: "legacy")))
        let response = try await client.performRawRequest(TestRouter(server: server, path: "ok"))
        #expect(response.statusCode == 200)
        #expect(response.transportMetrics == nil)
        #expect(try response.decode(Item.self).name == "legacy")
    }

    @Test func legacyTransportHonorsCancellation() async throws {
        let client = TestSupport.makeClient { $0.forcesLegacyTransport = true }
        server.respond("GET", "/slow") { _ in
            try await TestSupport.sleep(1)
            return .json(Item(id: 1, name: "late"))
        }
        let task = Task { () throws -> Item in try await client.performURLRequest(TestRouter(server: server, path: "slow")) }
        try await TestSupport.sleep(0.05)
        task.cancel()
        let error = await #expect(throws: NetXError.self) { try await task.value }
        #expect(error?.isCancelled == true)
    }

    @Test func metricsUpdatesStreamEmitsSnapshots() async throws {
        let client = TestSupport.makeClient()
        server.stub("GET", "/ok", .json(Item(id: 1, name: "ok")))
        let updates = client.metrics.updates()
        var iterator = updates.makeAsyncIterator()
        #expect(await iterator.next()?.totalRequests == 0)
        let _: Item = try await client.performURLRequest(TestRouter(server: server, path: "ok"))
        #expect(await iterator.next()?.totalRequests == 1)
    }

    @Test func metricsCanBeDisabledAndReset() async throws {
        let client = TestSupport.makeClient { $0.collectsMetrics = false }
        server.stub("GET", "/ok", .json(Item(id: 1, name: "ok")))
        let _: Item = try await client.performURLRequest(TestRouter(server: server, path: "ok"))
        #expect(client.metrics.snapshot().totalRequests == 0)

        let store = NetXMetricsStore(capacity: 2)
        for index in 0..<3 {
            store.record(RequestMetrics(startedAt: Date(), method: "GET", url: nil, duration: Double(index), outcome: .success(statusCode: 200),
                                        retryCount: 0, servedFromCache: false, deduplicated: false, responseBytes: 10, transport: nil))
        }
        #expect(store.snapshot().recent.count == 2)
        #expect(store.snapshot().totalRequests == 3)
        #expect(store.snapshot().bytesReceived == 30)
        store.reset()
        #expect(store.snapshot().totalRequests == 0)
    }

    @Test func loggerHidesSensitiveHeaders() {
        let logger = NetXLogger(level: .debug)
        let hidden = logger.hide(["Authorization": "Bearer x", "X-Api-Key": "k", "Accept": "json", "cookie": "session=1"])
        #expect(hidden["Authorization"] == "<hidden>")
        #expect(hidden["X-Api-Key"] == "<hidden>")
        #expect(hidden["cookie"] == "<hidden>")
        #expect(hidden["Accept"] == "json")
        #expect(logger.isEnabled(.debug))
        #expect(!NetXLogger(level: .off).isEnabled(.error))
        #expect(NetXLogger(level: .info).limited(to: .error).level == .error)
    }

    @Test func durationFormattingUsesTrafficLights() {
        #expect(NetXLogger.formatDuration(0.5).contains("✅"))
        #expect(NetXLogger.formatDuration(7).contains("⚠️"))
        #expect(NetXLogger.formatDuration(12).contains("❌"))
    }

    @Test func fingerprintIsStableAndSensitiveToRelevantParts() throws {
        let base = TestRouter(baseURL: "https://api.example.com", path: "items").with {
            $0.urlMethod = .post
            $0.jsonBody = ["a": "1"]
            $0.commonHeaders = ["Accept": "application/json", "X-Trace": "ignored"]
        }
        let configuration = TestSupport.makeConfigurator()
        let first = RequestFingerprint.make(for: try RequestBuilder.makeRequest(router: base, configuration: configuration))
        let same = RequestFingerprint.make(for: try RequestBuilder.makeRequest(router: base.with { $0.commonHeaders?["X-Trace"] = "different" }, configuration: configuration))
        let otherBody = RequestFingerprint.make(for: try RequestBuilder.makeRequest(router: base.with { $0.jsonBody = ["a": "2"] }, configuration: configuration))
        let otherAuth = RequestFingerprint.make(for: try RequestBuilder.makeRequest(router: base.with { $0.commonHeaders?["Authorization"] = "Bearer x" }, configuration: configuration))
        #expect(first == same)
        #expect(first != otherBody)
        #expect(first != otherAuth)
        #expect(first.hasPrefix("POST https://api.example.com/items#"))
    }

    @Test func interceptorsAdaptAndObserveRequests() async throws {
        let adapted = Locked(0)
        let received = Locked<[Int]>([])
        let failed = Locked<[Int?]>([])
        let interceptor = ClosureInterceptor(
            adapt: { request, _ in
                adapted.withLock { $0 += 1 }
                var request = request
                request.setValue("trace-1", forHTTPHeaderField: "X-Trace")
                return request
            },
            didReceive: { response, _ in received.withLock { $0.append(response.statusCode) } },
            didFail: { error, _ in failed.withLock { $0.append(error.statusCode) } }
        )
        let client = TestSupport.makeClient {
            $0.interceptors = [interceptor]
            $0.needsRetry = false
        }
        server.respond("GET", "/ok") { request in
            .json(Item(id: 1, name: request.value(forHTTPHeaderField: "X-Trace") ?? "missing"))
        }
        server.stub("GET", "/down", .status(500))

        let item: Item = try await client.performURLRequest(TestRouter(server: server, path: "ok"))
        await #expect(throws: NetXError.self) {
            let _: Item = try await client.performURLRequest(TestRouter(server: server, path: "down"))
        }
        #expect(item.name == "trace-1")
        #expect(adapted.value == 2)
        #expect(received.value == [200])
        #expect(failed.value == [500])
    }

    @Test func interceptorFailuresAbortTheRequest() async {
        struct Rejecting: RequestInterceptor {
            func adapt(_ request: URLRequest, for router: APIConfiguration) async throws -> URLRequest {
                throw NetXError.generic(message: "rejected")
            }
        }
        let client = TestSupport.makeClient { $0.interceptors = [Rejecting()] }
        let error = await #expect(throws: NetXError.self) {
            let _: Item = try await client.performURLRequest(TestRouter(server: server, path: "ok"))
        }
        #expect(error?.errorDescription == "rejected")
        #expect(server.requestCount() == 0)
    }

    @Test func cancelAllRequestsCancelsInFlightTransfers() async throws {
        let client = TestSupport.makeClient()
        server.respond("GET", "/slow") { _ in
            try await TestSupport.sleep(1)
            return .json(Item(id: 1, name: "late"))
        }
        let task = Task { () throws -> Item in try await client.performURLRequest(TestRouter(server: server, path: "slow")) }
        await TestSupport.waitUntil { server.requestCount(path: "slow") == 1 }
        try await TestSupport.sleep(0.05) // let URLSession register the task before cancelling everything
        await client.cancelAllRequests()
        let error = await #expect(throws: NetXError.self) { try await task.value }
        #expect(error?.isCancelled == true)
    }

    @Test func sessionConfigurationFactoryAppliesDefaults() {
        let configuration = URLSessionConfiguration.netxDefault(requiresDNSSECValidation: true, additionalHeaders: ["X-App": "NetX"])
        #expect(configuration.timeoutIntervalForRequest == 30)
        #expect(configuration.httpMaximumConnectionsPerHost == 6)
        #expect(configuration.tlsMinimumSupportedProtocolVersion == .TLSv12)
        #expect(configuration.httpAdditionalHeaders?["X-App"] as? String == "NetX")
        if #available(iOS 16.1, *) {
            #expect(configuration.requiresDNSSECValidation)
        }
    }

    @Test func curlCommandCanOmitHugeBodies() throws {
        let router = TestRouter(baseURL: "https://api.example.com", path: "items").with {
            $0.urlMethod = .post
            $0.bodyAsData = Data(repeating: 0x61, count: 10_000)
        }
        let request = try RequestBuilder.makeRequest(router: router, configuration: TestSupport.makeConfigurator())
        let full = request.cURLCommand()
        let clipped = request.cURLCommand(maxBodyLength: 100)
        #expect(full.contains(String(repeating: "a", count: 10_000)))
        #expect(!clipped.contains(String(repeating: "a", count: 1_000)))
        #expect(clipped.contains("10000 bytes omitted"))
    }

    @Test func snapshotsAreInternallyConsistentUnderConcurrentRecording() async {
        let store = NetXMetricsStore(capacity: 10_000)
        let inconsistencies = Locked(0)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                group.addTask {
                    for _ in 0..<50 {
                        store.record(RequestMetrics(startedAt: Date(), method: "GET", url: nil, duration: 0.01, outcome: .success(statusCode: 200),
                                                    retryCount: 0, servedFromCache: index % 2 == 0, deduplicated: false, responseBytes: 1, transport: nil))
                    }
                }
            }
            group.addTask {
                for _ in 0..<200 {
                    let snapshot = store.snapshot()
                    if snapshot.totalRequests != snapshot.recent.count || snapshot.succeeded != snapshot.totalRequests {
                        inconsistencies.withLock { $0 += 1 }
                    }
                    await Task.yield()
                }
            }
        }
        #expect(inconsistencies.value == 0)
        let final = store.snapshot()
        #expect(final.totalRequests == 1_000)
        #expect(final.recent.count == 1_000)
        #expect(final.cacheHits == 500)
    }

    @Test func infoLogsHideQueryStringsUnlessAllowed() {
        let url = URL(string: "https://api.example.com/search?q=secret&sig=abc#frag")!
        #expect(NetXLogger(level: .info).displayURL(url) == "https://api.example.com/search?…")
        #expect(NetXLogger(level: .debug).displayURL(url) == url.absoluteString)
        #expect(NetXLogger(level: .info, includesQueryInInfoLogs: true).displayURL(url) == url.absoluteString)
        #expect(NetXLogger(level: .info).displayURL(URL(string: "https://api.example.com/plain")!) == "https://api.example.com/plain")
    }
}

private extension RequestMetrics.Outcome {
    var failureDescription: String? {
        if case .failure(_, let description) = self { return description }
        return nil
    }
}
