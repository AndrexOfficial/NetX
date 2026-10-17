//
//  URLRequestClient.swift
//  NetworkManagerAsyncAwait
//
//  Created by Mapelli, Andrea Maria on 21/09/22.
//

import Foundation

/// The NetX HTTP client.
///
/// Thread-safe by construction: every piece of shared state lives in an actor, so any number of tasks can call
/// it concurrently. Features: exponential back-off retries, single-flight token refresh, in-flight request
/// deduplication, response caching, concurrency limiting, interceptors, metrics, loader management, SSE,
/// WebSocket, uploads and downloads with progress.
public final class URLRequestClient: URLRequestProtocol, Sendable {

    public static let shared = URLRequestClient(requestClientConfigurator: RequestClientConfigurator(urlSession: .shared,
                                                                                                     needsLoader: true,
                                                                                                     needsRetry: true,
                                                                                                     retryLimit: 3,
                                                                                                     timeoutInterval: 30.0,
                                                                                                     cachePolicy: .useProtocolCachePolicy))

    public let configuration: RequestClientConfigurator
    /// Metrics of every request performed by this client.
    public let metrics: NetXMetricsStore
    /// Application level response cache (see ``ResponseCachePolicy``).
    public let responseCache: ResponseCache

    let urlSession: URLSession
    /// Session dedicated to long-lived connections (SSE, WebSocket) so that they never starve the connection pool
    /// used by regular requests. Built from the configuration of ``urlSession``.
    let streamingSession: URLSession
    let transport: RequestTransport
    let streamingTransport: RequestTransport
    let logger: NetXLogger
    let decoder: ResponseDecoder
    let inFlight = InFlightRequestRegistry()
    let tokenRefresher = TokenRefreshCoordinator()
    let limiter: AsyncSemaphore?
    let loader: LoaderCoordinator?
    let networkMonitor: any NetworkStatusProviding
    let webSockets = Locked<[String: WebSocketConnection]>([:])
    let eventStreams = Locked<[UUID: Task<Void, Never>]>([:])

    public init(requestClientConfigurator: RequestClientConfigurator) {
        configuration = requestClientConfigurator
        urlSession = requestClientConfigurator.urlSession
        streamingSession = Self.makeStreamingSession(from: requestClientConfigurator.urlSession,
                                                     idleTimeout: requestClientConfigurator.serverSentEventsIdleTimeout)
        transport = RequestTransport(session: requestClientConfigurator.urlSession,
                                     collectsMetrics: requestClientConfigurator.collectsMetrics,
                                     forcesLegacyPath: requestClientConfigurator.forcesLegacyTransport)
        streamingTransport = RequestTransport(session: streamingSession,
                                              collectsMetrics: false,
                                              forcesLegacyPath: requestClientConfigurator.forcesLegacyTransport)
        logger = requestClientConfigurator.makeLogger()
        decoder = ResponseDecoder(box: requestClientConfigurator.decoderBox)
        metrics = NetXMetricsStore(capacity: requestClientConfigurator.metricsCapacity)
        responseCache = ResponseCache(configuration: requestClientConfigurator.responseCacheConfiguration)
        limiter = requestClientConfigurator.maxConcurrentRequests.map { AsyncSemaphore(limit: max(1, $0)) }
        loader = requestClientConfigurator.needsLoader
            ? LoaderCoordinator(presenter: requestClientConfigurator.loaderPresenter ?? LottieLoaderPresenter(),
                                hideDelay: requestClientConfigurator.loaderHideDelay)
            : nil
        networkMonitor = requestClientConfigurator.networkMonitor ?? NetworkMonitor.shared
    }

    deinit {
        // The request session belongs to the caller; the streaming session is ours.
        streamingSession.invalidateAndCancel()
    }

    /// 0.1.x name of ``configuration``.
    public var requestClientConfigurator: RequestClientConfigurator { configuration }

    /// Current connectivity, according to ``NetworkMonitor``.
    public var isNetworkReachable: Bool { networkMonitor.isReachable }

    public var networkStatus: NetworkStatus { networkMonitor.currentStatus }

    // MARK: - URLRequestProtocol

    public func performURLRequest<T: Codable>(_ router: APIConfiguration, cacheId: String? = nil) async throws -> T {
        try await execute(router, cacheId: cacheId)
    }

    /// Decodes into any `Decodable` with a typed error.
    public func request<T: Decodable>(_ router: APIConfiguration, cacheId: String? = nil) async throws(NetXError) -> T {
        do {
            return try await execute(router, cacheId: cacheId)
        } catch {
            throw NetXError.map(error)
        }
    }

    public func performRawRequest(_ router: APIConfiguration, cacheId: String? = nil) async throws -> NetXResponse {
        try await run(router, cacheId: cacheId) { $0 }
    }

    public func performMockURLRequest<T: Codable>(jsonFileName: String) async throws -> T {
        try await performMockURLRequest(jsonFileName: jsonFileName, bundle: .main)
    }

    /// Loads `jsonFileName`.json from `bundle` (e.g. `Bundle.module` in tests) and decodes it with the client's decoder.
    public func performMockURLRequest<T: Decodable>(jsonFileName: String, bundle: Bundle, simulatedLatency: TimeInterval = 0) async throws -> T {
        let stopwatch = Stopwatch()
        guard let fileURL = bundle.url(forResource: jsonFileName, withExtension: "json") else {
            throw NetXError.generic(message: "No json file found!")
        }
        if simulatedLatency > 0 {
            try await configuration.retrySleeper.sleep(seconds: simulatedLatency)
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw NetXError.map(error)
        }
        logger.info("⤓ mock \(jsonFileName).json (\(data.count) bytes) in \(NetXLogger.formatDuration(stopwatch.elapsed))")
        return try decoder.decode(T.self, from: data, statusCode: 200)
    }

    public func cancelAllRequests() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            urlSession.getAllTasks { tasks in
                tasks.forEach { $0.cancel() }
                continuation.resume()
            }
        }
    }

    /// Empties the response cache.
    public func clearCache() async {
        await responseCache.removeAll()
    }

    // MARK: - Core

    func execute<T: Decodable>(_ router: APIConfiguration, cacheId: String?) async throws -> T {
        try await run(router, cacheId: cacheId) { response in
            let value = try self.decoder.decode(T.self, from: response.data, statusCode: response.statusCode)
            if let codable = value as? any Codable {
                codable.storeInRouterCache(router, cacheId: cacheId)
            }
            return value
        }
    }

    func executeRaw(_ router: APIConfiguration, cacheId: String?) async throws -> NetXResponse {
        try await run(router, cacheId: cacheId) { $0 }
    }

    private enum Attempt {
        case response(RawResponse, deduplicated: Bool)
        case failure(any Error)
    }

    /// Runs the whole pipeline and applies `transform` (typically decoding) to the final response. Decoding failures
    /// are therefore recorded as failures and reported to interceptors like any other error.
    private func run<T>(_ router: APIConfiguration, cacheId: String?, transform: (NetXResponse) throws -> T) async throws -> T {
        let startedAt = Date()
        let stopwatch = Stopwatch()
        let logger = self.logger.limited(to: router.needsToPrintLogs ? configuration.logLevel : .error)
        let method = router.urlMethod
        let cachePolicy = configuration.effectiveCachePolicy(for: router)
        let retryPolicy = configuration.effectiveRetryPolicy(for: router)
        var retryCount = 0
        var lastRequest: URLRequest?

        do {
            // Captured before building so a refresh landing meanwhile is recognised as "token already changed".
            let tokenAtStart = router.authToken
            var request = try await buildRequest(for: router)
            lastRequest = request
            var cacheKey = cacheKey(for: request, explicit: cacheId)

            // Cache policies that may skip the network entirely.
            switch cachePolicy {
            case .cacheFirst(let maxAge):
                if let cached = await responseCache.response(for: cacheKey, maxAge: maxAge) {
                    return try await deliver(RawResponse(cached), request: request, router: router, startedAt: startedAt, stopwatch: stopwatch,
                                             logger: logger, retryCount: 0, fromCache: true, transform: transform)
                }
            case .revalidate(let maxAge):
                if let maxAge, let cached = await responseCache.response(for: cacheKey, maxAge: maxAge) {
                    return try await deliver(RawResponse(cached), request: request, router: router, startedAt: startedAt, stopwatch: stopwatch,
                                             logger: logger, retryCount: 0, fromCache: true, transform: transform)
                }
            case .cacheOnly:
                if let cached = await responseCache.staleResponse(for: cacheKey) {
                    return try await deliver(RawResponse(cached), request: request, router: router, startedAt: startedAt, stopwatch: stopwatch,
                                             logger: logger, retryCount: 0, fromCache: true, transform: transform)
                }
                throw NetXError.networkFailed(reason: .cacheMiss)
            case .ignore, .networkFirst:
                break
            }

            // Offline: fail fast (or fall back to a stale entry for network-first requests).
            if configuration.failsFastWhenOffline, !networkMonitor.isReachable {
                if case .networkFirst(let maxAge) = cachePolicy, let stale = await responseCache.staleResponse(for: cacheKey, maxAge: maxAge) {
                    return try await deliver(RawResponse(stale), request: request, router: router, startedAt: startedAt, stopwatch: stopwatch,
                                             logger: logger, retryCount: 0, fromCache: true, transform: transform)
                }
                throw NetXError.networkFailed(reason: .connectionAbsent)
            }

            if case .revalidate = cachePolicy {
                await applyValidators(to: &request, cacheKey: cacheKey)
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

            var handledUnauthorized = false
            var retriedWithoutValidators = false

            while true {
                try Task.checkCancellation()

                let attempt: Attempt
                do {
                    let (raw, deduplicated) = try await send(request, method: method, logger: logger, attempt: retryCount)
                    attempt = .response(raw, deduplicated: deduplicated)
                } catch {
                    attempt = .failure(error)
                }

                switch attempt {
                case .failure(let error):
                    let mapped = NetXError.map(error)
                    if mapped.isCancelled { throw mapped }

                    if retryPolicy.shouldRetry(error: error, attempt: retryCount, method: method) {
                        let delay = retryPolicy.delay(forAttempt: retryCount)
                        retryCount += 1
                        logger.info("↻ retry #\(retryCount) in \(NetXLogger.formatDuration(delay)) after: \(mapped.description)")
                        try await configuration.retrySleeper.sleep(seconds: delay)
                        continue
                    }
                    if case .networkFirst(let maxAge) = cachePolicy, let stale = await responseCache.staleResponse(for: cacheKey, maxAge: maxAge) {
                        logger.info("network failed, serving stale cache entry")
                        return try await deliver(RawResponse(stale), request: request, router: router, startedAt: startedAt, stopwatch: stopwatch,
                                                 logger: logger, retryCount: retryCount, fromCache: true, transform: transform)
                    }
                    throw mapped

                case .response(let raw, let deduplicated):
                    let duration = stopwatch.elapsed
                    logger.logResponse(raw, request: request, duration: duration, deduplicated: deduplicated)

                    if raw.statusCode == 304, !router.successStatusCodes.contains(304) {
                        if let stale = await responseCache.staleResponse(for: cacheKey) {
                            await responseCache.refresh(cacheKey)
                            return try await deliver(RawResponse(stale), request: request, router: router, startedAt: startedAt, stopwatch: stopwatch,
                                                     logger: logger, retryCount: retryCount, fromCache: true, revalidated: true, transform: transform)
                        }
                        // The entry was evicted while the conditional request was in flight: ask for the full body.
                        if !retriedWithoutValidators, request.hasConditionalHeaders {
                            retriedWithoutValidators = true
                            request.removeConditionalHeaders()
                            logger.info("304 without a cached entry: retrying without validators")
                            continue
                        }
                    }

                    if router.successStatusCodes.contains(raw.statusCode) {
                        if cachePolicy.storesResponses, raw.statusCode != 304, method.isSafe || cacheId != nil {
                            await responseCache.store(CachedResponse(raw), for: cacheKey)
                        }
                        if let rotatedToken = raw.header(HTTPHeaderField.authentication.rawValue) {
                            router.setAuthToken(token: rotatedToken)
                        }
                        return try await deliver(raw, request: request, router: router, startedAt: startedAt, stopwatch: stopwatch, logger: logger,
                                                 retryCount: retryCount, fromCache: false, deduplicated: deduplicated, alreadyLogged: true, transform: transform)
                    }

                    if raw.statusCode == 401, !handledUnauthorized {
                        handledUnauthorized = true

                        if let currentToken = router.authToken, currentToken != tokenAtStart {
                            logger.info("401 but the token already changed: retrying with the new token")
                        } else if router.isTokenValid(token: router.authToken) {
                            logger.info("401 with a token believed valid: retrying once")
                        } else {
                            let refreshed: Bool
                            do {
                                refreshed = try await tokenRefresher.refresh {
                                    try await router.refreshToken(oldToken: router.authToken)
                                }
                            } catch {
                                throw NetXError(statusCode: raw.statusCode, headers: raw.headers, data: raw.data, error: NetXError.map(error))
                            }
                            guard refreshed else {
                                throw NetXError(statusCode: raw.statusCode, headers: raw.headers, data: raw.data, error: NetXError.networkFailed(reason: .expiredToken))
                            }
                            logger.info("token refreshed, retrying")
                        }

                        // Rebuild from scratch so new credentials (and interceptors) apply; keys follow the new headers.
                        request = try await buildRequest(for: router)
                        lastRequest = request
                        cacheKey = self.cacheKey(for: request, explicit: cacheId)
                        if case .revalidate = cachePolicy, !retriedWithoutValidators {
                            await applyValidators(to: &request, cacheKey: cacheKey)
                        }
                        continue
                    }

                    if retryPolicy.shouldRetry(statusCode: raw.statusCode, attempt: retryCount, method: method) {
                        let retryAfter = RetryPolicy.parseRetryAfter(raw.header(HTTPHeaderField.retryAfter.rawValue))
                        let delay = retryPolicy.delay(forAttempt: retryCount, retryAfter: retryAfter)
                        retryCount += 1
                        logger.info("↻ retry #\(retryCount) in \(NetXLogger.formatDuration(delay)) after HTTP \(raw.statusCode)")
                        try await configuration.retrySleeper.sleep(seconds: delay)
                        continue
                    }

                    if case .networkFirst(let maxAge) = cachePolicy, raw.statusCode >= 500,
                       let stale = await responseCache.staleResponse(for: cacheKey, maxAge: maxAge) {
                        logger.info("HTTP \(raw.statusCode), serving stale cache entry")
                        return try await deliver(RawResponse(stale), request: request, router: router, startedAt: startedAt, stopwatch: stopwatch,
                                                 logger: logger, retryCount: retryCount, fromCache: true, transform: transform)
                    }

                    throw NetXError(statusCode: raw.statusCode, headers: raw.headers, data: raw.data, error: nil)
                }
            }
        } catch {
            let mapped = NetXError.map(error)
            let duration = stopwatch.elapsed
            logger.logFailure(mapped, request: lastRequest, duration: duration)
            record(mapped.isCancelled ? .cancelled : .failure(statusCode: mapped.statusCode, description: mapped.description),
                   request: lastRequest, router: router, startedAt: startedAt, duration: duration, retryCount: retryCount)
            for interceptor in configuration.interceptors {
                await interceptor.didFail(with: mapped, for: router)
            }
            throw mapped
        }
    }

    // MARK: - Helpers

    /// Copies the configuration of `base` and tunes it for connections that stay open for minutes or hours.
    static func makeStreamingSession(from base: URLSession, idleTimeout: TimeInterval) -> URLSession {
        let configuration = base.configuration
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = idleTimeout
        configuration.timeoutIntervalForResource = TimeInterval(Int32.max)
        configuration.waitsForConnectivity = true
        configuration.httpMaximumConnectionsPerHost = max(configuration.httpMaximumConnectionsPerHost, 8)
        configuration.networkServiceType = .responsiveData
        return URLSession(configuration: configuration)
    }

    func buildRequest(for router: APIConfiguration) async throws -> URLRequest {
        var request = try RequestBuilder.makeRequest(router: router, configuration: configuration)
        for interceptor in configuration.interceptors {
            request = try await interceptor.adapt(request, for: router)
        }
        return request
    }

    private func cacheKey(for request: URLRequest, explicit cacheId: String?) -> String {
        cacheId ?? RequestFingerprint.make(for: request, headerFields: configuration.cacheKeyHeaderFields)
    }

    private func applyValidators(to request: inout URLRequest, cacheKey: String) async {
        guard let stale = await responseCache.staleResponse(for: cacheKey) else { return }
        if let etag = stale.etag {
            request.setValue(etag, forHTTPHeaderField: HTTPHeaderField.ifNoneMatch.rawValue)
        }
        if let lastModified = stale.lastModified {
            request.setValue(lastModified, forHTTPHeaderField: HTTPHeaderField.ifModifiedSince.rawValue)
        }
    }

    /// Sends the request through the concurrency limiter and (for safe methods) the in-flight deduplicator.
    private func send(_ request: URLRequest, method: HttpMethod, logger: NetXLogger, attempt: Int) async throws -> (RawResponse, Bool) {
        let transport = self.transport
        let limiter = self.limiter
        let operation: @Sendable () async throws -> RawResponse = {
            if let limiter {
                try await limiter.acquire()
            }
            // Registered only after a successful acquire, so a cancelled wait never releases a permit it never got.
            defer {
                if let limiter {
                    Task { await limiter.release() }
                }
            }
            logger.logRequest(request, attempt: attempt)
            let interval = NetXSignpost.begin("NetX.request", "\(request.httpMethod ?? "GET") \(request.url?.absoluteString ?? "")")
            defer { NetXSignpost.end(interval) }
            return try await transport.send(request)
        }

        if configuration.deduplicatesInFlightRequests, method.isSafe {
            return try await inFlight.perform(key: RequestFingerprint.make(for: request, headerFields: configuration.cacheKeyHeaderFields), operation)
        }
        return (try await operation(), false)
    }

    /// Final step of a successful exchange: logs, transforms (decodes), records metrics and notifies interceptors.
    private func deliver<T>(_ raw: RawResponse, request: URLRequest, router: APIConfiguration, startedAt: Date, stopwatch: Stopwatch,
                            logger: NetXLogger, retryCount: Int, fromCache: Bool, deduplicated: Bool = false, revalidated: Bool = false,
                            alreadyLogged: Bool = false, transform: (NetXResponse) throws -> T) async throws -> T {
        let duration = stopwatch.elapsed
        if !alreadyLogged && !revalidated {
            logger.logResponse(raw, request: request, duration: duration, fromCache: fromCache, deduplicated: deduplicated)
        }
        let response = NetXResponse(raw: raw, duration: duration, isFromCache: fromCache, wasDeduplicated: deduplicated, retryCount: retryCount)
        let value = try transform(response)
        record(.success(statusCode: raw.statusCode), request: request, router: router, startedAt: startedAt, duration: duration,
               retryCount: retryCount, fromCache: fromCache, deduplicated: deduplicated, bytes: raw.data.count, transport: raw.transportMetrics)
        for interceptor in configuration.interceptors {
            await interceptor.didReceive(response, for: router)
        }
        return value
    }

    func record(_ outcome: RequestMetrics.Outcome, request: URLRequest?, router: APIConfiguration, startedAt: Date, duration: TimeInterval,
                retryCount: Int, fromCache: Bool = false, deduplicated: Bool = false, bytes: Int = 0, transport: TransportMetrics? = nil) {
        guard configuration.collectsMetrics else { return }
        metrics.record(RequestMetrics(startedAt: startedAt,
                                      method: router.urlMethod.rawValue,
                                      url: request?.url,
                                      duration: duration,
                                      outcome: outcome,
                                      retryCount: retryCount,
                                      servedFromCache: fromCache,
                                      deduplicated: deduplicated,
                                      responseBytes: bytes,
                                      transport: transport))
    }
}

extension Encodable where Self: Decodable {
    /// Forwards the decoded model to ``APIConfiguration/setCachedObject(modelToCache:cacheId:)``.
    func storeInRouterCache(_ router: APIConfiguration, cacheId: String?) {
        router.setCachedObject(modelToCache: self, cacheId: cacheId)
    }
}

extension URLRequest {
    var hasConditionalHeaders: Bool {
        value(forHTTPHeaderField: HTTPHeaderField.ifNoneMatch.rawValue) != nil
            || value(forHTTPHeaderField: HTTPHeaderField.ifModifiedSince.rawValue) != nil
    }

    mutating func removeConditionalHeaders() {
        setValue(nil, forHTTPHeaderField: HTTPHeaderField.ifNoneMatch.rawValue)
        setValue(nil, forHTTPHeaderField: HTTPHeaderField.ifModifiedSince.rawValue)
    }
}

extension NetXError {
    /// Builds an error from a response snapshot (see ``init(urlResponse:data:error:)``).
    init(statusCode: Int?, headers: [String: String], data: Data?, error: (any Error)?) {
        var response: HTTPURLResponse?
        if let statusCode {
            response = HTTPURLResponse(url: URL(string: "https://netx.invalid")!, statusCode: statusCode, httpVersion: nil, headerFields: headers)
        }
        self.init(urlResponse: response, data: data, error: error)
    }
}
