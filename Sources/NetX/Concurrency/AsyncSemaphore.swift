//
//  AsyncSemaphore.swift
//  NetX
//

import Foundation

/// Counting semaphore for Swift concurrency; caps how many requests run at the same time.
/// Waiters resume in FIFO order and respect task cancellation.
actor AsyncSemaphore {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let limit: Int
    private var available: Int
    private var waiters: [Waiter] = []
    private var cancelledBeforeRegistration: Set<UUID> = []

    init(limit: Int) {
        precondition(limit > 0, "AsyncSemaphore needs a positive limit")
        self.limit = limit
        self.available = limit
    }

    var inUse: Int { limit - available }
    var waiting: Int { waiters.count }

    func acquire() async throws {
        if available > 0 {
            available -= 1
            return
        }
        let id = UUID()
        defer { cancelledBeforeRegistration.remove(id) }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if cancelledBeforeRegistration.remove(id) != nil || Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiters.append(Waiter(id: id, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    func release() {
        if waiters.isEmpty {
            available = min(limit, available + 1)
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }

    private func cancel(_ id: UUID) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            waiters.remove(at: index).continuation.resume(throwing: CancellationError())
        } else {
            cancelledBeforeRegistration.insert(id)
        }
    }
}
