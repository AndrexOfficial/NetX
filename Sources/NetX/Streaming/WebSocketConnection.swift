//
//  WebSocketConnection.swift
//  NetX
//

import Foundation

public enum WebSocketMessage: Sendable, Hashable {
    case text(String)
    case binary(Data)
}

/// The subset of `URLSessionWebSocketTask` used by ``WebSocketConnection``; abstracted so the connection
/// logic can be tested without a server.
protocol WebSocketTasking: AnyObject {
    func resume()
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
    func sendMessage(_ message: URLSessionWebSocketTask.Message) async throws
    func receiveMessage() async throws -> URLSessionWebSocketTask.Message
    func sendPingMessage() async throws
    var closeCode: URLSessionWebSocketTask.CloseCode { get }
    var closeReason: Data? { get }
    var maximumMessageSize: Int { get set }
}

extension URLSessionWebSocketTask: WebSocketTasking {
    func sendMessage(_ message: Message) async throws {
        if #available(iOS 15, *) {
            try await send(message)
        } else {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                send(message) { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
        }
    }

    func receiveMessage() async throws -> Message {
        if #available(iOS 15, *) {
            return try await receive()
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Message, any Error>) in
            receive { result in continuation.resume(with: result) }
        }
    }

    func sendPingMessage() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            sendPing { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }
}

/// A managed WebSocket connection: automatic reconnection with back-off, heartbeat pings, observable state,
/// multi-consumer message streams and an outgoing queue used while the socket is (re)connecting.
///
/// ```swift
/// let socket = try await client.webSocket(ChatRouter.room("swift"))
/// let incoming = socket.messages()          // subscribe before connecting to get every frame
/// socket.connect()
/// try await socket.send(.text("hello"))
/// for try await message in incoming { ... }
/// ```
///
/// `close()` is final: the connection cannot be reopened and is removed from the client registry.
public final class WebSocketConnection: @unchecked Sendable {

    public enum State: Sendable, Hashable {
        case idle
        case connecting
        case open
        case reconnecting(attempt: Int)
        case closed(code: URLSessionWebSocketTask.CloseCode?, reason: String?)

        public var isOpen: Bool { self == .open }

        public var isTerminal: Bool {
            if case .closed = self { return true }
            return false
        }
    }

    public struct Options: Sendable {
        /// Reconnect after unexpected disconnections (never after ``WebSocketConnection/close(code:reason:)``).
        public var reconnectsAutomatically = true
        /// Back-off for reconnections. `nil` uses ``RequestClientConfigurator/streamReconnectPolicy``.
        public var reconnectPolicy: RetryPolicy?
        /// Interval between heartbeat pings while open; a failed ping triggers a reconnection. `nil` disables pings.
        public var pingInterval: TimeInterval? = 30
        /// Messages sent while the socket is not open are queued (oldest dropped beyond this limit) and flushed, in
        /// order, before the connection reports `.open`.
        public var outgoingQueueLimit = 100
        /// A connection that stayed open at least this long is considered stable: the next disconnection restarts the
        /// back-off from the first attempt. Shorter-lived connections keep counting towards `reconnectPolicy.maxRetries`,
        /// so a flapping server (even one that greets before dropping) exhausts the policy instead of reconnecting forever.
        /// `0` resets the back-off after every successful handshake.
        public var stableConnectionInterval: TimeInterval = 30
        /// `URLSessionWebSocketTask.maximumMessageSize` (default 1 MiB).
        public var maximumMessageSize: Int?
        /// Back-pressure of the message streams returned by ``WebSocketConnection/messages(bufferingPolicy:)``.
        public var defaultBufferingPolicy: StreamBufferingPolicy = .unbounded

        public init() {}
    }

    typealias TaskFactory = @Sendable () async throws -> any WebSocketTasking

    private struct Mutable {
        var state: State = .idle
        var task: (any WebSocketTasking)?
        var runLoop: Task<Void, Never>?
        var heartbeat: Task<Void, Never>?
        var stateObservers: [UUID: AsyncStream<State>.Continuation] = [:]
        var messageObservers: [UUID: AsyncThrowingStream<WebSocketMessage, any Error>.Continuation] = [:]
        var outgoing: [WebSocketMessage] = []
        var closedByUser = false
        var terminalError: NetXError?
        var receivedCount = 0
        var sentCount = 0
        var reconnectCount = 0
    }

    /// Identifier used by the client registry (explicit id or request fingerprint).
    public let id: String
    public let options: Options
    private let reconnectPolicy: RetryPolicy
    private let makeTask: TaskFactory
    private let logger: NetXLogger
    private let sleeper: any RetrySleeping
    private let onClose: (@Sendable (WebSocketConnection) -> Void)?
    private let mutable = Locked(Mutable())

    init(id: String,
         options: Options,
         reconnectPolicy: RetryPolicy,
         logger: NetXLogger,
         sleeper: any RetrySleeping,
         makeTask: @escaping TaskFactory,
         onClose: (@Sendable (WebSocketConnection) -> Void)? = nil) {
        self.id = id
        self.options = options
        self.reconnectPolicy = options.reconnectPolicy ?? reconnectPolicy
        self.logger = logger
        self.sleeper = sleeper
        self.makeTask = makeTask
        self.onClose = onClose
    }

    deinit {
        mutable.withLock { state in
            state.runLoop?.cancel()
            state.heartbeat?.cancel()
        }
    }

    // MARK: State

    public var state: State { mutable.value.state }
    public var isOpen: Bool { state.isOpen }
    public var receivedMessageCount: Int { mutable.value.receivedCount }
    public var sentMessageCount: Int { mutable.value.sentCount }
    public var reconnectCount: Int { mutable.value.reconnectCount }
    public var closeCode: URLSessionWebSocketTask.CloseCode? { mutable.value.task?.closeCode }

    /// State changes, starting with the current state. Finishes once the connection is closed.
    public func states(bufferingPolicy: StreamBufferingPolicy = .unbounded) -> AsyncStream<State> {
        let observerID = UUID()
        return AsyncStream(bufferingPolicy: bufferingPolicy.asyncStreamPolicy(State.self)) { continuation in
            // Register and yield under the same lock so the sequence is strictly ordered.
            let isTerminal: Bool = mutable.withLock { state in
                continuation.yield(state.state)
                if state.state.isTerminal { return true }
                state.stateObservers[observerID] = continuation
                return false
            }
            if isTerminal {
                continuation.finish()
                return
            }
            continuation.onTermination = { [mutable] _ in
                mutable.withLock { _ = $0.stateObservers.removeValue(forKey: observerID) }
            }
        }
    }

    // MARK: Messages

    /// Incoming frames. Every call creates an independent subscription; frames received while nobody is
    /// subscribed are dropped, so subscribe before calling ``connect()``. The sequence finishes when the connection
    /// closes: normally after ``close(code:reason:)``, with the error when the connection gave up reconnecting.
    public func messages(bufferingPolicy: StreamBufferingPolicy? = nil) -> AsyncThrowingStream<WebSocketMessage, any Error> {
        let observerID = UUID()
        let policy = (bufferingPolicy ?? options.defaultBufferingPolicy).asyncStreamPolicy(WebSocketMessage.self, (any Error).self)
        return AsyncThrowingStream(bufferingPolicy: policy) { continuation in
            let terminal: (isTerminal: Bool, error: NetXError?) = mutable.withLock { state in
                guard !state.state.isTerminal else { return (true, state.terminalError) }
                state.messageObservers[observerID] = continuation
                return (false, nil)
            }
            if terminal.isTerminal {
                if let error = terminal.error {
                    continuation.finish(throwing: error)
                } else {
                    continuation.finish()
                }
                return
            }
            continuation.onTermination = { [mutable] _ in
                mutable.withLock { _ = $0.messageObservers.removeValue(forKey: observerID) }
            }
        }
    }

    /// Incoming frames decoded as JSON (`text` frames as UTF-8, `binary` frames as raw JSON).
    /// Frames that fail to decode are logged and skipped.
    public func messages<T: Decodable & Sendable>(decoding type: T.Type,
                                                   decoder: JSONDecoder = .netxDefault(),
                                                   bufferingPolicy: StreamBufferingPolicy? = nil) -> AsyncThrowingStream<T, any Error> {
        let upstream = messages(bufferingPolicy: bufferingPolicy)
        let decoderBox = DecoderBox(decoder)
        let logger = self.logger
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await message in upstream {
                        let payload: Data
                        switch message {
                        case .text(let text): payload = Data(text.utf8)
                        case .binary(let data): payload = data
                        }
                        do {
                            continuation.yield(try decoderBox.decoder.decode(T.self, from: payload))
                        } catch {
                            logger.error("⇄ WebSocket frame skipped, cannot decode \(T.self): \(error)")
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Lifecycle

    /// Opens the connection (idempotent, safe to call concurrently). Reconnection is handled internally according to ``Options``.
    public func connect() {
        mutable.withLock { state in
            guard state.runLoop == nil, !state.closedByUser, !state.state.isTerminal else { return }
            // Created under the lock so two concurrent `connect()` calls cannot start two loops.
            state.runLoop = Task<Void, Never> { [weak self] in
                guard let self else { return }
                await self.run()
            }
        }
    }

    /// Sends a frame. While the socket is connecting or reconnecting the frame is queued and flushed, in order, once
    /// open. Throws ``NetXError/NetworkFailureReason/streamClosed`` after ``close(code:reason:)`` or once the
    /// connection gave up.
    public func send(_ message: WebSocketMessage) async throws {
        let limit = max(0, options.outgoingQueueLimit)
        let task: (any WebSocketTasking)? = try mutable.withLock { state in
            if state.closedByUser || state.state.isTerminal {
                throw NetXError.networkFailed(reason: .streamClosed)
            }
            guard state.state.isOpen, let task = state.task else {
                state.outgoing.append(message)
                if state.outgoing.count > limit {
                    state.outgoing.removeFirst(state.outgoing.count - limit)
                }
                return nil
            }
            return task
        }
        guard let task else { return }
        try await task.sendMessage(Self.frame(message))
        mutable.withLock { $0.sentCount += 1 }
    }

    /// Encodes `value` as JSON and sends it as a text frame.
    public func send<T: Encodable>(json value: T, encoder: JSONEncoder = .netxDefault()) async throws {
        let data = try encoder.encode(value)
        try await send(.text(String(decoding: data, as: UTF8.self)))
    }

    public func ping() async throws {
        guard let task = mutable.value.task, isOpen else {
            throw NetXError.networkFailed(reason: .streamClosed)
        }
        try await task.sendPingMessage()
    }

    /// Closes the connection for good: no reconnection, message streams finish.
    public func close(code: URLSessionWebSocketTask.CloseCode = .normalClosure, reason: Data? = nil) {
        let (task, loop, heartbeat): ((any WebSocketTasking)?, Task<Void, Never>?, Task<Void, Never>?) = mutable.withLock { state in
            state.closedByUser = true
            return (state.task, state.runLoop, state.heartbeat)
        }
        heartbeat?.cancel()
        task?.cancel(with: code, reason: reason)
        loop?.cancel()
        finish(code: code, reason: reason.flatMap { String(data: $0, encoding: .utf8) }, error: nil)
    }

    // MARK: - Connection loop

    private var isClosed: Bool {
        mutable.withLock { $0.closedByUser || $0.state.isTerminal }
    }

    private func run() async {
        var attempt = 0
        while !Task.isCancelled, !isClosed {
            setState(attempt == 0 ? .connecting : .reconnecting(attempt: attempt))

            let task: any WebSocketTasking
            do {
                task = try await makeTask()
            } catch {
                if await !scheduleReconnect(after: error, attempt: &attempt) { return }
                continue
            }

            // `close()` may have run while the task was being built (e.g. waiting for connectivity).
            let accepted: Bool = mutable.withLock { state in
                guard !state.closedByUser, !state.state.isTerminal else { return false }
                state.task = task
                return true
            }
            guard accepted else {
                task.cancel(with: .goingAway, reason: nil)
                return
            }
            if let size = options.maximumMessageSize { task.maximumMessageSize = size }
            logger.info("⇄ WebSocket \(id) connecting (attempt \(attempt + 1))")
            task.resume()

            do {
                // The first successful ping proves the handshake completed.
                try await task.sendPingMessage()
            } catch {
                task.cancel(with: .abnormalClosure, reason: nil)
                if await !scheduleReconnect(after: error, attempt: &attempt) { return }
                continue
            }

            if isClosed {
                task.cancel(with: .goingAway, reason: nil)
                return
            }

            let openedAt = Stopwatch()
            // Drain queued frames in order before announcing `.open`; frames queued meanwhile are drained too.
            guard await flushOutgoingAndOpen(through: task) else {
                task.cancel(with: .abnormalClosure, reason: nil)
                if await !scheduleReconnect(after: NetXError.networkFailed(reason: .streamClosed), attempt: &attempt) { return }
                continue
            }
            logger.info("⇄ WebSocket \(id) open")
            startHeartbeat(for: task)

            do {
                while !Task.isCancelled {
                    let frame = try await task.receiveMessage()
                    deliver(frame)
                }
                stopHeartbeat()
                return
            } catch {
                stopHeartbeat()
                if isClosed || Task.isCancelled { return }
                // Only a connection that stayed open long enough resets the back-off (see `Options.stableConnectionInterval`).
                if openedAt.elapsed >= options.stableConnectionInterval {
                    attempt = 0
                }
                logger.error("⇄ WebSocket \(id) disconnected: \(NetXError.map(error).description)")
                if await !scheduleReconnect(after: error, attempt: &attempt) { return }
            }
        }
    }

    /// Returns `false` when the connection must give up (and has been finished).
    private func scheduleReconnect(after error: any Error, attempt: inout Int) async -> Bool {
        let mapped = NetXError.map(error)
        if isClosed || Task.isCancelled { return false }
        guard options.reconnectsAutomatically, attempt < reconnectPolicy.maxRetries else {
            finish(code: mutable.value.task?.closeCode, reason: mapped.description, error: mapped)
            return false
        }
        let delay = reconnectPolicy.delay(forAttempt: attempt)
        attempt += 1
        mutable.withLock { $0.reconnectCount += 1 }
        setState(.reconnecting(attempt: attempt))
        logger.info("⇄ WebSocket \(id) reconnecting in \(NetXLogger.formatDuration(delay)) (attempt \(attempt)): \(mapped.description)")
        do {
            try await sleeper.sleep(seconds: delay)
        } catch {
            return false
        }
        return !isClosed
    }

    /// Sends every queued frame (FIFO) and switches to `.open` atomically once the queue is empty.
    /// Returns `false` when a frame could not be sent; the remaining frames stay queued for the next connection.
    private func flushOutgoingAndOpen(through task: any WebSocketTasking) async -> Bool {
        while true {
            let next: WebSocketMessage? = mutable.withLock { state in
                guard !state.outgoing.isEmpty else { return nil }
                return state.outgoing.removeFirst()
            }
            guard let next else { break }
            do {
                try await task.sendMessage(Self.frame(next))
                mutable.withLock { $0.sentCount += 1 }
            } catch {
                // Put it back in front so ordering survives the reconnection.
                mutable.withLock { $0.outgoing.insert(next, at: 0) }
                logger.error("⇄ WebSocket \(id) failed to flush a queued frame: \(error)")
                return false
            }
        }

        let observers: [AsyncStream<State>.Continuation]? = mutable.withLock { state in
            guard !state.closedByUser, !state.state.isTerminal else { return nil }
            if !state.outgoing.isEmpty { return [] } // a frame slipped in: drain again
            state.state = .open
            return Array(state.stateObservers.values)
        }
        guard let observers else { return false }
        if observers.isEmpty, mutable.withLock({ !$0.outgoing.isEmpty }) {
            return await flushOutgoingAndOpen(through: task)
        }
        observers.forEach { $0.yield(.open) }
        return true
    }

    private func startHeartbeat(for task: any WebSocketTasking) {
        guard let interval = options.pingInterval, interval > 0 else { return }
        // URLSessionWebSocketTask is thread-safe but not marked Sendable; the box keeps region isolation happy.
        let socket = UncheckedSendable(task)
        let heartbeat = Task<Void, Never> { [sleeper, logger, id] in
            while !Task.isCancelled {
                do {
                    try await sleeper.sleep(seconds: interval)
                    try await socket.value.sendPingMessage()
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    logger.error("⇄ WebSocket \(id) heartbeat failed: \(error)")
                    socket.value.cancel(with: .abnormalClosure, reason: nil) // makes receive() fail → reconnection
                    return
                }
            }
        }
        let superseded: Task<Void, Never>? = mutable.withLock { state in
            defer { state.heartbeat = heartbeat }
            return state.heartbeat
        }
        superseded?.cancel()
    }

    private func stopHeartbeat() {
        let heartbeat: Task<Void, Never>? = mutable.withLock { state in
            defer { state.heartbeat = nil }
            return state.heartbeat
        }
        heartbeat?.cancel()
    }

    private func deliver(_ frame: URLSessionWebSocketTask.Message) {
        let message: WebSocketMessage
        switch frame {
        case .string(let text): message = .text(text)
        case .data(let data): message = .binary(data)
        @unknown default: return
        }
        let observers: [AsyncThrowingStream<WebSocketMessage, any Error>.Continuation] = mutable.withLock { state in
            state.receivedCount += 1
            return Array(state.messageObservers.values)
        }
        observers.forEach { $0.yield(message) }
    }

    /// Publishes a non-terminal state change. Ignored once the connection is closed.
    private func setState(_ newState: State) {
        let observers: [AsyncStream<State>.Continuation] = mutable.withLock { state in
            guard !state.state.isTerminal, state.state != newState else { return [] }
            state.state = newState
            return Array(state.stateObservers.values)
        }
        observers.forEach { $0.yield(newState) }
    }

    private func finish(code: URLSessionWebSocketTask.CloseCode?, reason: String?, error: NetXError?) {
        typealias Observers = (messages: [AsyncThrowingStream<WebSocketMessage, any Error>.Continuation], states: [AsyncStream<State>.Continuation], heartbeat: Task<Void, Never>?)
        let observers: Observers? = mutable.withLock { state in
            guard !state.state.isTerminal else { return nil }
            state.state = .closed(code: code, reason: reason)
            state.terminalError = error
            let messages = Array(state.messageObservers.values)
            let states = Array(state.stateObservers.values)
            let heartbeat = state.heartbeat
            state.messageObservers.removeAll()
            state.stateObservers.removeAll()
            state.outgoing.removeAll()
            state.heartbeat = nil
            state.task = nil
            return (messages, states, heartbeat)
        }
        guard let (messageObservers, stateObservers, heartbeat) = observers else { return }
        heartbeat?.cancel()
        let finalState = State.closed(code: code, reason: reason)
        stateObservers.forEach { $0.yield(finalState); $0.finish() }
        messageObservers.forEach { observer in
            if let error { observer.finish(throwing: error) } else { observer.finish() }
        }
        logger.info("⇄ WebSocket \(id) closed\(reason.map { " (\($0))" } ?? "")")
        onClose?(self)
    }

    private static func frame(_ message: WebSocketMessage) -> URLSessionWebSocketTask.Message {
        switch message {
        case .text(let text): return .string(text)
        case .binary(let data): return .data(data)
        }
    }
}
