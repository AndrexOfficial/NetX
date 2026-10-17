//
//  Task+CancellableValue.swift
//  NetX
//

import Foundation

private enum AwaitState<Success: Sendable> {
    case waiting(CheckedContinuation<Success, any Error>?)
    case finished
    case cancelled
}

extension Task where Failure == any Error, Success: Sendable {

    /// Awaits the task's value, but stops waiting as soon as the *awaiting* task is cancelled, throwing
    /// `CancellationError`. Unlike `value`, this never blocks a cancelled caller until the awaited task completes.
    /// The awaited task itself keeps running; cancel it explicitly if nobody else needs its result.
    func cancellableValue() async throws -> Success {
        let state = Locked<AwaitState<Success>>(.waiting(nil))

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Success, any Error>) in
                let alreadyCancelled: Bool = state.withLock { current in
                    if case .cancelled = current { return true }
                    current = .waiting(continuation)
                    return false
                }
                if alreadyCancelled {
                    continuation.resume(throwing: _Concurrency.CancellationError())
                    return
                }

                Task<Void, Never> {
                    let result = await self.result
                    let pending: CheckedContinuation<Success, any Error>? = state.withLock { current in
                        guard case .waiting(let continuation) = current else { return nil }
                        current = .finished
                        return continuation
                    }
                    pending?.resume(with: result)
                }
            }
        } onCancel: {
            let pending: CheckedContinuation<Success, any Error>? = state.withLock { current in
                guard case .waiting(let continuation) = current else { return nil }
                current = .cancelled
                return continuation
            }
            pending?.resume(throwing: _Concurrency.CancellationError())
        }
    }
}
