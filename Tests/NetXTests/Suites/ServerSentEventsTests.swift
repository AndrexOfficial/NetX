import Foundation
import Testing
@testable import NetX

@Suite("Server-Sent Events", .tags(.streaming))
struct ServerSentEventsTests {
    let server = MockServer()

    private static let canonicalStream = ": welcome comment\ndata: first\n\n"
        + "event: ping\ndata: line one\ndata: line two\n\n"
        + "id: 7\nretry: 2500\ndata: {\"id\": 1, \"name\": \"one\"}\n\n"

    private func collect(_ client: URLRequestClient, path: String = "events") async throws -> [ServerSentEvent] {
        var events: [ServerSentEvent] = []
        for try await event in client.streamServerSentEvents(TestRouter(server: server, path: path)) {
            events.append(event)
        }
        return events
    }

    @Test func parserHandlesCommentsMultilineDataAndFields() {
        var parser = ServerSentEventParser()
        let events = parser.feed(Data(Self.canonicalStream.utf8))
        #expect(events.count == 3)
        #expect(events[0].data == "first")
        #expect(events[0].event == nil)
        #expect(events[1].event == "ping")
        #expect(events[1].data == "line one\nline two")
        #expect(events[2].id == "7")
        #expect(events[2].retry == 2500)
        #expect(parser.lastEventID == "7")
        #expect(parser.finish() == nil)
    }

    @Test("Chunk boundaries do not change the parsed events", arguments: [1, 2, 3, 5, 7, 16, 64])
    func parserIsChunkAgnostic(chunkSize: Int) {
        let bytes = Array(Self.canonicalStream.utf8)
        var parser = ServerSentEventParser()
        var events: [ServerSentEvent] = []
        var start = 0
        while start < bytes.count {
            let end = min(start + chunkSize, bytes.count)
            events += parser.feed(bytes[start..<end])
            start = end
        }
        var reference = ServerSentEventParser()
        #expect(events == reference.feed(bytes))
    }

    @Test func parserAcceptsCRLFAndCRLineEndings() {
        var parser = ServerSentEventParser()
        let events = parser.feed(Data("data: a\r\n\r\ndata: b\r\rdata: c\n\n".utf8))
        #expect(events.map(\.data) == ["a", "b", "c"])
    }

    @Test func idPersistsAcrossEventsAndIgnoresNULs() {
        var parser = ServerSentEventParser()
        let events = parser.feed(Data("id: 5\ndata: x\n\ndata: y\n\nid: bad\u{0}id\ndata: z\n\n".utf8))
        #expect(events.map(\.id) == ["5", "5", "5"])
    }

    @Test func parserSkipsBOMAndDiscardsIncompleteTrailingEvent() {
        var parser = ServerSentEventParser()
        let events = parser.feed([0xEF, 0xBB, 0xBF] + Array("data: hello\n\ndata: tail".utf8))
        #expect(events.count == 1)
        #expect(events[0].data == "hello")
        // WHATWG: an event cut before its blank line is never dispatched.
        #expect(parser.finish() == nil)
        #expect(parser.feed(Data("data: next\n\n".utf8)).map(\.data) == ["next"])
    }

    @Test func parserFollowsTheSpecificationForDatalessEventsAndRetry() {
        var parser = ServerSentEventParser()
        // No `data` → nothing dispatched, but `id` and `retry` still take effect.
        let events = parser.feed(Data("event: ping\nid: 9\nretry: abc\n\nretry: -5\n\nretry: 1500\ndata: x\n\n".utf8))
        #expect(events.count == 1)
        #expect(events[0].data == "x")
        #expect(events[0].id == "9")
        #expect(events[0].retry == 1500)
        #expect(parser.lastEventID == "9")
    }

    @Test func unknownFieldsAreKept() {
        var parser = ServerSentEventParser()
        let events = parser.feed(Data("time: 12:00\ndata: x\n\n".utf8))
        #expect(events.first?.time == "12:00")
        #expect(events.first?.other == ["time": "12:00"])
        #expect(ServerSentEvent().isEmpty)
    }

    @Test func serverRetryHintIsCappedAndNegativeValuesIgnored() {
        let policy = RetryPolicy(maxRetries: 3, baseDelay: 0.5, jitter: 0, maxRetryAfter: 10)
        #expect(URLRequestClient.reconnectDelay(serverHint: 2_000, policy: policy, attempt: 0) == 2)
        #expect(URLRequestClient.reconnectDelay(serverHint: 3_600_000, policy: policy, attempt: 0) == 10)
        #expect(URLRequestClient.reconnectDelay(serverHint: -5, policy: policy, attempt: 1) == 1.0)
        #expect(URLRequestClient.reconnectDelay(serverHint: nil, policy: policy, attempt: 2) == 2.0)
    }

    @Test func streamsEventsEndToEnd() async throws {
        let client = TestSupport.makeClient()
        server.stub("GET", "/events", .eventStream(["data: one\n\n", "event: ping\ndata: two\n\n", "id: 3\ndata: thr", "ee\n\n"]))

        let events = try await collect(client)
        #expect(events.count == 3)
        #expect(events[0].data == "one")
        #expect(events[1].event == "ping")
        #expect(events[2].data == "three")
        #expect(events[2].id == "3")

        let request = try #require(server.lastRequest)
        #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-cache")
        #expect(request.timeoutInterval == 300)
    }

    @Test func legacyTransportStreamsTheSameEvents() async throws {
        let client = TestSupport.makeClient { $0.forcesLegacyTransport = true }
        server.stub("GET", "/events", .eventStream(["data: one\n\n", "data: two\n\n"]))
        let events = try await collect(client)
        #expect(events.map(\.data) == ["one", "two"])
    }

    @Test func eventsAreCountedWithConfirmation() async throws {
        let client = TestSupport.makeClient()
        server.stub("GET", "/events", .eventStream(["data: 1\n\n", "data: 2\n\n", "data: 3\n\n"]))
        try await confirmation("three events delivered", expectedCount: 3) { delivered in
            for try await _ in client.streamServerSentEvents(TestRouter(server: server, path: "events")) {
                delivered()
            }
        }
    }

    @Test func httpErrorsAreThrownWithoutReconnecting() async {
        let client = TestSupport.makeClient()
        server.stub("GET", "/events", .status(503))
        let error = await #expect(throws: NetXError.self) {
            _ = try await collect(client)
        }
        #expect(error?.statusCode == 503)
        #expect(server.requestCount(path: "events") == 1)
    }

    @Test("Reconnects after a transport failure sending Last-Event-ID", arguments: [false, true])
    func reconnectsAfterTransportFailureSendingLastEventID(legacyTransport: Bool) async throws {
        let client = TestSupport.makeClient { $0.forcesLegacyTransport = legacyTransport }
        var dropped = MockResponse.eventStream(["id: 42\ndata: before\n\n"])
        dropped.failAfterChunks = .networkConnectionLost
        server.stubSequence("GET", "/events", [dropped, .eventStream(["data: after\n\n"])])

        let events = try await collect(client)
        #expect(events.map(\.data) == ["before", "after"])
        #expect(server.requestCount(path: "events") == 2)
        #expect(server.lastRequest?.value(forHTTPHeaderField: "Last-Event-ID") == "42")
    }

    @Test func reconnectionCanBeDisabled() async {
        let client = TestSupport.makeClient { $0.serverSentEventsReconnects = false }
        var dropped = MockResponse.eventStream(["data: before\n\n"])
        dropped.failAfterChunks = .networkConnectionLost
        server.stub("GET", "/events", dropped)
        var received: [ServerSentEvent] = []
        let error = await #expect(throws: NetXError.self) {
            for try await event in client.streamServerSentEvents(TestRouter(server: server, path: "events")) {
                received.append(event)
            }
        }
        #expect(received.count == 1)
        #expect(error != nil)
        #expect(server.requestCount(path: "events") == 1)
    }

    @Test func breakingOutOfTheLoopClosesTheConnection() async throws {
        let client = TestSupport.makeClient()
        server.stub("GET", "/events", .eventStream(Array(repeating: "data: tick\n\n", count: 200), chunkDelay: 0.01))
        var count = 0
        for try await _ in client.streamServerSentEvents(TestRouter(server: server, path: "events")) {
            count += 1
            if count == 2 { break }
        }
        #expect(count == 2)
    }

    @Test func legacyConnectToSSEReturnsTheFirstEvent() async throws {
        let client = TestSupport.makeClient()
        server.stub("GET", "/events", .eventStream(["data: first\n\n", "data: second\n\n"]))
        let (event, closed) = try await client.connectToSSE(router: TestRouter(server: server, path: "events"))
        #expect(event?.data == "first")
        #expect(!closed)
    }

    @Test func legacyConnectToSSEReportsClosedStreams() async throws {
        let client = TestSupport.makeClient()
        server.stub("GET", "/events", .eventStream([": keep-alive\n\n"]))
        let (event, closed) = try await client.connectToSSE(router: TestRouter(server: server, path: "events"))
        #expect(event == nil)
        #expect(closed)
    }

    @Test func resumesFromAProvidedLastEventID() async throws {
        let client = TestSupport.makeClient()
        server.stub("GET", "/events", .eventStream(["id: 100\ndata: resumed\n\n"]))
        var events: [ServerSentEvent] = []
        for try await event in client.streamServerSentEvents(TestRouter(server: server, path: "events"), options: ServerSentEventsOptions(lastEventID: "99")) {
            events.append(event)
        }
        #expect(server.lastRequest?.value(forHTTPHeaderField: "Last-Event-ID") == "99")
        #expect(events.first?.id == "100")
    }

    @Test func filtersByEventType() async throws {
        let client = TestSupport.makeClient()
        server.stub("GET", "/events", .eventStream(["event: ping\ndata: 1\n\n", "data: untyped\n\n", "event: price\ndata: 2\n\n", "event: ping\ndata: 3\n\n"]))
        var received: [ServerSentEvent] = []
        for try await event in client.streamServerSentEvents(TestRouter(server: server, path: "events"), options: ServerSentEventsOptions(eventTypes: ["ping", "message"])) {
            received.append(event)
        }
        #expect(received.map(\.data) == ["1", "untyped", "3"])
    }

    @Test func typedStreamDecodesAndSkipsBadPayloads() async throws {
        let client = TestSupport.makeClient()
        server.stub("GET", "/items", .eventStream([
            "data: {\"id\": 1, \"name\": \"one\"}\n\n",
            "data: not json\n\n",
            ": heartbeat\n\n",
            "event: done\n\n",
            "data: {\"id\": 2, \"name\": \"two\"}\n\n"
        ]))
        var items: [Item] = []
        for try await item in client.streamServerSentEvents(TestRouter(server: server, path: "items"), decoding: Item.self) {
            items.append(item)
        }
        #expect(items == [Item(id: 1, name: "one"), Item(id: 2, name: "two")])
    }

    @Test func closeAllStreamsCancelsConsumers() async throws {
        let client = TestSupport.makeClient()
        server.stub("GET", "/events", .eventStream(Array(repeating: "data: tick\n\n", count: 1_000), chunkDelay: 0.01))
        let consumer = Task {
            var count = 0
            for try await _ in client.streamServerSentEvents(TestRouter(server: server, path: "events")) {
                count += 1
            }
            return count
        }
        try await TestSupport.sleep(0.1)
        #expect(client.activeServerSentEventStreams == 1)
        client.closeAllServerSentEventStreams()
        let error = await #expect(throws: NetXError.self) { try await consumer.value }
        #expect(error?.isCancelled == true)
        #expect(client.activeServerSentEventStreams == 0)
    }

    @Test func streamsUseADedicatedSession() {
        let client = TestSupport.makeClient()
        #expect(client.streamingSession !== client.urlSession)
        let configuration = client.streamingSession.configuration
        #expect(configuration.waitsForConnectivity)
        #expect(configuration.urlCache == nil)
        #expect(configuration.timeoutIntervalForRequest == client.configuration.serverSentEventsIdleTimeout)
        #expect(configuration.protocolClasses?.contains { $0 == MockURLProtocol.self } == true, "mocks keep working on the streaming session")
    }

    @Test func waitsForConnectivityBeforeConnecting() async throws {
        let monitor = FakeNetworkMonitor(status: .offline)
        let client = TestSupport.makeClient(monitor: monitor)
        server.stub("GET", "/events", .eventStream(["data: online\n\n"]))
        let consumer = Task {
            var events: [ServerSentEvent] = []
            for try await event in client.streamServerSentEvents(TestRouter(server: server, path: "events")) {
                events.append(event)
            }
            return events
        }
        try await TestSupport.sleep(0.05)
        #expect(server.requestCount(path: "events") == 0, "nothing should be attempted while offline")
        monitor.set(NetworkStatus(isReachable: true, interface: .wifi))
        let events = try await consumer.value
        #expect(events.map(\.data) == ["online"])
        #expect(server.requestCount(path: "events") == 1)
    }

    @Test func bufferingNewestDropsStaleEvents() async throws {
        let client = TestSupport.makeClient()
        server.stub("GET", "/events", .eventStream((0..<50).map { "data: \($0)\n\n" }, chunkDelay: 0))
        let stream = client.streamServerSentEvents(TestRouter(server: server, path: "events"), options: ServerSentEventsOptions(bufferingPolicy: .bufferingNewest(1)))
        await TestSupport.waitUntil { server.requestCount(path: "events") == 1 }
        try await TestSupport.sleep(0.3) // let the producer run ahead of the consumer
        var received: [String?] = []
        for try await event in stream {
            received.append(event.data)
        }
        #expect(received.count < 50)
        #expect(received.last == "49")
    }

    @Test func parserPerformanceOnLargeStreams() {
        var payload = Data()
        for index in 0..<10_000 {
            payload.append(contentsOf: "id: \(index)\nevent: tick\ndata: {\"value\": \(index)}\n\n".utf8)
        }
        var parser = ServerSentEventParser()
        let stopwatch = Stopwatch()
        let events = parser.feed(payload)
        let elapsed = stopwatch.elapsed
        #expect(events.count == 10_000)
        #expect(events.last?.id == "9999")
        #expect(elapsed < 2, "parsing 10k events took \(elapsed)s")
    }

    @Test func canReconnectAfterTheServerClosesTheStream() async throws {
        let client = TestSupport.makeClient()
        server.stubSequence("GET", "/events", [.eventStream(["id: 1\ndata: a\n\n"]), .eventStream(["data: b\n\n"])])
        var options = ServerSentEventsOptions()
        options.reconnectsOnServerClose = true
        var received: [String?] = []
        for try await event in client.streamServerSentEvents(TestRouter(server: server, path: "events"), options: options) {
            received.append(event.data)
            if received.count == 2 { break }
        }
        #expect(received == ["a", "b"])
        #expect(server.requestCount(path: "events") == 2)
        #expect(server.lastRequest?.value(forHTTPHeaderField: "Last-Event-ID") == "1")
    }

    @Test func serverCloseEndsTheStreamByDefault() async throws {
        let client = TestSupport.makeClient()
        server.stub("GET", "/events", .eventStream(["data: only\n\n"]))
        var received: [String?] = []
        for try await event in client.streamServerSentEvents(TestRouter(server: server, path: "events")) {
            received.append(event.data)
        }
        #expect(received == ["only"])
        #expect(server.requestCount(path: "events") == 1)
    }
}
