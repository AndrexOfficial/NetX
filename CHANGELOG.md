# Changelog

All notable changes to NetX are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [1.0.0] - 2026-10-17

First stable release, superseding 0.1.4 (the last 0.1.x tag). Source compatibility with 0.1.x is preserved where possible; see the README section *Migrating from 0.1.x*.

### Added
- Swift 6 language mode: `URLRequestClient` is `Sendable`; all shared state lives in actors.
- `RetryPolicy`: exponential back-off with jitter, `Retry-After` support, idempotency-aware (POST/PATCH are not retried unless opted in), per-request overrides.
- Single-flight token refresh: concurrent `401`s wait for one `refreshToken(oldToken:)` call.
- In-flight deduplication of identical `GET`/`HEAD` requests.
- `ResponseCache` with `ResponseCachePolicy` (`cacheFirst`, `networkFirst`, `revalidate` with `ETag`/`If-None-Match`, `cacheOnly`). `cacheId` is now honored.
- `maxConcurrentRequests` limiter, `performURLRequests(_:maxConcurrency:)`, `performURLRequestsCollectingResults`, tuple helpers for 2/3 heterogeneous requests.
- `RequestInterceptor` middleware and `ClosureInterceptor`.
- `NetXResponse` / `performRawRequest` for raw access to body, status, headers and timings.
- Typed throws API: `request(_:) async throws(NetXError)`.
- Native Server-Sent Events: `streamServerSentEvents(_:options:)` (`AsyncThrowingStream`), typed `streamServerSentEvents(_:decoding:)`, `ServerSentEventsOptions` (resume from `lastEventID`, event type filter, back-pressure, idle timeout, reconnect policy), automatic reconnection with `Last-Event-ID`, wait-for-connectivity, allocation-light incremental `ServerSentEventParser`, `activeServerSentEventStreams` / `closeAllServerSentEventStreams()`.
- Dedicated streaming `URLSession` for SSE and WebSockets, isolated from the request connection pool; `streamReconnectPolicy`.
- Managed `WebSocketConnection` (automatic reconnection with back-off, heartbeat pings, observable `states()`, multi-consumer `messages()` and typed `messages(decoding:)`, outgoing queue while reconnecting) plus the client registry: `webSocket(_:id:options:)`, `activeWebSockets`, `webSocket(id:)`, `closeAllWebSockets()`.
- `download(_:to:)` and `upload(_:as:)` with progress events; iOS 27 `ProgressManager` integration.
- `NetworkMonitor` (NWPathMonitor): interface type, expensive/constrained paths, `AsyncStream`, Combine publisher, `@Observable` model (iOS 17), `Observations` (iOS 26), typed `NotificationCenter` messages (iOS 26).
- Fail-fast when offline (`failsFastWhenOffline`) with stale-cache fallback for `networkFirst` requests.
- `NetXMetricsStore` with per-request `RequestMetrics`, `URLSessionTaskMetrics` details (iOS 15+), `@Observable`/`ObservableObject` mirrors.
- `NetXLogger` on `os.Logger` (iOS 14+) with header redaction, log levels and `curl` reproduction (`URLRequest.cURLCommand()`); `OSSignposter` intervals (iOS 15+).
- `LoaderPresenting` protocol to replace the built-in Lottie loader; reference-counted, debounced `LoaderCoordinator`.
- `URLSessionConfiguration.netxDefault(...)` factory (TLS 1.2+, URLCache, optional DNSSEC on iOS 16.1+).
- `APIConfiguration` additions with defaults: `encodableBody`, `urlQueryItems`, `authorizationScheme`, `responseCachePolicy`, `retryPolicy`, `requestTimeout`.
- `EmptyResponse`, raw `Data` and `String` decoding, lenient ISO-8601 / epoch date strategy (`Date.ISO8601FormatStyle` on iOS 15+).
- `MultipartFormData` now writes the provided MIME type and resolves it with `UTType` (iOS 14+) when absent.
- `needAuth` + `authToken` finally set the `Authorization` header.
- Swift Testing suite (fakes, parameterized tests, custom traits) replacing the XCTest suite that depended on a decommissioned server.

### Review pass (same release)
- Token refresh stays single-flight even if the request that started it is cancelled.
- Cache/deduplication keys include every identity and representation header (`cacheKeyHeaderFields`); a `304` without a cached entry is retried without validators; decoding failures count as failures and reach `didFail`.
- `Data?` / `String?` / `EmptyResponse?` responses are passed through like their non-optional counterparts.
- `waitUntilReachable` honours cancellation; `NetworkMonitor` can be restarted after `stop()` and posts notifications in order.
- WebSocket: `close()` racing `connect()` or a slow handshake leaves no socket open, states never leave `.closed`, queued frames are flushed before `.open` (FIFO preserved), the back-off resets only after `stableConnectionInterval` of uptime, late `messages()` subscribers after a voluntary close finish without error, concurrent `webSocket(_:)` calls share one connection.
- SSE streams always use a `URLSessionDataDelegate` transport: chunks that precede a connection drop are delivered before the error (`URLSession.bytes(for:)` could lose them), and bulk chunks are cheaper than per-byte iteration.
- SSE: WHATWG compliance (dataless events dropped, incomplete trailing event discarded, digit-only `retry`, no empty `Last-Event-ID`), optional `reconnectsOnServerClose`, server `retry:` hints capped, CR-only streams delivered live.
- Downloads are staged and moved to the destination only after the status check; a failed download never overwrites or deletes the caller's file.
- Metrics snapshots are internally consistent; query strings are hidden from `.info` logs; `cURLCommand(maxBodyLength:)`.

### Changed
- `ErrorHandler` is now `NetXError` (`ErrorHandler` remains as a type alias). New reasons: `cancelled`, `timeout`, `unacceptableStatusCode`, `rateLimited`, `encodingError`, `cacheMiss`, `streamClosed`.
- `APIConfiguration` and `URLRequestProtocol` inherit from `Sendable`.
- `connectToSSE(router:)` returns `(ServerSentEvent?, Bool)` instead of the EventSource `EVEvent`.
- `HttpMethod` gains `.options`, `isIdempotent` and `isSafe`.
- `NSError` domain is `com.netx.error`.
- Default `JSONDecoder` accepts more date formats (the 0.1.x `yyyy-MM-dd'T'HH:mm:ss.SSSZ` format is still accepted).

### Removed
- Dependencies on `EventSource` and `Cache`.
- SystemConfiguration based `Reachability` (replaced by `NetworkMonitor`).
- `Log` internal logger (replaced by `NetXLogger`).

## [0.1.4] and earlier (0.1.0 – 0.1.4)
- Async/await client, Lottie loader, SystemConfiguration reachability, EventSource based SSE, XCTest suite against a remote server.
