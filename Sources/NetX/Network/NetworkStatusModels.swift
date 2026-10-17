//
//  NetworkStatusModels.swift
//  NetX
//

import Foundation
#if canImport(Combine)
import Combine
#endif
#if canImport(Observation)
import Observation
#endif

#if canImport(Combine)
/// `ObservableObject` wrapper around a ``NetworkStatusProviding`` for SwiftUI on iOS 13-16.
@MainActor
public final class NetworkStatusObserver: ObservableObject {
    @Published public private(set) var status: NetworkStatus
    private var task: Task<Void, Never>?

    public init(provider: any NetworkStatusProviding = NetworkMonitor.shared) {
        status = provider.currentStatus
        task = Task { [weak self] in
            for await status in provider.statusUpdates() {
                guard let self else { return }
                self.status = status
            }
        }
    }

    deinit {
        task?.cancel()
    }
}
#endif

#if canImport(Observation)
/// `@Observable` connectivity model (iOS 17+). SwiftUI views reading ``status`` re-render automatically;
/// on iOS 26+ ``statusChanges`` exposes the same changes as an `Observations` async sequence.
@available(iOS 17, *)
@Observable
@MainActor
public final class NetworkStatusModel {
    public private(set) var status: NetworkStatus
    @ObservationIgnored private var task: Task<Void, Never>?

    public init(provider: any NetworkStatusProviding = NetworkMonitor.shared) {
        status = provider.currentStatus
        task = Task { [weak self] in
            for await status in provider.statusUpdates() {
                guard let self else { return }
                self.status = status
            }
        }
    }

    deinit {
        task?.cancel()
    }

    @available(iOS 26, *)
    public var statusChanges: Observations<NetworkStatus, Never> {
        Observations { self.status }
    }
}
#endif
