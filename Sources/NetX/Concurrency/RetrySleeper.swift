//
//  RetrySleeper.swift
//  NetX
//

import Foundation

/// Abstraction over `Task.sleep`, so retry back-off can be observed (and skipped) in tests.
public protocol RetrySleeping: Sendable {
    /// Suspends the current task. Throws `CancellationError` if the task gets cancelled meanwhile.
    func sleep(seconds: TimeInterval) async throws
}

/// Default sleeper. iOS 16+ uses `Duration` with the `ContinuousClock` and a tolerance that lets the kernel
/// coalesce timers; earlier systems use `Task.sleep(nanoseconds:)`.
public struct SystemRetrySleeper: RetrySleeping {
    public init() {}

    public func sleep(seconds: TimeInterval) async throws {
        guard seconds > 0 else {
            try Task.checkCancellation()
            return
        }
        if #available(iOS 16, *) {
            try await Task.sleep(for: .seconds(seconds), tolerance: .milliseconds(20), clock: .continuous)
        } else {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    }
}

/// Monotonic stopwatch for request timing.
struct Stopwatch: Sendable {
    private let startedAt = DispatchTime.now().uptimeNanoseconds

    init() {}

    var elapsed: TimeInterval {
        TimeInterval(DispatchTime.now().uptimeNanoseconds - startedAt) / 1_000_000_000
    }
}
