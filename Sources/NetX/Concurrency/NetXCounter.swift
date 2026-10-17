//
//  NetXCounter.swift
//  NetX
//

import Foundation
import Synchronization

protocol CounterStorage: Sendable {
    @discardableResult func add(_ delta: Int) -> Int
    var current: Int { get }
    func reset()
}

/// iOS 18+: wait-free counter built on `Synchronization.Atomic`.
@available(iOS 18, *)
final class AtomicCounter: CounterStorage {
    private let value = Atomic<Int>(0)

    @discardableResult
    func add(_ delta: Int) -> Int {
        value.add(delta, ordering: .relaxed).newValue
    }

    var current: Int { value.load(ordering: .relaxed) }

    func reset() { value.store(0, ordering: .relaxed) }
}

/// iOS 13-17: counter protected by a lock.
final class LockedCounter: CounterStorage {
    private let value = Locked(0)

    @discardableResult
    func add(_ delta: Int) -> Int {
        value.withLock { total in
            total += delta
            return total
        }
    }

    var current: Int { value.value }

    func reset() { value.value = 0 }
}

/// Thread-safe monotonic counter. Atomic on iOS 18+, lock based earlier.
struct NetXCounter: Sendable {
    private let storage: any CounterStorage

    init() {
        if #available(iOS 18, *) {
            storage = AtomicCounter()
        } else {
            storage = LockedCounter()
        }
    }

    @discardableResult
    func increment(by delta: Int = 1) -> Int { storage.add(delta) }

    var value: Int { storage.current }

    func reset() { storage.reset() }
}
