import Foundation
import Testing
@testable import NetX

/// Scripted stand-in for `URLSessionWebSocketTask`.
final class FakeWebSocketTask: WebSocketTasking, @unchecked Sendable {
    struct Script: Sendable {
        var incoming: [URLSessionWebSocketTask.Message] = []
        /// Error thrown by `receive` once `incoming` is exhausted. `nil` keeps the socket open until cancelled.
        var failAfterIncoming: (any Error)? = nil
        /// Pings fail once more than this many pings were sent (the first ping is the handshake check).
        var pingFailsAfter: Int? = nil
    }

    private struct State {
        var delivered = 0
        var resumed = 0
        var pings = 0
        var sent: [URLSessionWebSocketTask.Message] = []
        var cancelled: (code: URLSessionWebSocketTask.CloseCode, reason: Data?)?
        var pendingReceive: CheckedContinuation<URLSessionWebSocketTask.Message, any Error>?
    }

    let script: Script
    private let state = Locked(State())
    var maximumMessageSize = 1_048_576

    init(script: Script = Script()) {
        self.script = script
    }

    var resumeCount: Int { state.value.resumed }
    var pingCount: Int { state.value.pings }
    var sentMessages: [URLSessionWebSocketTask.Message] { state.value.sent }
    var closeCode: URLSessionWebSocketTask.CloseCode { state.value.cancelled?.code ?? .invalid }
    var closeReason: Data? { state.value.cancelled?.reason }

    func resume() {
        state.withLock { $0.resumed += 1 }
    }

    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let pending: CheckedContinuation<URLSessionWebSocketTask.Message, any Error>? = state.withLock { state in
            state.cancelled = (closeCode, reason)
            defer { state.pendingReceive = nil }
            return state.pendingReceive
        }
        pending?.resume(throwing: URLError(.cancelled))
    }

    func sendMessage(_ message: URLSessionWebSocketTask.Message) async throws {
        state.withLock { $0.sent.append(message) }
    }

    func receiveMessage() async throws -> URLSessionWebSocketTask.Message {
        let next: URLSessionWebSocketTask.Message? = state.withLock { state in
            guard state.delivered < script.incoming.count else { return nil }
            defer { state.delivered += 1 }
            return script.incoming[state.delivered]
        }
        if let next {
            await Task.yield()
            return next
        }
        if let error = script.failAfterIncoming {
            throw error
        }
        return try await withCheckedThrowingContinuation { continuation in
            let alreadyCancelled: Bool = state.withLock { state in
                if state.cancelled != nil { return true }
                state.pendingReceive = continuation
                return false
            }
            if alreadyCancelled {
                continuation.resume(throwing: URLError(.cancelled))
            }
        }
    }

    func sendPingMessage() async throws {
        let pings = state.withLock { state -> Int in
            state.pings += 1
            return state.pings
        }
        if let limit = script.pingFailsAfter, pings > limit {
            throw URLError(.networkConnectionLost)
        }
    }
}

/// Produces scripted tasks in order; the last script repeats.
final class FakeSocketFactory: Sendable {
    private let scripts: [FakeWebSocketTask.Script]
    private let created = Locked<[FakeWebSocketTask]>([])

    init(_ scripts: [FakeWebSocketTask.Script]) {
        precondition(!scripts.isEmpty)
        self.scripts = scripts
    }

    var tasks: [FakeWebSocketTask] { created.value }
    var count: Int { created.value.count }

    func make() -> any WebSocketTasking {
        created.withLock { tasks in
            let task = FakeWebSocketTask(script: scripts[min(tasks.count, scripts.count - 1)])
            tasks.append(task)
            return task
        }
    }
}

@Suite("WebSocket connection management", .tags(.streaming))
struct WebSocketConnectionTests {
    let sleeper = RecordingSleeper()

    private func makeConnection(_ factory: FakeSocketFactory,
                                options: WebSocketConnection.Options = WebSocketConnection.Options(),
                                sleeper: RecordingSleeper? = nil,
                                onClose: (@Sendable (WebSocketConnection) -> Void)? = nil) -> WebSocketConnection {
        var options = options
        if options.reconnectPolicy == nil {
            options.reconnectPolicy = RetryPolicy(maxRetries: 3, baseDelay: 0.01, jitter: 0)
        }
        return WebSocketConnection(id: "test",
                                   options: options,
                                   reconnectPolicy: .default,
                                   logger: NetXLogger(level: .off),
                                   sleeper: sleeper ?? self.sleeper,
                                   makeTask: { factory.make() },
                                   onClose: onClose)
    }

    private func collect<T: Sendable>(_ stream: AsyncThrowingStream<T, any Error>, count: Int) async throws -> [T] {
        var collected: [T] = []
        for try await value in stream {
            collected.append(value)
            if collected.count == count { break }
        }
        return collected
    }

    @Test func connectsBroadcastsAndReportsState() async throws {
        let factory = FakeSocketFactory([.init(incoming: [.string("a"), .data(Data([1]))])])
        try await confirmation("closed callback") { closed in
            var options = WebSocketConnection.Options()
            options.pingInterval = nil
            let connection = makeConnection(factory, options: options, onClose: { _ in closed() })
            let first = connection.messages()
            let second = connection.messages()
            let states = connection.states()

            #expect(connection.state == .idle)
            connection.connect()
            connection.connect() // idempotent

            let received = try await collect(first, count: 2)
            #expect(received == [.text("a"), .binary(Data([1]))])
            #expect(try await collect(second, count: 2) == received)
            #expect(connection.isOpen)
            #expect(connection.receivedMessageCount == 2)
            #expect(factory.count == 1)
            #expect(factory.tasks[0].resumeCount == 1)
            #expect(factory.tasks[0].pingCount == 1, "the handshake is verified with a ping")

            connection.close(code: .normalClosure, reason: Data("bye".utf8))
            var observed: [WebSocketConnection.State] = []
            for await state in states {
                observed.append(state)
                if state.isTerminal { break }
            }
            #expect(observed == [.idle, .connecting, .open, .closed(code: .normalClosure, reason: "bye")])
            #expect(factory.tasks[0].closeCode == .normalClosure)
        }
    }

    @Test func queuesOutgoingFramesUntilOpen() async throws {
        let factory = FakeSocketFactory([.init(incoming: [.string("ready")])])
        var options = WebSocketConnection.Options()
        options.pingInterval = nil
        options.outgoingQueueLimit = 2
        let connection = makeConnection(factory, options: options)

        try await connection.send(.text("1"))
        try await connection.send(.text("2"))
        try await connection.send(.text("3")) // oldest dropped
        #expect(connection.sentMessageCount == 0)

        let incoming = connection.messages()
        connection.connect()
        _ = try await collect(incoming, count: 1)
        try await connection.send(json: Item(id: 1, name: "live"))

        let sent = factory.tasks[0].sentMessages.compactMap { message -> String? in
            if case .string(let text) = message { return text }
            return nil
        }
        #expect(sent.count == 3)
        #expect(sent.prefix(2) == ["2", "3"])
        #expect(sent[2].contains("\"name\":\"live\""))
        #expect(connection.sentMessageCount == 3)
        connection.close()
    }

    @Test func reconnectsAfterAnUnexpectedDisconnection() async throws {
        let factory = FakeSocketFactory([
            .init(incoming: [.string("1")], failAfterIncoming: URLError(.networkConnectionLost)),
            .init(incoming: [.string("2")])
        ])
        var options = WebSocketConnection.Options()
        options.pingInterval = nil
        let connection = makeConnection(factory, options: options)
        let incoming = connection.messages()
        let states = connection.states()
        connection.connect()

        let received = try await collect(incoming, count: 2)
        #expect(received == [.text("1"), .text("2")])
        #expect(factory.count == 2)
        #expect(connection.reconnectCount == 1)
        #expect(sleeper.delays == [0.01])

        var observed: [WebSocketConnection.State] = []
        for await state in states {
            observed.append(state)
            if observed.count == 5 { break }
        }
        #expect(observed == [.idle, .connecting, .open, .reconnecting(attempt: 1), .open])
        connection.close()
    }

    @Test func givesUpWhenTheReconnectPolicyIsExhausted() async throws {
        let factory = FakeSocketFactory([.init(failAfterIncoming: URLError(.networkConnectionLost))])
        var options = WebSocketConnection.Options()
        options.pingInterval = nil
        options.reconnectPolicy = RetryPolicy(maxRetries: 2, baseDelay: 0, jitter: 0)
        let connection = makeConnection(factory, options: options)
        let incoming = connection.messages()
        connection.connect()

        let error = await #expect(throws: NetXError.self) {
            for try await _ in incoming {}
        }
        #expect(error != nil)
        #expect(factory.count == 3)
        #expect(connection.state.isTerminal)
        #expect(connection.reconnectCount == 2)

        await #expect(throws: NetXError.self) {
            try await connection.send(.text("too late"))
        }
    }

    @Test func onlyStableConnectionsResetTheBackoff() async throws {
        // Every socket greets with a frame and dies at once: a greeting must not reset the back-off.
        let factory = FakeSocketFactory([
            .init(incoming: [.string("1")], failAfterIncoming: URLError(.networkConnectionLost)),
            .init(incoming: [.string("2")], failAfterIncoming: URLError(.networkConnectionLost)),
            .init(incoming: [.string("3")], failAfterIncoming: URLError(.networkConnectionLost)),
            .init(incoming: [.string("4")])
        ])
        var options = WebSocketConnection.Options()
        options.pingInterval = nil
        options.reconnectPolicy = RetryPolicy(maxRetries: 3, baseDelay: 0, jitter: 0)
        let connection = makeConnection(factory, options: options)
        let incoming = connection.messages()
        connection.connect()

        let received = try await collect(incoming, count: 4)
        #expect(received == [.text("1"), .text("2"), .text("3"), .text("4")])
        #expect(factory.count == 4)
        #expect(connection.reconnectCount == 3)
        #expect(connection.isOpen)
        connection.close()

        // With `stableConnectionInterval == 0` every handshake resets the counter, so a policy of one retry
        // survives any number of short-lived connections.
        let flappyButForgiving = FakeSocketFactory([
            .init(incoming: [.string("a")], failAfterIncoming: URLError(.networkConnectionLost)),
            .init(incoming: [.string("b")], failAfterIncoming: URLError(.networkConnectionLost)),
            .init(incoming: [.string("c")], failAfterIncoming: URLError(.networkConnectionLost)),
            .init(incoming: [.string("d")])
        ])
        var forgiving = WebSocketConnection.Options()
        forgiving.pingInterval = nil
        forgiving.stableConnectionInterval = 0
        forgiving.reconnectPolicy = RetryPolicy(maxRetries: 1, baseDelay: 0, jitter: 0)
        let survivor = makeConnection(flappyButForgiving, options: forgiving)
        let survivorIncoming = survivor.messages()
        survivor.connect()
        #expect(try await collect(survivorIncoming, count: 4).count == 4)
        #expect(flappyButForgiving.count == 4)
        survivor.close()

        // Two flapping failures in a row exhaust a policy of two retries even though every handshake succeeds.
        let flapping = FakeSocketFactory([.init(failAfterIncoming: URLError(.networkConnectionLost))])
        var strict = WebSocketConnection.Options()
        strict.pingInterval = nil
        strict.reconnectPolicy = RetryPolicy(maxRetries: 2, baseDelay: 0, jitter: 0)
        let doomed = makeConnection(flapping, options: strict)
        let doomedIncoming = doomed.messages()
        doomed.connect()
        await #expect(throws: NetXError.self) {
            for try await _ in doomedIncoming {}
        }
        #expect(flapping.count == 3)
        #expect(doomed.state.isTerminal)
    }

    @Test func reconnectionCanBeDisabled() async throws {
        let factory = FakeSocketFactory([.init(failAfterIncoming: URLError(.networkConnectionLost))])
        var options = WebSocketConnection.Options()
        options.pingInterval = nil
        options.reconnectsAutomatically = false
        let connection = makeConnection(factory, options: options)
        let incoming = connection.messages()
        connection.connect()
        await #expect(throws: NetXError.self) {
            for try await _ in incoming {}
        }
        #expect(factory.count == 1)
    }

    @Test func closingWhileReconnectingStopsEverything() async throws {
        let slowSleeper = RecordingSleeper(actuallySleeps: true)
        let factory = FakeSocketFactory([.init(failAfterIncoming: URLError(.networkConnectionLost))])
        var options = WebSocketConnection.Options()
        options.pingInterval = nil
        options.reconnectPolicy = RetryPolicy(maxRetries: 5, baseDelay: 5, jitter: 0)
        let connection = makeConnection(factory, options: options, sleeper: slowSleeper)
        let states = connection.states()
        connection.connect()

        for await state in states {
            if case .reconnecting = state { break }
        }
        connection.close()
        try await TestSupport.sleep(0.05)
        #expect(connection.state == .closed(code: .normalClosure, reason: nil))
        #expect(factory.count == 1)
    }

    @Test func heartbeatFailureTriggersReconnection() async throws {
        let factory = FakeSocketFactory([
            .init(incoming: [.string("first")], pingFailsAfter: 1),
            .init(incoming: [.string("second")])
        ])
        var options = WebSocketConnection.Options()
        options.pingInterval = 0.01
        let connection = makeConnection(factory, options: options, sleeper: RecordingSleeper(actuallySleeps: true))
        let incoming = connection.messages()
        connection.connect()

        let received = try await collect(incoming, count: 2)
        #expect(received == [.text("first"), .text("second")])
        #expect(factory.count == 2)
        #expect(factory.tasks[0].pingCount >= 2)
        #expect(connection.reconnectCount == 1)
        connection.close()
    }

    @Test func typedMessagesSkipUndecodableFrames() async throws {
        let factory = FakeSocketFactory([.init(incoming: [
            .string("{\"id\": 1, \"name\": \"one\"}"),
            .string("not json"),
            .data(Data("{\"id\": 2, \"name\": \"two\"}".utf8))
        ])])
        var options = WebSocketConnection.Options()
        options.pingInterval = nil
        let connection = makeConnection(factory, options: options)
        let items = connection.messages(decoding: Item.self)
        connection.connect()
        let received = try await collect(items, count: 2)
        #expect(received == [Item(id: 1, name: "one"), Item(id: 2, name: "two")])
        connection.close()
    }

    @Test func pingRequiresAnOpenSocket() async throws {
        let factory = FakeSocketFactory([.init()])
        var options = WebSocketConnection.Options()
        options.pingInterval = nil
        let connection = makeConnection(factory, options: options)
        await #expect(throws: NetXError.self) { try await connection.ping() }
        let states = connection.states()
        connection.connect()
        for await state in states where state.isOpen { break }
        try await connection.ping()
        #expect(factory.tasks[0].pingCount == 2)
        connection.close()
    }

    @Test func clientRegistryReusesConnectionsUntilClosed() async throws {
        let client = TestSupport.makeClient()
        let factory = FakeSocketFactory([.init()])
        var options = WebSocketConnection.Options()
        options.pingInterval = nil

        let first = client.registerWebSocket(id: "chat", options: options) { factory.make() }
        #expect(client.webSocket(id: "chat") === first)
        #expect(client.activeWebSockets.count == 1)

        let router = TestRouter(baseURL: "wss://example.com", path: "socket")
        let routed = try await client.webSocket(router)
        let again = try await client.webSocket(router)
        #expect(routed === again)
        #expect(client.activeWebSockets.count == 2)
        #expect(routed.state == .idle)

        client.closeAllWebSockets()
        #expect(client.activeWebSockets.isEmpty)
        #expect(client.webSocket(id: "chat") == nil)
        #expect(first.state.isTerminal)

        let replacement = try await client.webSocket(router)
        #expect(replacement !== routed)
        replacement.close()
    }

    @Test func messagesAfterAVoluntaryCloseFinishWithoutError() async throws {
        let factory = FakeSocketFactory([.init()])
        var options = WebSocketConnection.Options()
        options.pingInterval = nil
        let connection = makeConnection(factory, options: options)
        let states = connection.states()
        connection.connect()
        for await state in states where state.isOpen { break }
        connection.close(code: .normalClosure, reason: Data("bye".utf8))

        var count = 0
        for try await _ in connection.messages() { count += 1 }
        #expect(count == 0)

        // A connection that gave up because of failures reports the failure to late subscribers instead.
        let failing = FakeSocketFactory([.init(failAfterIncoming: URLError(.networkConnectionLost))])
        var strict = WebSocketConnection.Options()
        strict.pingInterval = nil
        strict.reconnectsAutomatically = false
        let doomed = makeConnection(failing, options: strict)
        let doomedStates = doomed.states()
        doomed.connect()
        for await state in doomedStates where state.isTerminal { break }
        await #expect(throws: NetXError.self) {
            for try await _ in doomed.messages() {}
        }
    }

    @Test func queuedFramesAreSentBeforeTheConnectionReportsOpen() async throws {
        let factory = FakeSocketFactory([.init(incoming: [.string("hello")])])
        var options = WebSocketConnection.Options()
        options.pingInterval = nil
        let connection = makeConnection(factory, options: options)
        try await connection.send(.text("subscribe"))
        let states = connection.states()
        connection.connect()
        for await state in states where state.isOpen { break }
        // By the time `.open` is observed the queued frame has already been written, so a direct send stays ordered.
        try await connection.send(.text("request"))
        let sent = factory.tasks[0].sentMessages.compactMap { message -> String? in
            if case .string(let text) = message { return text }
            return nil
        }
        #expect(sent == ["subscribe", "request"])
        connection.close()
    }

    @Test func concurrentConnectCallsStartASingleLoop() async throws {
        let factory = FakeSocketFactory([.init(incoming: [.string("x")])])
        var options = WebSocketConnection.Options()
        options.pingInterval = nil
        let connection = makeConnection(factory, options: options)
        let incoming = connection.messages()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 { group.addTask { connection.connect() } }
        }
        _ = try await collect(incoming, count: 1)
        try await TestSupport.sleep(0.05)
        #expect(factory.count == 1)
        #expect(connection.receivedMessageCount == 1)
        connection.close()
    }

    @Test func closingWhileTheTaskIsBeingBuiltLeavesNoOpenSocket() async throws {
        let gate = Locked<CheckedContinuation<Void, Never>?>(nil)
        let built = FakeSocketFactory([.init()])
        var options = WebSocketConnection.Options()
        options.pingInterval = nil
        let connection = WebSocketConnection(id: "slow-build",
                                             options: options,
                                             reconnectPolicy: .default,
                                             logger: NetXLogger(level: .off),
                                             sleeper: sleeper,
                                             makeTask: {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in gate.value = continuation }
            return built.make()
        })
        connection.connect()
        await TestSupport.waitUntil { gate.value != nil }
        connection.close()
        gate.value?.resume() // the factory returns after close(): the socket must be cancelled, never resumed into use
        await TestSupport.waitUntil { built.count == 1 && built.tasks[0].closeCode == .goingAway }
        #expect(built.tasks[0].closeCode == .goingAway)
        #expect(connection.state.isTerminal)
        #expect(!connection.isOpen)
    }

    @Test func closedConnectionsNeverReportNonTerminalStates() async throws {
        let factory = FakeSocketFactory([.init()])
        var options = WebSocketConnection.Options()
        options.pingInterval = nil
        let connection = makeConnection(factory, options: options)
        connection.close()
        connection.connect() // ignored after close
        try await TestSupport.sleep(0.05)
        #expect(connection.state.isTerminal)
        #expect(factory.count == 0)
        var observed: [WebSocketConnection.State] = []
        for await state in connection.states() { observed.append(state) }
        #expect(observed == [.closed(code: .normalClosure, reason: nil)])
    }

    @Test func registryHandsTheSameConnectionToConcurrentCallers() async throws {
        let client = TestSupport.makeClient()
        let router = TestRouter(baseURL: "wss://example.com", path: "room")
        let connections: [WebSocketConnection] = try await withThrowingTaskGroup(of: WebSocketConnection.self) { group in
            for _ in 0..<10 { group.addTask { try await client.webSocket(router) } }
            var all: [WebSocketConnection] = []
            for try await connection in group { all.append(connection) }
            return all
        }
        #expect(Set(connections.map(ObjectIdentifier.init)).count == 1)
        #expect(client.activeWebSockets.count == 1)
        client.closeAllWebSockets()
    }
}
