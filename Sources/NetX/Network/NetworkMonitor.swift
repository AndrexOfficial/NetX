//
//  NetworkMonitor.swift
//  NetX
//
//  Created by Mapelli, Andrea Maria on 28/09/22.
//

import Foundation
import Network
#if canImport(Combine)
import Combine
#endif

/// Connectivity monitor built on `NWPathMonitor` (Network framework).
///
/// Compared to the SystemConfiguration based reachability it replaces, `NWPathMonitor` reports the interface
/// type, Low Data Mode (`isConstrained`), expensive paths and never needs polling. Updates are delivered through:
/// - ``statusUpdates()`` (`AsyncStream`)
/// - ``statusPublisher`` (Combine, iOS 13+)
/// - `Notification.Name.netxNetworkStatusDidChange`
/// - ``NetworkStatusDidChangeMessage`` typed notifications on iOS 26+
public final class NetworkMonitor: NetworkStatusProviding, @unchecked Sendable {

    public static let shared = NetworkMonitor()

    public static let statusUserInfoKey = "status"

    private struct State {
        var status: NetworkStatus = .assumedReachable
        var observers: [UUID: AsyncStream<NetworkStatus>.Continuation] = [:]
        var isRunning = false
        /// `NWPathMonitor` cannot be restarted once cancelled; a fresh default monitor replaces it on the next `start()`.
        var monitorWasCancelled = false
    }

    private let monitor: Locked<NWPathMonitor>
    private let queue = DispatchQueue(label: "com.netx.networkmonitor", qos: .utility)
    private let state = Locked(State())
    private let notificationCenter: NotificationCenter

    public init(monitor: NWPathMonitor = NWPathMonitor(), notificationCenter: NotificationCenter = .default, autostart: Bool = true) {
        self.monitor = Locked(monitor)
        self.notificationCenter = notificationCenter
        if autostart { start() }
    }

    deinit {
        monitor.value.cancel()
    }

    public var currentStatus: NetworkStatus { state.value.status }

    /// Starts observing. After ``stop()`` a new default `NWPathMonitor` is created, because a cancelled monitor
    /// never reports again.
    public func start() {
        let needsFreshMonitor: Bool? = state.withLock { state in
            guard !state.isRunning else { return nil }
            state.isRunning = true
            defer { state.monitorWasCancelled = false }
            return state.monitorWasCancelled
        }
        guard let needsFreshMonitor else { return }

        let pathMonitor: NWPathMonitor = monitor.withLock { current in
            if needsFreshMonitor {
                current = NWPathMonitor()
            }
            return current
        }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            self?.handle(NetworkStatus(path: path))
        }
        pathMonitor.start(queue: queue)
    }

    public func stop() {
        let wasRunning: Bool = state.withLock { state in
            defer {
                state.isRunning = false
                state.monitorWasCancelled = true
            }
            return state.isRunning
        }
        guard wasRunning else { return }
        monitor.value.cancel()
    }

    public func statusUpdates() -> AsyncStream<NetworkStatus> {
        let id = UUID()
        return AsyncStream { continuation in
            // Registering and yielding the current value under the same lock keeps the stream strictly ordered.
            state.withLock { state in
                state.observers[id] = continuation
                continuation.yield(state.status)
            }
            continuation.onTermination = { [state] _ in
                state.withLock { _ = $0.observers.removeValue(forKey: id) }
            }
        }
    }

    #if canImport(Combine)
    /// Combine publisher of connectivity changes (iOS 13+). Emits on the main thread.
    public var statusPublisher: AnyPublisher<NetworkStatus, Never> {
        notificationCenter.publisher(for: .netxNetworkStatusDidChange, object: self)
            .compactMap { $0.userInfo?[NetworkMonitor.statusUserInfoKey] as? NetworkStatus }
            .prepend(currentStatus)
            .eraseToAnyPublisher()
    }
    #endif

    /// Test hook: simulates a path update.
    func simulate(_ status: NetworkStatus) {
        handle(status)
    }

    private func handle(_ status: NetworkStatus) {
        let observers: [AsyncStream<NetworkStatus>.Continuation]? = state.withLock { state in
            guard state.status != status else { return nil }
            state.status = status
            return Array(state.observers.values)
        }
        guard let observers else { return }
        observers.forEach { $0.yield(status) }

        // The main queue is FIFO, so notifications are delivered in the order the path changed
        // (unstructured tasks would not guarantee that).
        let center = notificationCenter
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            center.post(name: .netxNetworkStatusDidChange, object: self, userInfo: [NetworkMonitor.statusUserInfoKey: status])
        }
    }
}

/// iOS 26+ typed notification (`NotificationCenter.MainActorMessage`) delivered on the main actor:
/// ```swift
/// let token = NotificationCenter.default.addObserver(of: NetworkMonitor.shared, for: NetworkStatusDidChangeMessage.self) { message in
///     banner.isHidden = message.status.isReachable
/// }
/// ```
@available(iOS 26, *)
public struct NetworkStatusDidChangeMessage: NotificationCenter.MainActorMessage {
    public typealias Subject = NetworkMonitor

    public let status: NetworkStatus

    public static var name: Notification.Name { .netxNetworkStatusDidChange }

    public static func makeMessage(_ notification: Notification) -> NetworkStatusDidChangeMessage? {
        guard let status = notification.userInfo?[NetworkMonitor.statusUserInfoKey] as? NetworkStatus else { return nil }
        return NetworkStatusDidChangeMessage(status: status)
    }

    public static func makeNotification(_ message: NetworkStatusDidChangeMessage) -> Notification {
        Notification(name: name, object: nil, userInfo: [NetworkMonitor.statusUserInfoKey: message.status])
    }
}
