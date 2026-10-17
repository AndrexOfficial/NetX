//
//  RequestTransport.swift
//  NetX
//

import Foundation

/// Thin layer over `URLSession` choosing the best API available at runtime.
///
/// - iOS 15+: `URLSession.data(for:delegate:)` with a per-task delegate collecting `URLSessionTaskMetrics`.
/// - iOS 13/14: completion-handler tasks bridged with continuations and cooperative cancellation.
/// - Streaming bodies always go through a `URLSessionDataDelegate` (ordered, lossless chunk delivery).
struct RequestTransport: Sendable {
    let session: URLSession
    let collectsMetrics: Bool
    let forcesLegacyPath: Bool

    init(session: URLSession, collectsMetrics: Bool = true, forcesLegacyPath: Bool = false) {
        self.session = session
        self.collectsMetrics = collectsMetrics
        self.forcesLegacyPath = forcesLegacyPath
    }

    // MARK: Data

    func send(_ request: URLRequest) async throws -> RawResponse {
        let data: Data
        let response: URLResponse
        var metrics: TransportMetrics?

        if #available(iOS 15, *), !forcesLegacyPath {
            let collector = collectsMetrics ? TaskMetricsCollector() : nil
            (data, response) = try await session.data(for: request, delegate: collector)
            metrics = collector?.metrics
        } else {
            (data, response) = try await legacyData(for: request)
        }

        guard let http = response as? HTTPURLResponse else {
            throw NetXError.networkFailed(reason: .genericNetworkFailure)
        }
        return RawResponse(data: data, response: http, transportMetrics: metrics)
    }

    private enum LegacyTaskState {
        case idle
        case running(URLSessionTask)
        case cancelled
    }

    /// Completion-handler data task bridged to async/await. Cancelling the surrounding task cancels the transfer.
    func legacyData(for request: URLRequest) async throws -> (Data, URLResponse) {
        let state = Locked(LegacyTaskState.idle)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, URLResponse), any Error>) in
                let task = session.dataTask(with: request) { data, response, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let data, let response {
                        continuation.resume(returning: (data, response))
                    } else {
                        continuation.resume(throwing: URLError(.badServerResponse))
                    }
                }
                let shouldStart: Bool = state.withLock { current in
                    if case .cancelled = current { return false }
                    current = .running(task)
                    return true
                }
                if shouldStart {
                    task.resume()
                } else {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let running: URLSessionTask? = state.withLock { current in
                defer { current = .cancelled }
                if case .running(let task) = current { return task }
                return nil
            }
            running?.cancel()
        }
    }

    // MARK: Streaming

    struct ResponseHead: Sendable {
        let statusCode: Int
        let headers: [String: String]
        let url: URL?
        let mimeType: String?

        init(_ response: HTTPURLResponse) {
            statusCode = response.statusCode
            headers = response.stringHeaders
            url = response.url
            mimeType = response.mimeType
        }
    }

    /// Streams the response body, delivering every chunk exactly as the network produced it.
    ///
    /// This deliberately uses a `URLSessionDataDelegate` on every OS version instead of `URLSession.bytes(for:)`:
    /// the delegate guarantees that chunks received before a connection failure are delivered *before* the error,
    /// which matters for Server-Sent Events (otherwise the last events of a dropped connection would be lost and
    /// `Last-Event-ID` would be stale). Bulk chunks are also cheaper than per-byte async iteration.
    func stream(_ request: URLRequest,
                onResponse: (ResponseHead) throws -> Void,
                onChunk: ([UInt8]) async throws -> Void) async throws {
        let delegate = StreamingDelegate()
        let streamingSession = URLSession(configuration: session.configuration, delegate: delegate, delegateQueue: nil)
        defer { streamingSession.invalidateAndCancel() }
        let task = streamingSession.dataTask(with: request)

        try await withTaskCancellationHandler {
            task.resume()
            for try await event in delegate.events {
                switch event {
                case .response(let head):
                    try onResponse(head)
                case .data(let data):
                    try await onChunk([UInt8](data))
                }
            }
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
    }
}

/// `URLSessionDataDelegate` forwarding the response and body chunks into an `AsyncThrowingStream` (iOS 13/14 streaming).
final class StreamingDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Event: Sendable {
        case response(RequestTransport.ResponseHead)
        case data(Data)
    }

    let events: AsyncThrowingStream<Event, any Error>
    private let continuation: AsyncThrowingStream<Event, any Error>.Continuation

    override init() {
        var captured: AsyncThrowingStream<Event, any Error>.Continuation!
        events = AsyncThrowingStream { captured = $0 }
        continuation = captured
        super.init()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse {
            continuation.yield(.response(RequestTransport.ResponseHead(http)))
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        continuation.yield(.data(data))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error {
            continuation.finish(throwing: error)
        } else {
            continuation.finish()
        }
    }
}
