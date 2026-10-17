//
//  TransportMetrics.swift
//  NetX
//

import Foundation

/// Timings reported by `URLSessionTaskMetrics`, collected on iOS 15+ through the per-task delegate
/// of `URLSession.data(for:delegate:)`.
public struct TransportMetrics: Sendable, Hashable {

    /// One network transaction (redirects produce several).
    public struct Transaction: Sendable, Hashable {
        public let url: URL?
        public let statusCode: Int?
        /// `http/1.1`, `h2`, `h3`...
        public let networkProtocolName: String?
        public let isReusedConnection: Bool
        public let isCellular: Bool
        public let isExpensive: Bool
        public let isConstrained: Bool
        public let requestBodyBytesSent: Int64
        public let responseBodyBytesReceived: Int64
        public let domainLookupDuration: TimeInterval?
        public let connectDuration: TimeInterval?
        public let secureConnectionDuration: TimeInterval?
        /// From the first byte of the request to the first byte of the response.
        public let timeToFirstByte: TimeInterval?
        public let responseDuration: TimeInterval?
        public let totalDuration: TimeInterval?
    }

    public let taskDuration: TimeInterval
    public let redirectCount: Int
    public let transactions: [Transaction]

    public init(taskDuration: TimeInterval, redirectCount: Int, transactions: [Transaction]) {
        self.taskDuration = taskDuration
        self.redirectCount = redirectCount
        self.transactions = transactions
    }

    public init(_ metrics: URLSessionTaskMetrics) {
        taskDuration = metrics.taskInterval.duration
        redirectCount = metrics.redirectCount
        transactions = metrics.transactionMetrics.map { tx in
            func interval(_ start: Date?, _ end: Date?) -> TimeInterval? {
                guard let start, let end else { return nil }
                return end.timeIntervalSince(start)
            }
            return Transaction(
                url: tx.request.url,
                statusCode: (tx.response as? HTTPURLResponse)?.statusCode,
                networkProtocolName: tx.networkProtocolName,
                isReusedConnection: tx.isReusedConnection,
                isCellular: tx.isCellular,
                isExpensive: tx.isExpensive,
                isConstrained: tx.isConstrained,
                requestBodyBytesSent: tx.countOfRequestBodyBytesSent,
                responseBodyBytesReceived: tx.countOfResponseBodyBytesReceived,
                domainLookupDuration: interval(tx.domainLookupStartDate, tx.domainLookupEndDate),
                connectDuration: interval(tx.connectStartDate, tx.connectEndDate),
                secureConnectionDuration: interval(tx.secureConnectionStartDate, tx.secureConnectionEndDate),
                timeToFirstByte: interval(tx.requestStartDate, tx.responseStartDate),
                responseDuration: interval(tx.responseStartDate, tx.responseEndDate),
                totalDuration: interval(tx.fetchStartDate, tx.responseEndDate)
            )
        }
    }

    /// The last transaction, i.e. the one that produced the final response.
    public var finalTransaction: Transaction? { transactions.last }

    /// Multi-line, human readable summary.
    public var summary: String {
        var lines = ["Transport metrics: total \(String(format: "%.3fs", taskDuration)), redirects \(redirectCount)"]
        for (index, tx) in transactions.enumerated() {
            func fmt(_ value: TimeInterval?) -> String { value.map { String(format: "%.0fms", $0 * 1000) } ?? "-" }
            lines.append("  #\(index + 1) \(tx.networkProtocolName ?? "?") reused=\(tx.isReusedConnection) cellular=\(tx.isCellular) dns=\(fmt(tx.domainLookupDuration)) connect=\(fmt(tx.connectDuration)) tls=\(fmt(tx.secureConnectionDuration)) ttfb=\(fmt(tx.timeToFirstByte)) response=\(fmt(tx.responseDuration)) bytes=\(tx.responseBodyBytesReceived)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Per-task `URLSessionTaskDelegate` that captures `URLSessionTaskMetrics`.
final class TaskMetricsCollector: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let storage = Locked<TransportMetrics?>(nil)

    var metrics: TransportMetrics? { storage.value }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        storage.value = TransportMetrics(metrics)
    }
}
