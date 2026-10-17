<p align="center">
  <h1 align="center">NetX</h1>
  <p align="center">A modern, production-grade networking layer for iOS 13+, built on Swift concurrency.</p>
</p>

<p align="center">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white">
  <img alt="Platforms" src="https://img.shields.io/badge/iOS-13%2B-blue">
  <img alt="SPM" src="https://img.shields.io/badge/SwiftPM-compatible-brightgreen">
  <img alt="Concurrency" src="https://img.shields.io/badge/Strict%20Concurrency-checked-success">
  <img alt="License" src="https://img.shields.io/badge/License-MIT-lightgrey">
</p>

NetX turns a plain `enum` describing your API into a fully managed HTTP client: retries with back-off, single-flight
token refresh, request deduplication, response caching, concurrency limits, progress reporting, Server-Sent Events,
WebSockets, metrics and structured logging. Everything is `Sendable`, actor-isolated where state is shared, and
compiles in **Swift 6 language mode** while still deploying to **iOS 13**.

---

## Table of contents

1. [Why NetX](#why-netx)
2. [Requirements & installation](#requirements--installation)
3. [Quick start](#quick-start)
4. [Core concepts](#core-concepts)
5. [Guides](#guides)
   - [Configuring the client](#configuring-the-client)
   - [Describing requests](#describing-requests)
   - [Receiving responses](#receiving-responses)
   - [Multiple requests](#multiple-requests)
   - [Retries & back-off](#retries--back-off)
   - [Authentication & token refresh](#authentication--token-refresh)
   - [Caching](#caching)
   - [Connectivity & offline behaviour](#connectivity--offline-behaviour)
   - [Loader](#loader)
   - [Server-Sent Events](#server-sent-events)
   - [WebSocket](#websocket)
   - [Downloads & uploads](#downloads--uploads)
   - [Interceptors](#interceptors)
   - [Observability: logging, metrics, signposts](#observability-logging-metrics-signposts)
   - [Combine](#combine)
   - [Testing your app](#testing-your-app)
6. [Recipes](#recipes)
   - [A complete API module](#1-a-complete-api-module-router-service-view-model)
   - [Token vault with Keychain and refresh](#2-token-vault-keychain-backed-refreshed-once)
   - [Paginated fetch with bounded concurrency](#3-paginated-fetch-with-bounded-concurrency)
   - [Offline-first screen](#4-offline-first-screen)
   - [Upload with a progress bar](#5-upload-with-a-progress-bar)
   - [Live prices over SSE, resumable](#6-live-prices-over-sse-resumable-across-launches)
   - [Chat over WebSocket](#7-chat-over-websocket)
   - [Request signing and tracing interceptor](#8-request-signing-and-tracing-interceptor)
   - [Multi-environment / multi-tenant clients](#9-multi-environment--multi-tenant-clients)
   - [Bridging to completion handlers](#10-bridging-to-completion-handlers)
   - [Unit-testing a feature](#11-unit-testing-a-feature)
7. [FAQ](#faq)
8. [Feature availability by iOS version](#feature-availability-by-ios-version)
9. [Architecture](#architecture)
10. [Enterprise checklist](#enterprise-checklist)
11. [Thread-safety guarantees](#thread-safety-guarantees)
12. [Migrating from 0.1.x](#migrating-from-01x)
13. [Running the test suite](#running-the-test-suite)
14. [License](#license)

---

## Why NetX

| Need | What NetX gives you |
| --- | --- |
| **Describe once, call anywhere** | An `APIConfiguration` enum per backend. No `URLRequest` boilerplate in features. |
| **Resilience** | Exponential back-off with jitter, `Retry-After` support, idempotency-aware retries, timeouts, fail-fast when offline. |
| **Correct auth under load** | A `401` triggers **one** token refresh even when dozens of requests fail at once; every waiting request is replayed with the new token. |
| **Speed** | Identical in-flight `GET`s share one connection; in-memory response cache with TTL and `ETag` revalidation; per-task `URLSessionTaskMetrics`. |
| **Control** | Global and per-request concurrency limits, cancellation that reaches the socket, interceptors for signing/tracing. |
| **Streaming** | Native Server-Sent Events with resume/filter/back-pressure, managed WebSockets (reconnection, heartbeat, state, registry), downloads and uploads with progress. |
| **Observability** | `os.Logger` with secret redaction, `curl` reproduction of any request, metrics store with `@Observable` mirrors, Instruments signposts. |
| **Zero surprises** | One error type (`NetXError`) with status code, payload and retryability. `Sendable` everywhere. |

---

## Requirements & installation

| | Minimum |
| --- | --- |
| Deployment target | iOS 13.0 |
| Xcode | 16.0 (Swift 6 toolchain) |
| Dependencies | [Lottie](https://github.com/airbnb/lottie-ios) (only for the built-in loader animation) |

Swift Package Manager:

```swift
dependencies: [
    .package(url: "https://github.com/AndrexOfficial/NetX.git", from: "1.0.0")
],
targets: [
    .target(name: "App", dependencies: [.product(name: "NetX", package: "NetX")])
]
```

Your app can use Swift 5 or Swift 6 language mode; NetX itself is compiled in Swift 6 mode with strict concurrency.

> **Deployment floor is set by your Xcode.** The manifest declares iOS 13 and every iOS 13/14 code path is kept and
> tested (via the `forcesLegacyTransport` hook), but Xcode 27 only builds for iOS 15 and later and silently raises the
> deployment target to 15.0. Use an older Xcode if you still ship to iOS 13 or 14.

---

## Quick start

**1. Describe your API** with an enum conforming to `APIConfiguration`:

```swift
import NetX

enum UserRouter: APIConfiguration {
    case me
    case search(query: String)
    case update(name: String)

    var baseURL: String { "https://api.example.com/v1/" }

    var path: String? {
        switch self {
        case .me, .update: return "users/me"
        case .search: return "users"
        }
    }

    var urlMethod: HttpMethod {
        switch self {
        case .me, .search: return .get
        case .update: return .patch
        }
    }

    var urlParameters: [String: String]? {
        guard case .search(let query) = self else { return nil }
        return ["q": query]
    }

    var encodableBody: (any Encodable)? {
        guard case .update(let name) = self else { return nil }
        return ["name": name]
    }

    var needAuth: Bool { true }
    var authToken: String? { TokenVault.shared.accessToken }

    func refreshToken(oldToken: String?) async throws -> Bool {
        try await TokenVault.shared.refresh()   // called at most once, even under heavy concurrency
    }
}
```

Put the boilerplate you share across routers in a single extension (this is how you "set defaults"):

```swift
extension APIConfiguration {
    var encodedPath: String? { nil }
    var commonHeaders: [String: String]? { ["Accept": "application/json"] }
    var customHeaders: [(String, String)]? { nil }
    var body: [String: Any]? { nil }
    var multipartFormDataBody: MultipartFormData? { nil }
    var encodedBody: [String: String]? { nil }
    var bodyAsData: Data? { nil }
    var needsToPrintLogs: Bool { true }
    var needsURLEncoding: Bool { true }
    var successStatusCodes: [Int] { Array(200..<300) }
    var loaderLottieConfig: (loaderName: String, backgroundDimming: Bool)? { nil }
    func setAuthToken(token: String?) {}
    func isTokenValid(token: String?) -> Bool { false }
    func setCachedObject<T: Codable>(modelToCache: T, cacheId: String?) {}
}
```

**2. Create a client** (one per backend is a good default):

```swift
let configuration = RequestClientConfigurator(
    urlSession: URLSession(configuration: .netxDefault()),
    needsLoader: false,
    needsRetry: true,
    retryLimit: 3,
    timeoutInterval: 30,
    cachePolicy: .useProtocolCachePolicy
).with {
    $0.maxConcurrentRequests = 6
    $0.defaultResponseCachePolicy = .ignore
    $0.logLevel = .info
}

let client = URLRequestClient(requestClientConfigurator: configuration)
```

**3. Call it:**

```swift
struct User: Codable, Sendable { let id: String; let name: String }

let me: User = try await client.performURLRequest(UserRouter.me)

// Typed throws: `error` is a NetXError, no casting.
do {
    let results: [User] = try await client.request(UserRouter.search(query: "ada"))
} catch {
    if error.isUnauthorized { showLogin() }
    else if error.isConnectionAbsent { showOfflineBanner() }
    else { showAlert(error.errorDescription) }
}
```

---

## Core concepts

| Type | Role |
| --- | --- |
| `APIConfiguration` | A `Sendable` description of one endpoint family: URL, method, headers, body, auth, success codes, per-request policies. |
| `URLRequestProtocol` | The client abstraction your features depend on (so they can be tested with a fake). |
| `URLRequestClient` | The concrete, thread-safe client. Holds the retry/refresh/cache/dedup machinery. |
| `RequestClientConfigurator` | Immutable configuration of a client: session, policies, logging, interceptors, loader. |
| `NetXResponse` | Raw result of a request: body, status, headers, timings, cache/dedup flags. |
| `NetXError` | The only error type thrown. `statusCode`, `responseData`, `isRetryable`, `isUnauthorized`, `isCancelled`, `isTimeout`, `isConnectionAbsent`. |

---

## Guides

### Configuring the client

Every option is a property of `RequestClientConfigurator` with a sensible default:

| Option | Default | Purpose |
| --- | --- | --- |
| `urlSession` | `.shared` | Use `URLSession(configuration: .netxDefault())` for a tuned session (TLS 1.2+, URLCache, optional DNSSEC). |
| `needsRetry` / `retryPolicy` | `true` / 3 retries | See [Retries](#retries--back-off). `retryLimit` (0.1.x) mirrors `retryPolicy.maxRetries`. |
| `timeoutInterval` | 30 s | Per-request timeout; routers can override with `requestTimeout`. |
| `defaultResponseCachePolicy` | `.ignore` | See [Caching](#caching). |
| `responseCacheConfiguration` | 100 entries / 20 MB | LRU limits of the in-memory cache. |
| `deduplicatesInFlightRequests` | `true` | Identical `GET`/`HEAD` requests share one network call. |
| `cacheKeyHeaderFields` | auth, cookie, accept*, content-type, range, conditional headers | Headers hashed into cache and deduplication keys. Add custom identity headers here. |
| `maxConcurrentRequests` | `nil` | FIFO limiter on simultaneous requests. |
| `failsFastWhenOffline` | `true` | Throw `connectionAbsent` immediately instead of waiting for a timeout. |
| `logLevel` / `redactedHeaderFields` | `.info` / auth headers | See [Observability](#observability-logging-metrics-signposts). |
| `interceptors` | `[]` | See [Interceptors](#interceptors). |
| `jsonDecoder` / `jsonEncoder` | `.netxDefault()` | Lenient ISO-8601 + epoch dates. Replace with your own. |
| `needsLoader` / `loaderPresenter` / `loaderHideDelay` | `true` / Lottie / 150 ms | See [Loader](#loader). |
| `collectsMetrics` / `metricsCapacity` | `true` / 200 | See [Metrics](#observability-logging-metrics-signposts). |
| `allowsPersistentDNS` | `false` | iOS 18+: reuse DNS answers across launches. |
| `serverSentEventsIdleTimeout` / `serverSentEventsReconnects` | 300 s / `true` | See [SSE](#server-sent-events). |
| `streamReconnectPolicy` | 10 retries, 1 s → 30 s | Back-off for SSE and WebSocket reconnections. |
| `networkMonitor` | `NetworkMonitor.shared` | Inject a fake in tests. |
| `retrySleeper` | system clock | Inject a fake in tests to skip waits. |

### Describing requests

`APIConfiguration` supports every common body encoding; the first non-`nil` one wins, in this order:

| Property | Encoding | `Content-Type` (if not set by you) |
| --- | --- | --- |
| `multipartFormDataBody` | `multipart/form-data` (RFC 7578) | `multipart/form-data; boundary=…` |
| `body: [String: Any]?` | `JSONSerialization` | `application/json` |
| `encodableBody: (any Encodable)?` | the client's `JSONEncoder` | `application/json` |
| `encodedBody: [String: String]?` | `application/x-www-form-urlencoded` | `application/x-www-form-urlencoded; charset=utf-8` |
| `bodyAsData: Data?` | raw | none |

```swift
var form = MultipartFormData()
form.addField(key: "title", value: "Invoice")
form.addFile(key: "file", data: pdfData, fileName: "invoice.pdf")   // MIME type resolved via UTType (iOS 14+)
```

Headers: `commonHeaders` (shared), `customHeaders` (per case, applied after), then `Authorization` from
`authToken` + `authorizationScheme` (`.bearer` by default; `.basic`, `.raw`, `.custom(prefix:)`) when `needAuth` is
`true` and you did not set the header yourself.

Query: `urlParameters` (sorted, stable URLs) plus `urlQueryItems` for repeated keys (`ids=1&ids=2`).

Per-request policies: `retryPolicy`, `responseCachePolicy`, `requestTimeout`, `successStatusCodes`.

### Receiving responses

```swift
let user: User = try await client.performURLRequest(router)           // any Codable
let bytes: Data = try await client.performURLRequest(router)          // raw body
let text: String = try await client.performURLRequest(router)         // UTF-8 body
let maybe: User? = try await client.performURLRequest(router)         // empty body → nil
try await client.perform(router)                                      // 204 No Content

let response = try await client.performRawRequest(router)             // NetXResponse
response.statusCode; response.header("x-request-id"); response.duration
response.isFromCache; response.wasDeduplicated; response.retryCount; response.transportMetrics
let user: User = try response.decode()
```

Dates: the default decoder accepts `2024-01-31T10:20:30Z`, fractional seconds, offsets, date-only strings and epoch
seconds/milliseconds. Override `jsonDecoder` for other strategies (e.g. `.convertFromSnakeCase`).

### Multiple requests

```swift
// Same type, ordered results, at most 4 in flight, fail-fast
let pages: [Page] = try await client.performURLRequests(pageRouters, maxConcurrency: 4)

// Never throws: one Result per request
let results: [Result<Page, NetXError>] = await client.performURLRequestsCollectingResults(pageRouters)

// Different types, in parallel
let (profile, settings): (Profile, Settings) = try await client.performURLRequests(UserRouter.me, SettingsRouter.current)
```

Behind the scenes:

- **Deduplication** — twenty views asking for `GET /me` at the same moment produce **one** request; everyone gets the same bytes. Keyed on method, URL, body and the identity/representation headers listed in `cacheKeyHeaderFields` (`Authorization`, `Cookie`, `X-Auth-Token`, `Accept*`, `Range`, conditional headers…), so different users never share a response. Add your own identity header to that set if you authenticate differently.
- **Concurrency limit** — `maxConcurrentRequests` queues extra requests FIFO; waiting honours cancellation.
- **Cancellation** — cancelling the `Task` cancels the `URLSessionTask`, stops retries and releases permits.

### Retries & back-off

```swift
configuration.retryPolicy = RetryPolicy(
    maxRetries: 3,
    baseDelay: 0.5,                 // 0.5s, 1s, 2s, 4s… capped by maxDelay
    maxDelay: 15,
    multiplier: 2,
    jitter: 0.25,                   // ±25% to avoid thundering herds
    retryableStatusCodes: [408, 425, 429, 500, 502, 503, 504],
    retryableURLErrorCodes: [.timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed],
    retriesNonIdempotentMethods: false,   // POST / PATCH are never retried unless you opt in
    honorsRetryAfterHeader: true          // a Retry-After header replaces the computed delay
)
```

Presets: `.none`, `.default`, `.aggressive`. A router can override the client policy with `retryPolicy`.
`401` handling and cache fallbacks do not consume the retry budget.

### Authentication & token refresh

1. Every request with `needAuth == true` gets `Authorization` from `authToken`.
2. On `401`, NetX checks whether `authToken` already changed (another request refreshed it): if so the request is
   simply rebuilt and replayed.
3. Otherwise, if `isTokenValid(token:)` returns `true`, the request is replayed once as-is (transient server issue).
4. Otherwise `refreshToken(oldToken:)` runs **single-flight**: concurrent `401`s await the same refresh. On success
   every waiting request is rebuilt with the new `authToken` and replayed; on failure `NetXError` with
   `isUnauthorized == true` is thrown (`expiredToken`, or the server message when the `401` body contains one).
5. A successful response carrying an `Authorization` header is forwarded to `setAuthToken(token:)` (responses without it do not call the hook).

Each request handles `401` at most once, so a refresh that yields a still-invalid token cannot loop.

### Caching

The in-memory `ResponseCache` is keyed on the request fingerprint, or on the explicit `cacheId` you pass to
`performURLRequest(_:cacheId:)` (useful to share an entry across routes or to cache a `POST`).

| `ResponseCachePolicy` | Behaviour |
| --- | --- |
| `.ignore` (default) | Never read, never write. |
| `.cacheFirst(maxAge:)` | Serve a fresh entry without touching the network; otherwise load and store. |
| `.networkFirst(maxAge:)` | Always load; on transport failure, offline or `5xx` serve the cached entry (younger than `maxAge`, any age if `nil`). |
| `.revalidate(maxAge:)` | Conditional request with `If-None-Match` / `If-Modified-Since`; a `304` is served from cache. Within `maxAge` the network is skipped. |
| `.cacheOnly` | Serve the cache or throw `cacheMiss`. |

```swift
var catalog = CatalogRouter.list
// per request
extension CatalogRouter { var responseCachePolicy: ResponseCachePolicy? { .revalidate(maxAge: 300) } }

await client.clearCache()
await client.responseCache.remove(key)
```

`Cache-Control: no-store` responses are never stored; `max-age` is honoured when the policy has no explicit limit.
A `304` that arrives after the entry was evicted is transparently retried without validators. The HTTP-level `URLCache`
of your `URLSession` keeps working independently.

### Connectivity & offline behaviour

`NetworkMonitor` (built on `NWPathMonitor`) exposes the interface type, expensive/constrained paths and, on iOS 26,
ultra-constrained paths. Requests fail fast with `connectionAbsent` while offline (`failsFastWhenOffline`), except
`networkFirst` requests that fall back to the cache.

```swift
client.isNetworkReachable
client.networkStatus.interface                          // .wifi, .cellular, .wiredEthernet…

for await status in NetworkMonitor.shared.statusUpdates() { … }    // AsyncStream
NetworkMonitor.shared.statusPublisher                                 // Combine (iOS 13+)
try await NetworkMonitor.shared.waitUntilReachable(timeout: 10)

// SwiftUI
@StateObject var network = NetworkStatusObserver()        // iOS 13+ (ObservableObject)
@State var network = NetworkStatusModel()                 // iOS 17+ (@Observable)
for await status in network.statusChanges { … }           // iOS 26+ (Observations)

// iOS 26+: typed notifications delivered on the main actor
let token = NotificationCenter.default.addObserver(of: NetworkMonitor.shared, for: NetworkStatusDidChangeMessage.self) { message in
    banner.isHidden = message.status.isReachable
}
```

### Loader

With `needsLoader == true` and a router returning `loaderLottieConfig`, NetX shows a full-screen Lottie animation
while requests are running. The loader is reference counted (shown once for N concurrent requests) and hidden with a
short debounce (`loaderHideDelay`) so chained requests do not flicker.

Replace the UI entirely by implementing `LoaderPresenting`:

```swift
struct SwiftUILoaderPresenter: LoaderPresenting {
    @MainActor func show(_ configuration: LoaderConfiguration) { AppState.shared.isLoading = true }
    @MainActor func hide() { AppState.shared.isLoading = false }
}
configuration.loaderPresenter = SwiftUILoaderPresenter()
```

### Server-Sent Events

```swift
for try await event in client.streamServerSentEvents(FeedRouter.live) {
    let update: PriceUpdate = try event.decodeData()
    print(event.id, event.event, event.retry)
}

// Typed stream: `data` decoded as JSON, undecodable events skipped
for try await update in client.streamServerSentEvents(FeedRouter.live, decoding: PriceUpdate.self) { … }

// Options: resume, filter, back-pressure, custom reconnection
let options = ServerSentEventsOptions(
    lastEventID: persistedEventID,                 // sent as Last-Event-ID on the first connection
    eventTypes: ["price", "message"],              // drop everything else at the source
    reconnectPolicy: RetryPolicy(maxRetries: 20, baseDelay: 2, maxDelay: 60),
    idleTimeout: 120,                              // reconnect when the server is silent for 2 minutes
    bufferingPolicy: .bufferingNewest(100)         // keep only the latest 100 events for slow consumers
)
for try await event in client.streamServerSentEvents(FeedRouter.live, options: options) { … }

client.activeServerSentEventStreams
client.closeAllServerSentEventStreams()           // e.g. on logout
```

How the connection is kept healthy and fast:

- Streams (and WebSockets) run on a **dedicated `URLSession`** tuned for long-lived connections (no cache,
  `waitsForConnectivity`, generous resource timeout), so they never consume the connection pool used by
  regular API calls.
- The body is read through a `URLSessionDataDelegate` on every OS version: chunks arrive in bulk and in order, and a
  chunk received before a connection drop is always delivered before the error (unlike `URLSession.bytes(for:)`,
  which can lose the tail of a dropped stream). The incremental parser matches field names byte-wise and only
  allocates when an event is dispatched (10k events parse in well under a second on a simulator).
- `Accept: text/event-stream` and `Cache-Control: no-cache` are added automatically.
- When the device is offline the stream waits for connectivity instead of failing.
- Transport failures reconnect with `streamReconnectPolicy` (or the server's `retry:` hint, capped by
  `maxRetryAfter`) sending `Last-Event-ID`; the attempt counter resets as soon as events flow again. HTTP errors are
  thrown immediately. A clean close by the server ends the sequence unless `reconnectsOnServerClose` is set.
- The parser follows the WHATWG EventSource specification: events without `data` are not dispatched (their `id` and
  `retry` still apply), an event cut before its blank line is discarded, `retry` accepts digits only.
- Dropping the sequence (or cancelling the task) closes the connection.
- `connectToSSE(router:)` from 0.1.x still returns the first event.

### WebSocket

`client.webSocket(_:)` returns a **managed connection**: automatic reconnection with back-off, heartbeat pings,
observable state, multi-consumer message streams and an outgoing queue used while (re)connecting.

```swift
var options = WebSocketConnection.Options()
options.pingInterval = 20                                  // heartbeat; a failed ping reconnects
options.reconnectPolicy = RetryPolicy(maxRetries: 10, baseDelay: 1, maxDelay: 30)
options.outgoingQueueLimit = 50                            // frames sent while reconnecting are queued

let socket = try await client.webSocket(ChatRouter.room("swift"), id: "chat.swift", options: options)
let incoming = socket.messages()                           // subscribe before connecting
let typed = socket.messages(decoding: ChatEvent.self)      // JSON frames decoded, bad frames skipped
socket.connect()

try await socket.send(.text("hello"))
try await socket.send(json: ChatMessage(text: "typed payload"))

for await state in socket.states() {                       // .idle → .connecting → .open → .reconnecting(attempt:) → .closed
    statusLabel.text = "\(state)"
}
for try await message in incoming { … }

socket.close()                                             // final: no reconnection, streams finish
```

Connection management on the client:

```swift
client.activeWebSockets                 // open or reconnecting connections
client.webSocket(id: "chat.swift")      // lookup
try await client.webSocket(router)      // same endpoint → same connection until it is closed
client.closeAllWebSockets()             // e.g. on logout or when the app goes to background
```

The handshake is confirmed with a ping, and `.open` is reported only after the frames queued while connecting were
written, so sends stay in order. The back-off counter restarts only after a connection stayed open for
`stableConnectionInterval` (30 s by default, `0` = after every handshake), so a flapping server, even one that greets
before dropping, exhausts `reconnectPolicy` instead of reconnecting forever. Connections are keyed by the explicit `id`
or by the request fingerprint (URL, identity headers); concurrent callers always receive the same instance and the
options of the first caller win.

### Downloads & uploads

```swift
for try await event in client.download(FileRouter.invoice(id), to: destinationURL) {
    switch event {
    case .progress(let progress): progressView.progress = progress.fractionCompleted ?? 0
    case .finished(let fileURL, let response): open(fileURL)
    }
}

for try await event in client.upload(MediaRouter.upload(form), as: UploadReceipt.self) {
    switch event {
    case .progress(let progress): …
    case .finished(let receipt, _): …
    }
}

// iOS 27+: Foundation's ProgressManager / ProgressReporter
let (events, progress) = client.downloadWithProgress(FileRouter.invoice(id))
```

Cancelling the task that iterates a stream (download, upload, SSE) cancels the underlying transfer; following
standard `AsyncSequence` semantics the loop simply ends (check `Task.isCancelled` if you need to tell the two
apart). Errors are thrown when the *transfer* fails: HTTP errors, transport failures, `closeAll…()` calls.

Downloads are staged in a NetX temporary folder and moved to `destination` only after the status code was accepted:
a failed download never replaces an existing file, and a directory is never used as destination.

### Interceptors

```swift
struct TracingInterceptor: RequestInterceptor {
    func adapt(_ request: URLRequest, for router: APIConfiguration) async throws -> URLRequest {
        var request = request
        request.setValue(Trace.current.id, forHTTPHeaderField: "X-Trace-Id")
        return request
    }
    func didReceive(_ response: NetXResponse, for router: APIConfiguration) async { Analytics.track(response) }
    func didFail(with error: NetXError, for router: APIConfiguration) async { Analytics.track(error) }
}
configuration.interceptors = [TracingInterceptor(), ClosureInterceptor(adapt: { request, _ in request })]
```

`adapt` runs before every attempt, including the replay after a token refresh.

### Observability: logging, metrics, signposts

**Logging** goes through `os.Logger` (iOS 14+, subsystem `com.netx`, category `network`) or `os_log` on iOS 13.

| Level | Output |
| --- | --- |
| `.off` | nothing |
| `.error` | failed requests |
| `.info` | `→ GET https://…` / `← 200 GET https://… in 120ms ✅ [cache]` |
| `.debug` | headers (secrets redacted), bodies (truncated), a `curl` command to reproduce the request, transport timings |

Routers with `needsToPrintLogs == false` only log failures. `Authorization`, `Proxy-Authorization`, `X-Api-Key`,
`X-Auth-Token`, `Cookie` and `Set-Cookie` are redacted everywhere (`redactedHeaderFields`); query strings (often
signed) appear only at `.debug`, and `curl` reproductions in logs omit bodies larger than `maxBodyLength`.

**Metrics**: every request records a `RequestMetrics` (method, URL, duration, outcome, retries, cache/dedup flags,
`URLSessionTaskMetrics` on iOS 15+). Aggregate with `client.metrics.snapshot()` (counts, success rate, average and
p95 latency, bytes), observe with `client.metrics.updates()`, or bind SwiftUI to `NetXMetricsObserver` (iOS 13) /
`NetXMetricsModel` (iOS 17, `@Observable`).

**Instruments**: each request is an `OSSignposter` interval (iOS 15+) in the *Points of Interest* track.

### Combine

```swift
client.publisher(for: UserRouter.me)
    .receive(on: DispatchQueue.main)
    .sink(receiveCompletion: { … }, receiveValue: { (user: User) in … })
```

The request starts on subscription and is cancelled with it.

### Testing your app

Depend on `URLRequestProtocol` and inject a fake:

```swift
final class FakeClient: URLRequestProtocol {
    var stubs: [String: any Codable & Sendable] = [:]
    func performURLRequest<T: Codable>(_ router: APIConfiguration, cacheId: String?) async throws -> T {
        guard let value = stubs[router.path ?? ""] as? T else { throw NetXError.generic(message: "no stub") }
        return value
    }
    func performMockURLRequest<T: Codable>(jsonFileName: String) async throws -> T { fatalError() }
    func connectToSSE(router: APIConfiguration) async throws -> (ServerSentEvent?, Bool) { (nil, true) }
}
```

Or test against the real client with a `URLProtocol` stub: `RequestClientConfigurator` accepts your `URLSession`,
a `RetrySleeping` fake (no waiting in tests) and a `NetworkStatusProviding` fake. NetX's own suite under
`Tests/NetXTests` is a complete example built with Swift Testing.

---

## Recipes

Copy-paste starting points for the situations that come up in every app. They only use public NetX API.

### 1. A complete API module (router, service, view model)

```swift
import NetX

// MARK: Models
struct Product: Codable, Sendable, Identifiable {
    let id: Int
    let name: String
    let price: Decimal
}

struct Page<Item: Codable & Sendable>: Codable, Sendable {
    let items: [Item]
    let nextCursor: String?
}

// MARK: Router — one case per endpoint, no URLRequest code anywhere else
enum CatalogRouter: APIConfiguration {
    case products(cursor: String?)
    case product(id: Int)
    case create(name: String, price: Decimal)

    var baseURL: String { AppEnvironment.current.apiBaseURL }      // "https://api.example.com/v1/"

    var path: String? {
        switch self {
        case .products, .create: return "products"
        case .product(let id): return "products/\(id)"
        }
    }

    var urlMethod: HttpMethod {
        if case .create = self { return .post }
        return .get
    }

    var urlParameters: [String: String]? {
        guard case .products(let cursor?) = self else { return nil }
        return ["cursor": cursor]
    }

    var encodableBody: (any Encodable)? {
        guard case .create(let name, let price) = self else { return nil }
        return ["name": name, "price": "\(price)"]
    }

    var responseCachePolicy: ResponseCachePolicy? {
        switch self {
        case .products: return .revalidate(maxAge: 60)       // conditional GET, served from cache for a minute
        case .product: return .cacheFirst(maxAge: 300)
        case .create: return nil                             // never cache writes
        }
    }

    var needAuth: Bool { true }
    var authToken: String? { TokenVault.shared.accessToken }
    func refreshToken(oldToken: String?) async throws -> Bool { try await TokenVault.shared.refresh() }
}

// Shared defaults for every router of the app (see Quick start)
extension APIConfiguration {
    var encodedPath: String? { nil }
    var commonHeaders: [String: String]? { ["Accept": "application/json", "X-App-Version": AppEnvironment.version] }
    var customHeaders: [(String, String)]? { nil }
    var body: [String: Any]? { nil }
    var multipartFormDataBody: MultipartFormData? { nil }
    var encodedBody: [String: String]? { nil }
    var bodyAsData: Data? { nil }
    var needsToPrintLogs: Bool { true }
    var needsURLEncoding: Bool { true }
    var successStatusCodes: [Int] { Array(200..<300) }
    var loaderLottieConfig: (loaderName: String, backgroundDimming: Bool)? { nil }
    func setAuthToken(token: String?) {}
    func isTokenValid(token: String?) -> Bool { false }
    func setCachedObject<T: Codable>(modelToCache: T, cacheId: String?) {}
}

// MARK: Client — one per backend, created once
enum API {
    static let client: URLRequestClient = {
        let configurator = RequestClientConfigurator(
            urlSession: URLSession(configuration: .netxDefault()),
            needsLoader: false,
            needsRetry: true,
            retryLimit: 3,
            timeoutInterval: 30,
            cachePolicy: .useProtocolCachePolicy
        ).with {
            $0.maxConcurrentRequests = 6
            $0.logLevel = AppEnvironment.isDebugBuild ? .debug : .info
            $0.interceptors = [TracingInterceptor()]
        }
        return URLRequestClient(requestClientConfigurator: configurator)
    }()
}

// MARK: Service — depends on the protocol, so it can be faked in tests
protocol CatalogService: Sendable {
    func products(after cursor: String?) async throws -> Page<Product>
    func product(id: Int) async throws -> Product
    func create(name: String, price: Decimal) async throws -> Product
}

struct LiveCatalogService: CatalogService {
    var client: any URLRequestProtocol = API.client

    func products(after cursor: String?) async throws -> Page<Product> {
        try await client.performURLRequest(CatalogRouter.products(cursor: cursor))
    }

    func product(id: Int) async throws -> Product {
        try await client.request(CatalogRouter.product(id: id))          // typed throws: NetXError
    }

    func create(name: String, price: Decimal) async throws -> Product {
        try await client.performURLRequest(CatalogRouter.create(name: name, price: price))
    }
}

// MARK: View model — cancels superseded loads, maps errors to copy
@MainActor
final class CatalogViewModel: ObservableObject {
    @Published private(set) var products: [Product] = []
    @Published private(set) var message: String?
    @Published private(set) var isLoading = false

    private let service: any CatalogService
    private var loadTask: Task<Void, Never>?

    init(service: any CatalogService = LiveCatalogService()) {
        self.service = service
    }

    func load() {
        loadTask?.cancel()                                  // cancels the in-flight request too
        loadTask = Task {
            isLoading = true
            defer { isLoading = false }
            do {
                products = try await service.products(after: nil).items
                message = nil
            } catch let error as NetXError where error.isCancelled {
                // superseded by a newer load: nothing to show
            } catch let error as NetXError {
                message = error.isConnectionAbsent ? "You are offline. Showing nothing new." : error.errorDescription
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
```

### 2. Token vault (Keychain-backed, refreshed once)

Routers read the token synchronously on every request, so keep a cached copy behind a lock. The refresh call must
go through a client **without** `needAuth` (or plain `URLSession`), otherwise a rejected refresh would itself trigger
a refresh.

```swift
final class TokenVault: @unchecked Sendable {
    static let shared = TokenVault()

    private let lock = NSLock()
    private var cachedAccessToken: String? = Keychain.string(for: "access_token")

    var accessToken: String? {
        lock.lock(); defer { lock.unlock() }
        return cachedAccessToken
    }

    /// Called by NetX at most once per expired token, even when many requests fail at the same time.
    func refresh() async throws -> Bool {
        guard let refreshToken = Keychain.string(for: "refresh_token") else { return false }
        struct Tokens: Decodable { let accessToken: String; let refreshToken: String }
        let tokens: Tokens = try await AuthAPI.client.request(AuthRouter.refresh(token: refreshToken))   // AuthRouter.needAuth == false
        lock.lock()
        cachedAccessToken = tokens.accessToken
        lock.unlock()
        Keychain.set(tokens.accessToken, for: "access_token")
        Keychain.set(tokens.refreshToken, for: "refresh_token")
        return true
    }

    func signOut() async {
        lock.lock(); cachedAccessToken = nil; lock.unlock()
        Keychain.removeAll()
        await API.client.clearCache()          // never serve the previous user's responses
        API.client.closeAllWebSockets()
        API.client.closeAllServerSentEventStreams()
    }
}
```

When the refresh returns `false` (or throws), every waiting request fails with `isUnauthorized == true`: that is the
place to route the user to the login screen.

### 3. Paginated fetch with bounded concurrency

```swift
enum SearchRouter: APIConfiguration {
    case page(Int, query: String)
    var baseURL: String { "https://api.example.com/v1/" }
    var path: String? { "search" }
    var urlParameters: [String: String]? {
        guard case .page(let number, let query) = self else { return nil }
        return ["q": query, "page": "\(number)"]
    }
    var urlMethod: HttpMethod { .get }
    var needAuth: Bool { false }
    var authToken: String? { nil }
    func refreshToken(oldToken: String?) async throws -> Bool { false }
}

// 10 pages, at most 3 in flight, results in page order, first failure cancels the rest
let pages: [Page<Product>] = try await API.client.performURLRequests(
    (1...10).map { SearchRouter.page($0, query: "tyres") },
    maxConcurrency: 3
)
let products = pages.flatMap(\.items)

// Tolerant variant: keep what succeeded, report what failed
let results: [Result<Page<Product>, NetXError>] = await API.client.performURLRequestsCollectingResults(
    (1...10).map { SearchRouter.page($0, query: "tyres") }
)
let loaded = results.compactMap { try? $0.get() }
let failedPages = results.indices.filter { if case .failure = results[$0] { return true } else { return false } }
```

### 4. Offline-first screen

```swift
extension FeedRouter {
    // Always try the network; when it fails (offline, 5xx, timeout) show yesterday's feed instead of an error.
    var responseCachePolicy: ResponseCachePolicy? { .networkFirst(maxAge: 24 * 3600) }
}

struct FeedScreen: View {
    @StateObject private var network = NetworkStatusObserver()       // iOS 13+; use NetworkStatusModel on iOS 17+
    @StateObject private var viewModel = FeedViewModel()

    var body: some View {
        List(viewModel.entries) { EntryRow($0) }
            .overlay(alignment: .top) {
                if !network.status.isReachable {
                    Text(viewModel.isStale ? "Offline — showing saved feed" : "Offline")
                        .padding(8)
                        .background(.yellow.opacity(0.9), in: Capsule())
                }
            }
            .task { await viewModel.load() }
    }
}

@MainActor
final class FeedViewModel: ObservableObject {
    @Published private(set) var entries: [Entry] = []
    @Published private(set) var isStale = false

    func load() async {
        do {
            let response = try await API.client.performRawRequest(FeedRouter.latest)
            entries = try response.decode([Entry].self)
            isStale = response.isFromCache          // true when the stale copy was served
        } catch {
            entries = []
        }
    }
}
```

### 5. Upload with a progress bar

```swift
enum MediaRouter: APIConfiguration {
    case upload(image: Data, caption: String)
    var baseURL: String { "https://api.example.com/v1/" }
    var path: String? { "media" }
    var urlMethod: HttpMethod { .post }
    var multipartFormDataBody: MultipartFormData? {
        guard case .upload(let image, let caption) = self else { return nil }
        var form = MultipartFormData()
        form.addField(key: "caption", value: caption)
        form.addFile(key: "file", data: image, fileName: "photo.jpg")        // MIME type resolved automatically
        return form
    }
    // ...auth as in Recipe 1
}

struct UploadReceipt: Codable, Sendable { let id: String; let url: URL }

@MainActor
final class UploadViewModel: ObservableObject {
    @Published var progress: Double = 0
    @Published var receipt: UploadReceipt?
    private var task: Task<Void, Never>?

    func upload(_ image: Data, caption: String) {
        task = Task {
            do {
                for try await event in API.client.upload(MediaRouter.upload(image: image, caption: caption), as: UploadReceipt.self) {
                    switch event {
                    case .progress(let value): progress = value.fractionCompleted ?? 0
                    case .finished(let receipt, _): self.receipt = receipt
                    }
                }
            } catch {
                progress = 0
            }
        }
    }

    func cancel() { task?.cancel() }      // stops the transfer; the loop simply ends
}

// SwiftUI
ProgressView(value: viewModel.progress)
```

Downloads work the same way with `client.download(router, to: destination)`; on iOS 27 `downloadWithProgress`
returns a `ProgressReporter` you can hand to `ProgressView`.

### 6. Live prices over SSE, resumable across launches

```swift
struct PriceUpdate: Decodable, Sendable { let symbol: String; let price: Decimal }

final class PriceFeed: Sendable {
    private let client: URLRequestClient

    init(client: URLRequestClient = API.client) { self.client = client }

    /// Resumes from the last event seen in a previous session and keeps only the latest 200 updates for slow UIs.
    func updates() -> AsyncThrowingStream<PriceUpdate, any Error> {
        let options = ServerSentEventsOptions(
            lastEventID: UserDefaults.standard.string(forKey: "prices.lastEventID"),
            eventTypes: ["price"],
            reconnectPolicy: RetryPolicy(maxRetries: 50, baseDelay: 1, maxDelay: 30),
            idleTimeout: 90,
            bufferingPolicy: .bufferingNewest(200),
            reconnectsOnServerClose: true          // load balancers cut idle streams; keep the feed alive
        )
        let events = client.streamServerSentEvents(PricesRouter.live, options: options)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await event in events {
                        if let id = event.id { UserDefaults.standard.set(id, forKey: "prices.lastEventID") }
                        if let update: PriceUpdate = try? event.decodeData() { continuation.yield(update) }
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// SwiftUI
.task {
    do {
        for try await update in PriceFeed().updates() { prices[update.symbol] = update.price }
    } catch {
        feedError = error.localizedDescription        // reconnection policy exhausted
    }
}
```

If you do not need the ids, `client.streamServerSentEvents(PricesRouter.live, decoding: PriceUpdate.self)` gives
you the typed stream directly.

### 7. Chat over WebSocket

```swift
struct ChatEvent: Codable, Sendable { let user: String; let text: String; let sentAt: Date }

@MainActor
final class ChatViewModel: ObservableObject {
    @Published private(set) var messages: [ChatEvent] = []
    @Published private(set) var status = "Connecting…"
    private var socket: WebSocketConnection?
    private var tasks: [Task<Void, Never>] = []

    func join(room: String) async throws {
        var options = WebSocketConnection.Options()
        options.pingInterval = 20
        options.reconnectPolicy = RetryPolicy(maxRetries: 20, baseDelay: 1, maxDelay: 30)

        let socket = try await API.client.webSocket(ChatRouter.room(room), id: "chat.\(room)", options: options)
        self.socket = socket

        tasks.append(Task { [weak self] in                  // subscribe before connecting
            do {
                for try await event in socket.messages(decoding: ChatEvent.self) { self?.messages.append(event) }
            } catch {
                self?.status = "Connection lost"
            }
        })
        tasks.append(Task { [weak self] in
            for await state in socket.states() {
                switch state {
                case .connecting: self?.status = "Connecting…"
                case .open: self?.status = "Online"
                case .reconnecting(let attempt): self?.status = "Reconnecting (\(attempt))…"
                case .closed(_, let reason): self?.status = reason ?? "Disconnected"
                case .idle: break
                }
            }
        })
        socket.connect()
    }

    func send(_ text: String) async throws {
        // Queued while reconnecting, delivered in order once open
        try await socket?.send(json: ChatEvent(user: Session.userName, text: text, sentAt: Date()))
    }

    func leave() {
        socket?.close()                                     // final: streams finish, registry entry removed
        tasks.forEach { $0.cancel() }
    }
}
```

### 8. Request signing and tracing interceptor

```swift
import CryptoKit
import NetX

struct SigningInterceptor: RequestInterceptor {
    let secret: SymmetricKey

    func adapt(_ request: URLRequest, for router: APIConfiguration) async throws -> URLRequest {
        var request = request
        let timestamp = "\(Int(Date().timeIntervalSince1970))"
        let payload = [request.httpMethod ?? "GET", request.url?.path ?? "", timestamp].joined(separator: "\n")
        let signature = HMAC<SHA256>.authenticationCode(for: Data(payload.utf8), using: secret)
        request.setValue(timestamp, forHTTPHeaderField: "X-Timestamp")
        request.setValue(Data(signature).base64EncodedString(), forHTTPHeaderField: "X-Signature")
        request.setValue(UUID().uuidString, forHTTPHeaderField: "X-Request-Id")
        return request
    }

    func didFail(with error: NetXError, for router: APIConfiguration) async {
        Telemetry.record(.requestFailed(status: error.statusCode, retryable: error.isRetryable))
    }
}

var configurator = RequestClientConfigurator(urlSession: .shared)
configurator.interceptors = [SigningInterceptor(secret: key)]
configurator.redactedHeaderFields.insert("x-signature")              // keep it out of the logs
```

`adapt` runs again on the replay after a token refresh, so time-sensitive signatures stay valid.
`X-Request-Id` is not part of the cache key by default, so deduplication and caching keep working.

### 9. Multi-environment / multi-tenant clients

```swift
enum AppEnvironment: String, CaseIterable {
    case production, staging

    var apiBaseURL: String {
        switch self {
        case .production: return "https://api.example.com/v1/"
        case .staging: return "https://staging-api.example.com/v1/"
        }
    }
}

/// One client per tenant: separate cache, deduplication, refresh coordination, metrics and streams.
final class TenantClients: @unchecked Sendable {        // `clients` is guarded by `lock`
    static let shared = TenantClients()
    private let lock = NSLock()
    private var clients: [String: URLRequestClient] = [:]

    func client(for tenant: String) -> URLRequestClient {
        lock.lock(); defer { lock.unlock() }
        if let existing = clients[tenant] { return existing }
        let configurator = RequestClientConfigurator(urlSession: URLSession(configuration: .netxDefault(additionalHeaders: ["X-Tenant": tenant])))
            .with { $0.maxConcurrentRequests = 4 }
        let client = URLRequestClient(requestClientConfigurator: configurator)
        clients[tenant] = client
        return client
    }

    func forget(tenant: String) async {
        lock.lock()
        let client = clients.removeValue(forKey: tenant)
        lock.unlock()
        await client?.clearCache()
        client?.closeAllWebSockets()
        client?.closeAllServerSentEventStreams()
    }
}
```

Make `baseURL` read the current environment at call time (as in Recipe 1): routers are values, so switching
environment affects the next request without rebuilding anything.

### 10. Bridging to completion handlers

For UIKit code that is not yet async:

```swift
extension URLRequestProtocol {
    @discardableResult
    func performURLRequest<T: Codable & Sendable>(_ router: APIConfiguration,
                                                  completion: @escaping @MainActor (Result<T, NetXError>) -> Void) -> Task<Void, Never> {
        Task {
            do {
                let value: T = try await performURLRequest(router, cacheId: nil)
                await completion(.success(value))
            } catch {
                await completion(.failure(NetXError.map(error)))
            }
        }
    }
}

let task = API.client.performURLRequest(CatalogRouter.product(id: 42)) { (result: Result<Product, NetXError>) in
    switch result {
    case .success(let product): self.render(product)
    case .failure(let error): self.show(error.errorDescription)
    }
}
// task.cancel() in deinit / viewWillDisappear
```

Or use Combine: `API.client.publisher(for: router).receive(on: DispatchQueue.main).sink(...)`.

### 11. Unit-testing a feature

Fake the protocol for view-model tests:

```swift
struct FakeCatalogService: CatalogService {
    var pages: [Page<Product>] = []
    var error: NetXError?

    func products(after cursor: String?) async throws -> Page<Product> {
        if let error { throw error }
        return pages.first ?? Page(items: [], nextCursor: nil)
    }
    func product(id: Int) async throws -> Product { throw NetXError.networkFailed(reason: .unacceptableStatusCode(statusCode: 404, data: nil)) }
    func create(name: String, price: Decimal) async throws -> Product { fatalError("not needed") }
}

@Test @MainActor func offlineShowsTheRightCopy() async {
    let viewModel = CatalogViewModel(service: FakeCatalogService(error: .networkFailed(reason: .connectionAbsent)))
    viewModel.load()
    await Task.yield()
    #expect(viewModel.message?.contains("offline") == true)
}
```

Or exercise the real client against a `URLProtocol` stub, which also covers your routers (headers, paths, bodies):

```swift
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, body) = Self.handler!(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

func makeTestClient() -> URLRequestClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    let configurator = RequestClientConfigurator(urlSession: URLSession(configuration: configuration), needsLoader: false)
        .with {
            $0.logLevel = .off
            $0.retryPolicy = RetryPolicy(maxRetries: 2, baseDelay: 0, jitter: 0)   // no waiting in tests
        }
    return URLRequestClient(requestClientConfigurator: configurator)
}

@Test func routerSendsTheCursor() async throws {
    StubProtocol.handler = { request in
        #expect(request.url?.query == "cursor=abc")
        return (200, Data(#"{"items": [], "nextCursor": null}"#.utf8))
    }
    let page: Page<Product> = try await makeTestClient().performURLRequest(CatalogRouter.products(cursor: "abc"))
    #expect(page.items.isEmpty)
}
```

NetX's own suite (`Tests/NetXTests/Support`) shows a more complete version of this stub: per-test hosts so suites
run in parallel, scripted response sequences, streaming chunks, simulated transport errors and latency.

---

## FAQ

**Does my app have to use Swift 6 language mode?**
No. NetX is compiled in Swift 6 mode internally; apps in Swift 5 mode consume it without changes. You get `Sendable`
diagnostics only if you enable them.

**Why does the compiler say my router does not conform to `Sendable`?**
`APIConfiguration` inherits `Sendable`. Enums whose associated values are `Sendable` conform automatically; a
`public` enum, a class, or a payload such as `[String: Any]` needs an explicit conformance (or
`@unchecked Sendable` for classes that guard their own state).

**How do I set defaults for all routers instead of repeating twenty properties?**
Add one `extension APIConfiguration { ... }` in your app with the defaults you want (see Quick start). Each router
then overrides only what differs. NetX does not provide those defaults itself to avoid ambiguities with yours.

**What does `cacheId` do?**
It replaces the automatic cache key (method, URL, body, identity headers). Use it to share one entry across routes,
to cache a `POST`, or to invalidate precisely with `responseCache.remove(key)`. It is also forwarded to
`setCachedObject(modelToCache:cacheId:)`.

**My server returns HTML, CSV or binary data. How do I read it?**
Ask for `Data` or `String` (optional variants work too): `let csv: String = try await client.performURLRequest(router)`.
`performRawRequest` gives you status, headers and body together.

**How do I cancel a request?**
Cancel the `Task` that awaits it. Cancellation reaches the `URLSessionTask`, stops retries and releases concurrency
permits; the call throws a `NetXError` with `isCancelled == true`. `cancelAllRequests()` cancels every task of the
session.

**Why was my `POST` not retried after a 503?**
Retrying a non-idempotent request can duplicate side effects, so only `GET`, `HEAD`, `PUT`, `DELETE`, `OPTIONS` are
retried by default. Opt in per router with `RetryPolicy(retriesNonIdempotentMethods: true)` when the backend
supports idempotency keys (add them with an interceptor).

**My API signals an expired session with `403` or a custom body instead of `401`.**
Handle it in an interceptor: `didFail` sees the `NetXError` (status, `responseData`); call your refresh and retry
from there, or map the error for the UI. The built-in single-flight refresh is tied to `401`.

**How does the response cache relate to `URLCache`?**
They are independent. `URLCache` (configure it on your `URLSession`) follows HTTP semantics transparently; the NetX
cache is an app-level policy per request (`cacheFirst`, `networkFirst`, `revalidate`, `cacheOnly`) with your TTLs
and explicit keys. Both can be active at the same time.

**Why are SSE events without `data` ignored?**
The WHATWG EventSource specification dispatches an event only when it carries data; `id` and `retry` fields are
still honoured. Servers use dataless frames and comment lines as keep-alives.

**My SSE feed stops after a while even though the server is fine.**
Load balancers close idle connections. Set `reconnectsOnServerClose: true` in `ServerSentEventsOptions`, and keep
`idleTimeout` above the server's keep-alive interval.

**How do I persist the SSE position across launches?**
Store `event.id` as you consume events and pass it back as `ServerSentEventsOptions(lastEventID:)` (Recipe 6).

**Do WebSocket messages queue while reconnecting?**
Yes, up to `outgoingQueueLimit`, and they are flushed in order before the connection reports `.open`. Frames received
while nobody is subscribed to `messages()` are dropped, so subscribe before `connect()`.

**Why does `webSocket(_:)` return the same object twice?**
Connections are keyed by `id` (or request fingerprint) so that two screens share one socket. Call `close()` to end
it; the next `webSocket(_:)` creates a new one. The options of the first caller win.

**How do I add certificate pinning or mTLS?**
Create your own `URLSession` with a `URLSessionDelegate` implementing `urlSession(_:didReceive:completionHandler:)`
and pass it to `RequestClientConfigurator`. NetX never replaces your session (streams use a copy of its
configuration, so pinning done through the configuration's TLS settings applies to them as well; delegate-based
pinning applies to requests).

**The loader never appears.**
Three conditions must hold: `needsLoader == true` in the configurator, the router returns a `loaderLottieConfig`,
and the app has a key window (`UIApplication` is unavailable in app extensions). Supply a `LoaderPresenting` to
replace the Lottie UI.

**What ends up in the logs?**
At `.info`: method, URL without query string, status, duration, cache/dedup flags. At `.debug` (never ship it):
headers with auth values redacted, bodies truncated to `maxBodyLength`, a `curl` reproduction. Routers with
`needsToPrintLogs == false` log failures only. Everything goes to `os.Logger` (subsystem `com.netx`).

**Can I call NetX from any thread or actor?**
Yes. The client is `Sendable` and all shared state lives in actors. Loader presenters are called on the main actor;
decoding runs on the calling task (off the main actor when you call from a background task).

**Does NetX support iOS 13 and 14?**
The code and the tests do. Whether your build can target them depends on your Xcode: Xcode 27 builds for iOS 15 and
later and raises the deployment target automatically.

**How big is NetX and what does it depend on?**
About 6k lines of Swift, one dependency (Lottie, for the optional loader). Networking is plain `URLSession`.

**Is there a migration path from 0.1.x?**
Yes, most code compiles unchanged; see [Migrating from 0.1.x](#migrating-from-01x).

---

## Feature availability by iOS version

NetX adopts newer system APIs at runtime with `#available` while keeping iOS 13 as the deployment target.

| iOS | Feature used by NetX | Fallback |
| --- | --- | --- |
| 13 | `NWPathMonitor` connectivity, Combine publishers, `URLSessionWebSocketTask`, async/await | — |
| 14 | `os.Logger` structured logging with privacy annotations; `UTType` MIME resolution | `os_log`; built-in MIME table |
| 15 | per-task delegate → `URLSessionTaskMetrics`, async `URLSessionWebSocketTask` send/receive, `OSSignposter`, `Date.ISO8601FormatStyle` parsing | completion handlers, duration only, `ISO8601DateFormatter` |
| 16 | `Duration`/`ContinuousClock` back-off sleeps, `OSAllocatedUnfairLock`, `requiresDNSSECValidation` (16.1) | `Task.sleep(nanoseconds:)`, `os_unfair_lock` |
| 17 | `@Observable` models (`NetworkStatusModel`, `NetXMetricsModel`) | `ObservableObject` |
| 18 | `Synchronization.Atomic` counters, `URLRequest.allowsPersistentDNS` | lock-based counters |
| 26 | `Observations` async sequences, typed `NotificationCenter.MainActorMessage`, `NWPath.isUltraConstrained`, `RawSpan` hashing | `AsyncStream`, classic notifications |
| 27 | `ProgressManager` / `ProgressReporter` for downloads | `TransferProgress` events |

---

## Architecture

```
APIConfiguration ─▶ RequestBuilder ─▶ interceptors.adapt ─▶ cache lookup ─▶ offline check
                                                                                │
      ┌─────────────────────────────── attempt loop ─────────────────────────────┤
      │  AsyncSemaphore (limit) ─▶ InFlightRequestRegistry (dedup) ─▶ RequestTransport (URLSession)
      │        ▲                                                             │
      │        └── RetryPolicy back-off ◀── 5xx / 429 / transport error ◀────┤
      │  401 ─▶ TokenRefreshCoordinator (single flight) ─▶ rebuild & replay   │
      └───────────────────────────────────────────────────────────────────────┘
                               │
                success ─▶ ResponseCache.store ─▶ ResponseDecoder ─▶ interceptors.didReceive ─▶ metrics
                failure ─▶ networkFirst fallback? ─▶ NetXError ─▶ interceptors.didFail ─▶ metrics
```

Shared state (registry, refresh coordinator, cache, limiter, loader) is actor-isolated; the hot path (building,
sending, decoding) runs on the caller's task without serialization, so concurrent requests scale with the system.
Long-lived connections (SSE, WebSocket) use a second `URLSession` with its own connection pool and are tracked in
per-client registries (`activeServerSentEventStreams`, `activeWebSockets`).

---

## Enterprise checklist

- **One client per backend / tenant.** Each `URLRequestClient` owns its cache, dedup registry, refresh coordinator and
  metrics, so tenants never share state. Use `URLSession(configuration: .netxDefault())` per client.
- **Secrets never reach logs.** Extend `redactedHeaderFields` with your custom auth headers. Use `.info` in production,
  `.debug` only in internal builds. Decoding failures are reported as failures (metrics and `didFail`), never as successes.
- **Certificate pinning / mTLS**: provide your own `URLSession` with a `URLSessionDelegate` handling
  `urlSession(_:didReceive:completionHandler:)`; NetX uses the session you give it.
- **Rate limits**: combine `maxConcurrentRequests` with the default policy's `Retry-After` support.
- **Idempotency**: `POST`/`PATCH` are never retried automatically. Opt in per router with
  `RetryPolicy(retriesNonIdempotentMethods: true)` only when the backend supports idempotency keys (add them via an
  interceptor).
- **Observability**: ship `client.metrics.snapshot()` to your telemetry, or subscribe to `client.metrics.updates()`.
  Request/response pairs are visible in Console.app under subsystem `com.netx`.
- **Offline-first screens**: `.networkFirst(maxAge:)` + `failsFastWhenOffline` gives instant stale data and a clear
  `connectionAbsent` error when nothing is cached.
- **Multi-user devices**: dedup and cache keys include `Authorization`, so switching accounts never leaks responses.
  Call `clearCache()` on logout.
- **App extensions**: set `needsLoader = false` (the Lottie loader needs `UIApplication`).
- **Background / logout**: `closeAllWebSockets()` and `closeAllServerSentEventStreams()` release every long-lived
  connection; `cancelAllRequests()` aborts in-flight calls.

---

## Thread-safety guarantees

- `URLRequestClient`, `RequestClientConfigurator`, `NetXError`, `NetXResponse`, `NetworkStatus`, `RetryPolicy` and all
  models are `Sendable`.
- You may call any API from any task or thread concurrently.
- Routers must be `Sendable` (enums with `Sendable` payloads are, automatically).
- Loader presenters are invoked on the main actor; interceptors run on the caller's task.

---

## Migrating from 0.1.x

Most code compiles unchanged. Breaking changes:

| 0.1.x | 1.0 |
| --- | --- |
| `ErrorHandler` | `NetXError` (`ErrorHandler` kept as a type alias). New reasons were added; exhaustive `switch`es need a `default`. |
| `connectToSSE` returned `EVEvent` (EventSource) | returns `ServerSentEvent` (same fields: `id`, `event`, `data`, `other`, `time`). Prefer `streamServerSentEvents`. |
| `Reachability` class | `NetworkMonitor` / `client.isNetworkReachable` (unchanged). |
| `URLRequestProtocol` conformers | must be `Sendable` (`final class … : URLRequestProtocol, @unchecked Sendable` if needed). |
| `APIConfiguration` conformers | must be `Sendable` (automatic for enums with `Sendable` payloads). |
| `needAuth` / `authToken` | now actually set the `Authorization` header (`Bearer <token>` by default). Remove manual headers or keep them: explicit headers win. |
| `HttpMethod` | gains `.options`. |
| `NSError` domain `com.pirelli.error` | `com.netx.error`. |
| `cacheId` | now a real cache key (see [Caching](#caching)); `setCachedObject` is still called. |
| Dependencies | `EventSource` and `Cache` removed; Lottie ≥ 4.6. |

---

## Running the test suite

The suite is written with [Swift Testing](https://developer.apple.com/documentation/testing): parameterized tests,
tags, custom `TestScoping` traits (`.offline`, `.constrainedCellular`), `confirmation`, typed `#expect(throws:)`
and an in-process mock server that gives every test its own host, so suites run fully in parallel.

```bash
# per-test time limits make a hang visible in two minutes instead of stalling the run
xcodebuild test -scheme NetX -destination 'platform=iOS Simulator,name=iPhone 17,OS=27.0' \
  -test-timeouts-enabled YES -maximum-test-execution-time-allowance 120

# include the tests that hit public servers (WebSocket echo)
NETX_NETWORK_TESTS=1 xcodebuild test -scheme NetX -destination 'platform=iOS Simulator,name=iPhone 17,OS=27.0'
```

The package depends on UIKit (loader), so `swift test` on macOS is not supported; use a simulator destination.

---

## License

NetX is released under the MIT license. See [LICENSE](LICENSE).
