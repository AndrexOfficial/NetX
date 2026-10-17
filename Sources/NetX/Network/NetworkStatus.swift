//
//  NetworkStatus.swift
//  NetX
//

import Foundation
import Network

/// Snapshot of the device connectivity.
public struct NetworkStatus: Sendable, Hashable {
    public enum Interface: String, Sendable, Hashable {
        case wifi, cellular, wiredEthernet, loopback, other, none
    }

    public let isReachable: Bool
    public let interface: Interface
    /// Cellular or personal hotspot.
    public let isExpensive: Bool
    /// Low Data Mode.
    public let isConstrained: Bool
    /// iOS 26+: the path is severely limited (e.g. satellite). Always `false` before iOS 26.
    public let isUltraConstrained: Bool

    public init(isReachable: Bool, interface: Interface, isExpensive: Bool = false, isConstrained: Bool = false, isUltraConstrained: Bool = false) {
        self.isReachable = isReachable
        self.interface = interface
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
        self.isUltraConstrained = isUltraConstrained
    }

    /// Reachable through an unknown interface; used before the first path update arrives.
    public static let assumedReachable = NetworkStatus(isReachable: true, interface: .other)
    public static let offline = NetworkStatus(isReachable: false, interface: .none)

    init(path: NWPath) {
        isReachable = path.status == .satisfied
        if path.usesInterfaceType(.wifi) {
            interface = .wifi
        } else if path.usesInterfaceType(.cellular) {
            interface = .cellular
        } else if path.usesInterfaceType(.wiredEthernet) {
            interface = .wiredEthernet
        } else if path.usesInterfaceType(.loopback) {
            interface = .loopback
        } else {
            interface = isReachable ? .other : .none
        }
        isExpensive = path.isExpensive
        isConstrained = path.isConstrained
        if #available(iOS 26, *) {
            isUltraConstrained = path.isUltraConstrained
        } else {
            isUltraConstrained = false
        }
    }
}

/// Source of connectivity information consumed by ``URLRequestClient``. Inject a custom implementation in tests.
public protocol NetworkStatusProviding: Sendable {
    var currentStatus: NetworkStatus { get }
    /// Every status change, starting with the current value.
    func statusUpdates() -> AsyncStream<NetworkStatus>
}

public extension NetworkStatusProviding {
    var isReachable: Bool { currentStatus.isReachable }

    /// Suspends until the network becomes reachable. Throws ``NetXError/NetworkFailureReason/timeout`` when `timeout`
    /// elapses first, and `CancellationError` when the calling task is cancelled.
    func waitUntilReachable(timeout: TimeInterval? = nil) async throws {
        if currentStatus.isReachable { return }

        let waiter = Task<Bool, any Error> {
            for await status in statusUpdates() where status.isReachable { return true }
            return false
        }
        let timer: Task<Void, Never>? = timeout.map { seconds in
            Task {
                try? await SystemRetrySleeper().sleep(seconds: seconds)
                waiter.cancel()
            }
        }
        defer { timer?.cancel() }

        let becameReachable: Bool
        do {
            becameReachable = try await withTaskCancellationHandler {
                try await waiter.cancellableValue()
            } onCancel: {
                waiter.cancel()
            }
        } catch {
            waiter.cancel()
            throw error
        }
        try Task.checkCancellation()
        if !becameReachable, !currentStatus.isReachable {
            throw NetXError.networkFailed(reason: .timeout)
        }
    }
}

public extension Notification.Name {
    /// Posted (on the main thread) by ``NetworkMonitor`` whenever connectivity changes.
    /// `userInfo[NetworkMonitor.statusUserInfoKey]` holds the new ``NetworkStatus``.
    static let netxNetworkStatusDidChange = Notification.Name("com.netx.networkStatusDidChange")
}
