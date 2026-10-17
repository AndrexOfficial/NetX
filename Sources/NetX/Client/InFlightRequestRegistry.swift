//
//  InFlightRequestRegistry.swift
//  NetX
//

import Foundation

/// Deduplicates identical requests started while an equal one is still running: followers await the leader's
/// result instead of opening another connection.
///
/// Waiters are reference counted: when the last interested caller is cancelled the shared transfer is cancelled
/// too, so a lone cancelled request still stops its network activity.
actor InFlightRequestRegistry {
    private struct Entry {
        let task: Task<RawResponse, any Error>
        var waiters: Int
    }

    private var entries: [String: Entry] = [:]

    var count: Int { entries.count }

    /// Runs `operation` for `key`, or joins the operation already running for the same key.
    /// Returns the response and whether the call joined an existing transfer.
    func perform(key: String, _ operation: @Sendable @escaping () async throws -> RawResponse) async throws -> (RawResponse, Bool) {
        let task: Task<RawResponse, any Error>
        let shared: Bool

        if var existing = entries[key] {
            existing.waiters += 1
            entries[key] = existing
            task = existing.task
            shared = true
        } else {
            task = Task { try await operation() }
            entries[key] = Entry(task: task, waiters: 1)
            shared = false
        }

        do {
            let response = try await task.cancellableValue()
            release(key: key, task: task)
            return (response, shared)
        } catch {
            release(key: key, task: task)
            throw error
        }
    }

    private func release(key: String, task: Task<RawResponse, any Error>) {
        guard var entry = entries[key], entry.task == task else { return }
        entry.waiters -= 1
        if entry.waiters <= 0 {
            entries[key] = nil
            task.cancel() // no-op when the transfer already completed
        } else {
            entries[key] = entry
        }
    }
}

/// Guarantees a single token refresh at a time: concurrent `401`s await the same refresh instead of
/// triggering several. The refresh keeps running (and stays registered) even if the caller that started it is
/// cancelled, so late arrivals join it instead of starting a second one.
actor TokenRefreshCoordinator {
    private var inFlight: Task<Bool, any Error>?

    var isRefreshing: Bool { inFlight != nil }

    func refresh(_ operation: @Sendable @escaping () async throws -> Bool) async throws -> Bool {
        let task: Task<Bool, any Error>
        if let inFlight {
            task = inFlight
        } else {
            let started = Task { try await operation() }
            inFlight = started
            task = started
            // Clear the slot when the refresh itself completes, regardless of who is still waiting for it.
            Task { [weak self] in
                _ = await started.result
                await self?.clear(started)
            }
        }
        return try await task.cancellableValue()
    }

    private func clear(_ task: Task<Bool, any Error>) {
        if inFlight == task { inFlight = nil }
    }
}
