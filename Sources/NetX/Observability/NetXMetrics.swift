//
//  NetXMetrics.swift
//  NetX
//

import Foundation
#if canImport(Combine)
import Combine
#endif
#if canImport(Observation)
import Observation
#endif

/// Outcome and timings of a single request handled by ``URLRequestClient``.
public struct RequestMetrics: Sendable, Identifiable, Hashable {
    public enum Outcome: Sendable, Hashable {
        case success(statusCode: Int)
        case failure(statusCode: Int?, description: String)
        case cancelled
    }

    public let id: UUID
    public let startedAt: Date
    public let method: String
    public let url: URL?
    public let duration: TimeInterval
    public let outcome: Outcome
    public let retryCount: Int
    public let servedFromCache: Bool
    public let deduplicated: Bool
    public let responseBytes: Int
    public let transport: TransportMetrics?

    public init(id: UUID = UUID(), startedAt: Date, method: String, url: URL?, duration: TimeInterval, outcome: Outcome,
                retryCount: Int, servedFromCache: Bool, deduplicated: Bool, responseBytes: Int, transport: TransportMetrics?) {
        self.id = id
        self.startedAt = startedAt
        self.method = method
        self.url = url
        self.duration = duration
        self.outcome = outcome
        self.retryCount = retryCount
        self.servedFromCache = servedFromCache
        self.deduplicated = deduplicated
        self.responseBytes = responseBytes
        self.transport = transport
    }

    public var isSuccess: Bool {
        if case .success = outcome { return true }
        return false
    }
}

/// Aggregated view of the metrics recorded so far.
public struct NetXMetricsSnapshot: Sendable, Hashable {
    public var totalRequests: Int = 0
    public var succeeded: Int = 0
    public var failed: Int = 0
    public var cancelled: Int = 0
    public var cacheHits: Int = 0
    public var deduplicated: Int = 0
    public var retries: Int = 0
    public var bytesReceived: Int = 0
    public var averageDuration: TimeInterval = 0
    public var p95Duration: TimeInterval = 0
    /// Most recent requests, newest last.
    public var recent: [RequestMetrics] = []

    public init() {}

    public var successRate: Double {
        totalRequests == 0 ? 0 : Double(succeeded) / Double(totalRequests)
    }
}

/// Thread-safe metrics recorder. Counters are atomic on iOS 18+ (`Synchronization.Atomic`) and lock based earlier.
public final class NetXMetricsStore: Sendable {
    private struct State {
        var recent: [RequestMetrics] = []
        var durations: [TimeInterval] = []
        var totalDuration: TimeInterval = 0
        var observers: [UUID: AsyncStream<NetXMetricsSnapshot>.Continuation] = [:]
    }

    private let capacity: Int
    private let state: Locked<State>
    private let total = NetXCounter()
    private let succeeded = NetXCounter()
    private let failed = NetXCounter()
    private let cancelled = NetXCounter()
    private let cacheHits = NetXCounter()
    private let deduplicated = NetXCounter()
    private let retries = NetXCounter()
    private let bytes = NetXCounter()

    public init(capacity: Int = 200) {
        self.capacity = max(1, capacity)
        self.state = Locked(State())
    }

    public func record(_ metrics: RequestMetrics) {
        // Counters are atomic (lock-free readers) but are bumped inside the state lock so that a snapshot never
        // observes totals that disagree with the recent-requests list.
        let (observers, snapshot): ([AsyncStream<NetXMetricsSnapshot>.Continuation], NetXMetricsSnapshot?) = state.withLock { state in
            total.increment()
            switch metrics.outcome {
            case .success: succeeded.increment()
            case .failure: failed.increment()
            case .cancelled: cancelled.increment()
            }
            if metrics.servedFromCache { cacheHits.increment() }
            if metrics.deduplicated { deduplicated.increment() }
            retries.increment(by: metrics.retryCount)
            bytes.increment(by: metrics.responseBytes)

            state.recent.append(metrics)
            if state.recent.count > capacity { state.recent.removeFirst(state.recent.count - capacity) }
            state.durations.append(metrics.duration)
            if state.durations.count > 1_000 { state.durations.removeFirst(state.durations.count - 1_000) }
            state.totalDuration += metrics.duration

            let observers = Array(state.observers.values)
            return (observers, observers.isEmpty ? nil : makeSnapshot(state))
        }
        if let snapshot {
            observers.forEach { $0.yield(snapshot) }
        }
    }

    public func snapshot() -> NetXMetricsSnapshot {
        state.withLock { makeSnapshot($0) }
    }

    /// Must be called with the state lock held.
    private func makeSnapshot(_ state: State) -> NetXMetricsSnapshot {
        var snapshot = NetXMetricsSnapshot()
        snapshot.totalRequests = total.value
        snapshot.succeeded = succeeded.value
        snapshot.failed = failed.value
        snapshot.cancelled = cancelled.value
        snapshot.cacheHits = cacheHits.value
        snapshot.deduplicated = deduplicated.value
        snapshot.retries = retries.value
        snapshot.bytesReceived = bytes.value
        snapshot.recent = state.recent
        if snapshot.totalRequests > 0 {
            snapshot.averageDuration = state.totalDuration / TimeInterval(snapshot.totalRequests)
        }
        if !state.durations.isEmpty {
            let sorted = state.durations.sorted()
            let index = min(sorted.count - 1, Int((Double(sorted.count) * 0.95).rounded(.up)) - 1)
            snapshot.p95Duration = sorted[max(0, index)]
        }
        return snapshot
    }

    /// Emits a new snapshot every time a request completes, starting with the current one.
    public func updates() -> AsyncStream<NetXMetricsSnapshot> {
        let id = UUID()
        return AsyncStream { continuation in
            state.withLock { state in
                state.observers[id] = continuation
                continuation.yield(makeSnapshot(state))
            }
            continuation.onTermination = { [state] _ in
                state.withLock { _ = $0.observers.removeValue(forKey: id) }
            }
        }
    }

    public func reset() {
        state.withLock { state in
            [total, succeeded, failed, cancelled, cacheHits, deduplicated, retries, bytes].forEach { $0.reset() }
            state.recent.removeAll()
            state.durations.removeAll()
            state.totalDuration = 0
        }
    }
}

#if canImport(Combine)
/// `ObservableObject` mirror of a ``NetXMetricsStore`` for SwiftUI on iOS 13-16.
@MainActor
public final class NetXMetricsObserver: ObservableObject {
    @Published public private(set) var snapshot: NetXMetricsSnapshot
    private var task: Task<Void, Never>?

    public init(store: NetXMetricsStore) {
        snapshot = store.snapshot()
        task = Task { [weak self] in
            for await snapshot in store.updates() {
                guard let self else { return }
                self.snapshot = snapshot
            }
        }
    }

    deinit {
        task?.cancel()
    }
}
#endif

#if canImport(Observation)
/// `@Observable` mirror of a ``NetXMetricsStore`` (iOS 17+). On iOS 26+ ``snapshots`` exposes the changes as an
/// `Observations` async sequence.
@available(iOS 17, *)
@Observable
@MainActor
public final class NetXMetricsModel {
    public private(set) var snapshot: NetXMetricsSnapshot
    @ObservationIgnored private var task: Task<Void, Never>?

    public init(store: NetXMetricsStore) {
        snapshot = store.snapshot()
        task = Task { [weak self] in
            for await snapshot in store.updates() {
                guard let self else { return }
                self.snapshot = snapshot
            }
        }
    }

    deinit {
        task?.cancel()
    }

    @available(iOS 26, *)
    public var snapshots: Observations<NetXMetricsSnapshot, Never> {
        Observations { self.snapshot }
    }
}
#endif
