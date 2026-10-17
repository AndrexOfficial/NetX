//
//  URLRequestClient+Streaming.swift
//  NetX
//

import Foundation

// MARK: - Server-Sent Events

extension URLRequestClient {

    /// Streams Server-Sent Events with default options. See ``streamServerSentEvents(_:options:)``.
    public func streamServerSentEvents(_ router: APIConfiguration) -> AsyncThrowingStream<ServerSentEvent, any Error> {
        streamServerSentEvents(router, options: ServerSentEventsOptions())
    }

    /// Streams Server-Sent Events. The connection is closed when the returned sequence is cancelled or dropped.
    ///
    /// - Streams run on a dedicated `URLSession` so they never starve the connection pool of regular requests.
    /// - When the device is offline the stream waits for connectivity instead of failing.
    /// - Transport failures reconnect with the stream back-off policy, sending `Last-Event-ID`; HTTP errors are thrown.
    public func streamServerSentEvents(_ router: APIConfiguration, options: ServerSentEventsOptions) -> AsyncThrowingStream<ServerSentEvent, any Error> {
        let streamID = UUID()
        let policy = options.bufferingPolicy.asyncStreamPolicy(ServerSentEvent.self, (any Error).self)
        return AsyncThrowingStream(bufferingPolicy: policy) { continuation in
            // Created and registered under the same lock: the task's own removal (in its defer) cannot run first.
            let task: Task<Void, Never> = self.eventStreams.withLock { streams in
                let task = Task {
                    defer {
                        self.eventStreams.withLock { _ = $0.removeValue(forKey: streamID) }
                    }
                    do {
                        try await self.runServerSentEvents(router, options: options, continuation: continuation)
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: NetXError.map(error))
                    }
                }
                streams[streamID] = task
                return task
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Streams events decoding their `data` as JSON. Events that cannot be decoded are logged and skipped;
    /// events without `data` are ignored.
    public func streamServerSentEvents<T: Decodable & Sendable>(_ router: APIConfiguration,
                                                                 decoding type: T.Type,
                                                                 options: ServerSentEventsOptions = ServerSentEventsOptions(),
                                                                 decoder: JSONDecoder? = nil) -> AsyncThrowingStream<T, any Error> {
        let upstream = streamServerSentEvents(router, options: options)
        let decoderBox = decoder.map { DecoderBox($0) } ?? configuration.decoderBox
        let logger = self.logger
        return AsyncThrowingStream(bufferingPolicy: options.bufferingPolicy.asyncStreamPolicy(T.self, (any Error).self)) { continuation in
            let task = Task {
                do {
                    for try await event in upstream {
                        guard let data = event.data else { continue }
                        do {
                            continuation.yield(try decoderBox.decoder.decode(T.self, from: Data(data.utf8)))
                        } catch {
                            logger.error("⇣ SSE event skipped, cannot decode \(T.self): \(error)")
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

    /// Number of SSE streams currently open or reconnecting.
    public var activeServerSentEventStreams: Int { eventStreams.value.count }

    /// Closes every SSE stream; consumers receive a `cancelled` error.
    public func closeAllServerSentEventStreams() {
        let tasks: [Task<Void, Never>] = eventStreams.withLock { streams in
            defer { streams.removeAll() }
            return Array(streams.values)
        }
        tasks.forEach { $0.cancel() }
    }

    /// 0.1.x API: returns the first event, or `(nil, true)` when the server closed the stream without events.
    public func connectToSSE(router: APIConfiguration) async throws -> (ServerSentEvent?, Bool) {
        for try await event in streamServerSentEvents(router) {
            return (event, false)
        }
        return (nil, true)
    }

    private func runServerSentEvents(_ router: APIConfiguration,
                                     options: ServerSentEventsOptions,
                                     continuation: AsyncThrowingStream<ServerSentEvent, any Error>.Continuation) async throws {
        let logger = self.logger.limited(to: router.needsToPrintLogs ? configuration.logLevel : .error)
        let reconnectPolicy = options.reconnectPolicy ?? configuration.streamReconnectPolicy
        let idleTimeout = options.idleTimeout ?? router.requestTimeout ?? configuration.serverSentEventsIdleTimeout
        let loaderConfiguration = LoaderConfiguration(lottie: router.loaderLottieConfig)
        let loaderCoordinator = loaderConfiguration == nil ? nil : loader
        var lastEventID = options.lastEventID
        var serverRetryMilliseconds: Int?
        var reconnectAttempt = 0

        while true {
            try Task.checkCancellation()

            if !networkMonitor.isReachable {
                logger.info("⇣ SSE waiting for connectivity before connecting")
                try await networkMonitor.waitUntilReachable(timeout: nil)
            }

            var request = try await buildRequest(for: router)
            request.timeoutInterval = idleTimeout
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValueIfAbsent(AcceptType.eventStream.rawValue, forHTTPHeaderField: HTTPHeaderField.acceptType.rawValue)
            request.setValueIfAbsent("no-cache", forHTTPHeaderField: HTTPHeaderField.cacheControl.rawValue)
            if let lastEventID, !lastEventID.isEmpty {
                request.setValue(lastEventID, forHTTPHeaderField: HTTPHeaderField.lastEventID.rawValue)
            }

            if let loaderCoordinator, let loaderConfiguration {
                await loaderCoordinator.begin(loaderConfiguration)
            }
            var loaderActive = loaderCoordinator != nil
            var parser = ServerSentEventParser(lastEventID: lastEventID)
            var receivedEvents = 0
            let stopwatch = Stopwatch()
            logger.logRequest(request, attempt: reconnectAttempt)

            do {
                try await streamingTransport.stream(request, onResponse: { head in
                    guard router.successStatusCodes.contains(head.statusCode) else {
                        throw NetXError(statusCode: head.statusCode, headers: head.headers, data: nil, error: nil)
                    }
                    logger.info("⇣ SSE connected (\(head.statusCode)) \(head.url?.absoluteString ?? "") in \(NetXLogger.formatDuration(stopwatch.elapsed))")
                }, onChunk: { bytes in
                    for event in parser.feed(bytes) {
                        receivedEvents += 1
                        if let id = event.id { lastEventID = id }
                        if let retry = event.retry { serverRetryMilliseconds = retry }
                        if loaderActive, let loaderCoordinator {
                            loaderActive = false
                            await loaderCoordinator.end()
                        }
                        if options.accepts(event) {
                            continuation.yield(event)
                        }
                    }
                })

                parser.finish()
                if loaderActive, let loaderCoordinator {
                    await loaderCoordinator.end()
                }
                logger.info("⇣ SSE stream closed by the server after \(receivedEvents) events")
                guard options.reconnectsOnServerClose, configuration.serverSentEventsReconnects else { return }
                if receivedEvents > 0 { reconnectAttempt = 0 }
                guard reconnectAttempt < reconnectPolicy.maxRetries else { return }
                let delay = Self.reconnectDelay(serverHint: serverRetryMilliseconds, policy: reconnectPolicy, attempt: reconnectAttempt)
                reconnectAttempt += 1
                logger.info("⇣ SSE reconnecting in \(NetXLogger.formatDuration(delay)) after a server close (attempt \(reconnectAttempt))")
                try await configuration.retrySleeper.sleep(seconds: delay)
            } catch {
                if loaderActive, let loaderCoordinator {
                    await loaderCoordinator.end()
                }
                let mapped = NetXError.map(error)
                if mapped.isCancelled { throw mapped }
                if receivedEvents > 0 { reconnectAttempt = 0 }

                let isTransportFailure = mapped.statusCode == nil
                guard configuration.serverSentEventsReconnects, isTransportFailure, reconnectAttempt < reconnectPolicy.maxRetries else {
                    throw mapped
                }
                let delay = Self.reconnectDelay(serverHint: serverRetryMilliseconds, policy: reconnectPolicy, attempt: reconnectAttempt)
                reconnectAttempt += 1
                logger.info("⇣ SSE reconnecting in \(NetXLogger.formatDuration(delay)) (attempt \(reconnectAttempt)): \(mapped.description)")
                try await configuration.retrySleeper.sleep(seconds: delay)
            }
        }
    }

    /// The server's `retry:` hint wins when present, capped like `Retry-After`; otherwise the policy's back-off.
    static func reconnectDelay(serverHint milliseconds: Int?, policy: RetryPolicy, attempt: Int) -> TimeInterval {
        if let milliseconds, milliseconds >= 0 {
            return min(TimeInterval(milliseconds) / 1000, policy.maxRetryAfter)
        }
        return policy.delay(forAttempt: attempt)
    }
}

// MARK: - WebSocket

extension URLRequestClient {

    /// Returns the managed WebSocket connection for `router`, creating it when none is open.
    ///
    /// Connections are keyed by `id` (or by the request fingerprint when `nil`): asking twice for the same endpoint
    /// returns the same ``WebSocketConnection`` until it is closed. Call `connect()` on the result to open it.
    public func webSocket(_ router: APIConfiguration,
                          id: String? = nil,
                          options: WebSocketConnection.Options = WebSocketConnection.Options()) async throws -> WebSocketConnection {
        let request = try await buildRequest(for: router)
        let key = id ?? RequestFingerprint.make(for: request, headerFields: configuration.cacheKeyHeaderFields)
        let logger = self.logger.limited(to: router.needsToPrintLogs ? configuration.logLevel : .error)
        let factory: WebSocketConnection.TaskFactory = { [weak self] in
            guard let self else { throw NetXError.networkFailed(reason: .streamClosed) }
            if !self.networkMonitor.isReachable {
                try await self.networkMonitor.waitUntilReachable(timeout: nil)
            }
            let request = try await self.buildRequest(for: router)
            return self.streamingSession.webSocketTask(with: request)
        }
        return registerWebSocket(id: key, options: options, logger: logger, makeTask: factory)
    }

    /// Open or (re)connecting WebSocket connections.
    public var activeWebSockets: [WebSocketConnection] {
        webSockets.value.values.filter { !$0.state.isTerminal }
    }

    /// The connection registered under `id`, if any.
    public func webSocket(id: String) -> WebSocketConnection? {
        webSockets.value[id]
    }

    /// Closes every WebSocket connection (for instance on logout).
    public func closeAllWebSockets(code: URLSessionWebSocketTask.CloseCode = .goingAway) {
        activeWebSockets.forEach { $0.close(code: code) }
    }

    /// Returns the live connection registered under `id` or creates one. Check and insertion happen under one lock,
    /// so concurrent callers always share a single connection. The options of the first caller win.
    func registerWebSocket(id: String,
                           options: WebSocketConnection.Options,
                           logger: NetXLogger? = nil,
                           makeTask: @escaping WebSocketConnection.TaskFactory) -> WebSocketConnection {
        webSockets.withLock { registry in
            if let existing = registry[id], !existing.state.isTerminal {
                return existing
            }
            let connection = WebSocketConnection(id: id,
                                                 options: options,
                                                 reconnectPolicy: configuration.streamReconnectPolicy,
                                                 logger: logger ?? self.logger,
                                                 sleeper: configuration.retrySleeper,
                                                 makeTask: makeTask,
                                                 onClose: { [weak self] connection in
                self?.webSockets.withLock { registry in
                    if registry[connection.id] === connection {
                        registry[connection.id] = nil
                    }
                }
            })
            registry[id] = connection
            return connection
        }
    }
}

// MARK: - Downloads

extension URLRequestClient {

    /// Downloads the resource described by `router`, reporting progress, then the file location.
    /// - Parameter destination: where to move the file; `nil` keeps it in the temporary directory.
    public func download(_ router: APIConfiguration, to destination: URL? = nil) -> AsyncThrowingStream<DownloadEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.runDownload(router, destination: destination, continuation: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: NetXError.map(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func runDownload(_ router: APIConfiguration, destination: URL?, continuation: AsyncThrowingStream<DownloadEvent, any Error>.Continuation) async throws {
        let startedAt = Date()
        let stopwatch = Stopwatch()
        let logger = self.logger.limited(to: router.needsToPrintLogs ? configuration.logLevel : .error)
        var lastRequest: URLRequest?
        var stagedFile: URL?
        var delivered = false

        do {
            let request = try await buildRequest(for: router)
            lastRequest = request
            if configuration.failsFastWhenOffline, !networkMonitor.isReachable {
                throw NetXError.networkFailed(reason: .connectionAbsent)
            }

            let loaderConfiguration = LoaderConfiguration(lottie: router.loaderLottieConfig)
            let loaderCoordinator = loaderConfiguration == nil ? nil : loader
            if let loaderCoordinator, let loaderConfiguration {
                await loaderCoordinator.begin(loaderConfiguration)
            }
            defer {
                if let loaderCoordinator {
                    Task { await loaderCoordinator.end() }
                }
            }

            logger.logRequest(request, attempt: 0)
            let delegate = TransferDelegate()
            let session = URLSession(configuration: urlSession.configuration, delegate: delegate, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            let task = session.downloadTask(with: request)

            var head: RequestTransport.ResponseHead?
            do {
                try await withTaskCancellationHandler {
                    task.resume()
                    for try await event in delegate.events {
                        switch event {
                        case .progress(let completed, let total):
                            continuation.yield(.progress(TransferProgress(completedBytes: completed, totalBytes: total)))
                        case .response(let responseHead):
                            head = responseHead
                        case .downloaded(let url):
                            stagedFile = url
                        case .data:
                            break
                        }
                    }
                } onCancel: {
                    task.cancel()
                }
                // A cancelled producer sees the delegate stream end silently: report the cancellation, not missing data.
                try Task.checkCancellation()
            }

            guard let head, let stagedFile else {
                throw NetXError.networkFailed(reason: .missingData)
            }
            guard router.successStatusCodes.contains(head.statusCode) else {
                let body = try? Data(contentsOf: stagedFile)
                throw NetXError(statusCode: head.statusCode, headers: head.headers, data: body, error: nil)
            }

            // Only now touch the caller's destination: the staged file is complete and the status was accepted.
            let fileURL = try Self.place(stagedFile, at: destination)
            let fileSize = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int) ?? 0
            let duration = stopwatch.elapsed
            let raw = RawResponse(data: Data(), statusCode: head.statusCode, headers: head.headers, url: head.url, mimeType: head.mimeType)
            logger.logResponse(raw, request: request, duration: duration)
            record(.success(statusCode: head.statusCode), request: request, router: router, startedAt: startedAt, duration: duration, retryCount: 0, bytes: fileSize)
            delivered = true
            continuation.yield(.finished(fileURL: fileURL, response: NetXResponse(raw: raw, duration: duration)))
        } catch {
            if let stagedFile, !delivered {
                try? FileManager.default.removeItem(at: stagedFile)
            }
            let mapped = NetXError.map(error)
            logger.logFailure(mapped, request: lastRequest, duration: stopwatch.elapsed)
            record(mapped.isCancelled ? .cancelled : .failure(statusCode: mapped.statusCode, description: mapped.description),
                   request: lastRequest, router: router, startedAt: startedAt, duration: stopwatch.elapsed, retryCount: 0)
            throw mapped
        }
    }

    /// Moves a validated download to `destination` (replacing an existing *file*, never a directory) or leaves it staged.
    static func place(_ stagedFile: URL, at destination: URL?) throws -> URL {
        guard let destination else { return stagedFile }
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: destination.path, isDirectory: &isDirectory) {
            guard !isDirectory.boolValue else {
                throw NetXError.generic(message: "Download destination \(destination.path) is a directory")
            }
            try fileManager.removeItem(at: destination)
        }
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.moveItem(at: stagedFile, to: destination)
        return destination
    }

    /// iOS 27+: same as ``download(_:to:)`` but also drives a Foundation `ProgressManager`
    /// (byte counts, fraction completed) that SwiftUI and other observers can track.
    @available(iOS 27, *)
    public func download(_ router: APIConfiguration, to destination: URL? = nil, progress manager: ProgressManager) -> AsyncThrowingStream<DownloadEvent, any Error> {
        let upstream = download(router, to: destination)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await event in upstream {
                        switch event {
                        case .progress(let progress):
                            manager.setCounts { completed, total in
                                completed = Int(clamping: progress.completedBytes)
                                total = progress.totalBytes.map { Int(clamping: $0) }
                            }
                            manager.completedByteCount = UInt64(max(0, progress.completedBytes))
                            if let total = progress.totalBytes {
                                manager.totalByteCount = UInt64(max(0, total))
                            }
                        case .finished:
                            manager.setCounts { completed, total in
                                if let known = total {
                                    completed = known
                                } else {
                                    total = completed
                                }
                            }
                        }
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// iOS 27+: downloads and returns a `ProgressReporter` (observable) alongside the event stream.
    @available(iOS 27, *)
    public func downloadWithProgress(_ router: APIConfiguration, to destination: URL? = nil) -> (events: AsyncThrowingStream<DownloadEvent, any Error>, progress: ProgressReporter) {
        let manager = ProgressManager(totalCount: nil)
        return (download(router, to: destination, progress: manager), manager.reporter)
    }
}

// MARK: - Uploads

extension URLRequestClient {

    /// Uploads the body described by `router` (multipart, JSON, raw data) reporting progress, then decodes the response as `T`.
    public func upload<T: Decodable & Sendable>(_ router: APIConfiguration, as type: T.Type = T.self) -> AsyncThrowingStream<UploadEvent<T>, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.runUpload(router, as: type, continuation: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: NetXError.map(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func runUpload<T: Decodable & Sendable>(_ router: APIConfiguration, as type: T.Type, continuation: AsyncThrowingStream<UploadEvent<T>, any Error>.Continuation) async throws {
        let startedAt = Date()
        let stopwatch = Stopwatch()
        let logger = self.logger.limited(to: router.needsToPrintLogs ? configuration.logLevel : .error)
        var lastRequest: URLRequest?

        do {
            var request = try await buildRequest(for: router)
            lastRequest = request
            guard let body = request.httpBody, !body.isEmpty else {
                throw NetXError.networkFailed(reason: .missingMultipartData)
            }
            request.httpBody = nil
            if configuration.failsFastWhenOffline, !networkMonitor.isReachable {
                throw NetXError.networkFailed(reason: .connectionAbsent)
            }

            let loaderConfiguration = LoaderConfiguration(lottie: router.loaderLottieConfig)
            let loaderCoordinator = loaderConfiguration == nil ? nil : loader
            if let loaderCoordinator, let loaderConfiguration {
                await loaderCoordinator.begin(loaderConfiguration)
            }
            defer {
                if let loaderCoordinator {
                    Task { await loaderCoordinator.end() }
                }
            }

            logger.logRequest(request, attempt: 0)
            let delegate = TransferDelegate()
            let session = URLSession(configuration: urlSession.configuration, delegate: delegate, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            let task = session.uploadTask(with: request, from: body)

            var head: RequestTransport.ResponseHead?
            var received = Data()
            try await withTaskCancellationHandler {
                task.resume()
                for try await event in delegate.events {
                    switch event {
                    case .progress(let completed, let total):
                        continuation.yield(.progress(TransferProgress(completedBytes: completed, totalBytes: total)))
                    case .response(let responseHead):
                        head = responseHead
                    case .data(let chunk):
                        received.append(chunk)
                    case .downloaded:
                        break
                    }
                }
            } onCancel: {
                task.cancel()
            }
            try Task.checkCancellation()

            guard let head else {
                throw NetXError.networkFailed(reason: .missingData)
            }
            let duration = stopwatch.elapsed
            let raw = RawResponse(data: received, statusCode: head.statusCode, headers: head.headers, url: head.url, mimeType: head.mimeType)
            logger.logResponse(raw, request: request, duration: duration)
            guard router.successStatusCodes.contains(head.statusCode) else {
                throw NetXError(statusCode: head.statusCode, headers: head.headers, data: received, error: nil)
            }

            let value = try decoder.decode(T.self, from: received, statusCode: head.statusCode)
            if let codable = value as? any Codable {
                codable.storeInRouterCache(router, cacheId: nil)
            }
            record(.success(statusCode: head.statusCode), request: request, router: router, startedAt: startedAt, duration: duration, retryCount: 0, bytes: received.count)
            continuation.yield(.finished(value, response: NetXResponse(raw: raw, duration: duration)))
        } catch {
            let mapped = NetXError.map(error)
            logger.logFailure(mapped, request: lastRequest, duration: stopwatch.elapsed)
            record(mapped.isCancelled ? .cancelled : .failure(statusCode: mapped.statusCode, description: mapped.description),
                   request: lastRequest, router: router, startedAt: startedAt, duration: stopwatch.elapsed, retryCount: 0)
            throw mapped
        }
    }
}
