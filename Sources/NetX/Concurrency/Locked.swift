//
//  Locked.swift
//  NetX
//

import Foundation
import os

/// Value storage protected by a mutual-exclusion primitive.
protocol LockedStorage<Value>: Sendable {
    associatedtype Value
    func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R
}

/// iOS 16+: `OSAllocatedUnfairLock`, the Swift-native lock designed for use alongside structured concurrency.
@available(iOS 16, *)
final class AllocatedUnfairLockStorage<Value>: LockedStorage, @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Value>

    init(_ initial: Value) {
        lock = OSAllocatedUnfairLock(uncheckedState: initial)
    }

    func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        try lock.withLockUnchecked(body)
    }
}

/// iOS 13-15: `os_unfair_lock` kept in stable heap memory.
final class UnfairLockStorage<Value>: LockedStorage, @unchecked Sendable {
    private let pointer: UnsafeMutablePointer<os_unfair_lock>
    private var current: Value

    init(_ initial: Value) {
        current = initial
        pointer = .allocate(capacity: 1)
        pointer.initialize(to: os_unfair_lock())
    }

    deinit {
        pointer.deinitialize(count: 1)
        pointer.deallocate()
    }

    func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        os_unfair_lock_lock(pointer)
        defer { os_unfair_lock_unlock(pointer) }
        return try body(&current)
    }
}

/// Small `Sendable` box guarding a mutable value with a lock.
final class Locked<Value>: @unchecked Sendable {
    private let storage: any LockedStorage<Value>

    init(_ initial: Value) {
        if #available(iOS 16, *) {
            storage = AllocatedUnfairLockStorage(initial)
        } else {
            storage = UnfairLockStorage(initial)
        }
    }

    func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        try storage.withLock(body)
    }

    var value: Value {
        get { withLock { $0 } }
        set { withLock { $0 = newValue } }
    }
}

/// Wraps a value whose thread-safety is guaranteed by the caller.
struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}
