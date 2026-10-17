//
//  RequestClientConfigurator.swift
//  NetX
//

import Foundation

/// Boxes a `JSONDecoder` so it can live inside `Sendable` values. Decoding is thread-safe as long as the decoder
/// configuration is not mutated after it has been handed to a configurator: assign a freshly configured instance
/// to `jsonDecoder` instead of mutating the one you read back.
final class DecoderBox: @unchecked Sendable {
    let decoder: JSONDecoder
    init(_ decoder: JSONDecoder) { self.decoder = decoder }
}

final class EncoderBox: @unchecked Sendable {
    let encoder: JSONEncoder
    init(_ encoder: JSONEncoder) { self.encoder = encoder }
}

/// Configuration of a ``URLRequestClient``.
///
/// The 0.1.x initializer is unchanged; every 1.0 option is a `var` with a sensible default:
/// ```swift
/// var configurator = RequestClientConfigurator(urlSession: .shared, needsLoader: true, needsRetry: true, retryLimit: 3, timeoutInterval: 30, cachePolicy: .useProtocolCachePolicy)
/// configurator.retryPolicy = .aggressive
/// configurator.defaultResponseCachePolicy = .cacheFirst(maxAge: 60)
/// configurator.maxConcurrentRequests = 4
/// ```
public struct RequestClientConfigurator: Sendable {

    // MARK: 0.1.x options

    public var urlSession: URLSession
    public var needsLoader: Bool
    /// When `false` no automatic retry is performed, whatever ``retryPolicy`` says.
    public var needsRetry: Bool
    public var timeoutInterval: TimeInterval
    public var cachePolicy: URLRequest.CachePolicy

    /// Maximum number of retries; mirrors ``retryPolicy``'s `maxRetries`.
    public var retryLimit: Int {
        get { retryPolicy.maxRetries }
        set { retryPolicy.maxRetries = max(0, newValue) }
    }

    // MARK: 1.0 options

    /// Back-off policy used when ``needsRetry`` is `true`. Routers can override it per request.
    public var retryPolicy: RetryPolicy
    /// Cache policy applied when the router does not specify one.
    public var defaultResponseCachePolicy: ResponseCachePolicy = .ignore
    public var responseCacheConfiguration: ResponseCache.Configuration = ResponseCache.Configuration()
    /// Identical `GET` / `HEAD` requests started while an equal one is in flight share the same network call.
    public var deduplicatesInFlightRequests = true
    /// Header names (case-insensitive) that take part in cache and deduplication keys. Add any custom header that
    /// identifies the user or changes the response; keep volatile tracing headers out.
    public var cacheKeyHeaderFields: Set<String> = RequestFingerprint.defaultHeaderFields
    /// Caps simultaneous requests (`nil` = unlimited). Extra requests wait in FIFO order.
    public var maxConcurrentRequests: Int? = nil
    /// Fail immediately with `connectionAbsent` when the device is offline instead of waiting for a timeout.
    public var failsFastWhenOffline = true
    public var logLevel: NetXLogLevel = .info
    public var redactedHeaderFields: Set<String> = NetXLogger.defaultRedactedHeaders
    public var interceptors: [any RequestInterceptor] = []
    /// Custom loader UI. `nil` uses the built-in Lottie loader.
    public var loaderPresenter: (any LoaderPresenting)? = nil
    /// Delay before hiding the loader once the last request completes; avoids flicker between chained calls.
    public var loaderHideDelay: TimeInterval = 0.15
    public var collectsMetrics = true
    public var metricsCapacity = 200
    /// iOS 18+: lets the system reuse DNS answers across launches (`URLRequest.allowsPersistentDNS`).
    public var allowsPersistentDNS = false
    /// Idle timeout for Server-Sent Events connections.
    public var serverSentEventsIdleTimeout: TimeInterval = 300
    /// Reconnect SSE streams (sending `Last-Event-ID`) after transport failures.
    public var serverSentEventsReconnects = true
    /// Back-off used to reconnect long-lived streams (SSE, WebSocket). Long-lived connections deserve more patience
    /// than single requests, hence the separate policy.
    public var streamReconnectPolicy = RetryPolicy(maxRetries: 10, baseDelay: 1, maxDelay: 30, jitter: 0.3)
    /// Connectivity source. `nil` uses ``NetworkMonitor/shared``.
    public var networkMonitor: (any NetworkStatusProviding)? = nil
    public var retrySleeper: any RetrySleeping = SystemRetrySleeper()

    /// Decoder used for every response. Do not mutate the returned instance; assign a new one.
    public var jsonDecoder: JSONDecoder {
        get { decoderBox.decoder }
        set { decoderBox = DecoderBox(newValue) }
    }

    public var jsonEncoder: JSONEncoder {
        get { encoderBox.encoder }
        set { encoderBox = EncoderBox(newValue) }
    }

    var decoderBox = DecoderBox(.netxDefault())
    var encoderBox = EncoderBox(.netxDefault())

    /// Test hook: use the iOS 13/14 code paths even when newer APIs are available.
    var forcesLegacyTransport = false

    public init(urlSession: URLSession = .shared,
                needsLoader: Bool = true,
                needsRetry: Bool = true,
                retryLimit: Int = 3,
                timeoutInterval: TimeInterval = 30.0,
                cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy) {
        self.urlSession = urlSession
        self.needsLoader = needsLoader
        self.needsRetry = needsRetry
        self.timeoutInterval = timeoutInterval
        self.cachePolicy = cachePolicy
        self.retryPolicy = RetryPolicy(maxRetries: retryLimit)
    }

    /// Returns a modified copy.
    public func with(_ mutate: (inout RequestClientConfigurator) -> Void) -> RequestClientConfigurator {
        var copy = self
        mutate(&copy)
        return copy
    }

    func effectiveRetryPolicy(for router: APIConfiguration) -> RetryPolicy {
        guard needsRetry else { return .none }
        return router.retryPolicy ?? retryPolicy
    }

    func effectiveCachePolicy(for router: APIConfiguration) -> ResponseCachePolicy {
        router.responseCachePolicy ?? defaultResponseCachePolicy
    }

    func makeLogger() -> NetXLogger {
        NetXLogger(level: logLevel, redactedHeaders: redactedHeaderFields)
    }
}
