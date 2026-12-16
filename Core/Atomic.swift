import Foundation

/// A lock-free atomic value for the audio thread and its workers, with the calls of the Synchronization framework's
/// `Atomic` (which needs iOS 18 / macOS 15; PedalBeat runs from iOS 17). Like that one it can't be copied; it holds
/// its 64-bit cell in memory of its own (`PBAtomic.h`), so it may live in a struct, a class or a buffer.
public struct Atomic<Value: AtomicValue>: ~Copyable, @unchecked Sendable {
    private let cell: UnsafeMutablePointer<Int64>

    public init(_ value: Value) {
        cell = .allocate(capacity: 1)
        cell.initialize(to: value.atomicBits)
    }

    deinit { cell.deallocate() }

    public func load(ordering: AtomicLoadOrdering) -> Value {
        switch ordering.kind {
        case .relaxed: Value(atomicBits: pb_atomic_load_relaxed(cell))
        case .acquiring: Value(atomicBits: pb_atomic_load_acquire(cell))
        default: Value(atomicBits: pb_atomic_load_seq_cst(cell))
        }
    }

    public func store(_ value: Value, ordering: AtomicStoreOrdering) {
        switch ordering.kind {
        case .relaxed: pb_atomic_store_relaxed(cell, value.atomicBits)
        case .releasing: pb_atomic_store_release(cell, value.atomicBits)
        default: pb_atomic_store_seq_cst(cell, value.atomicBits)
        }
    }

    public func compareExchange(expected: Value, desired: Value,
                                ordering: AtomicUpdateOrdering) -> (exchanged: Bool, original: Value) {
        var current = expected.atomicBits
        let done = pb_atomic_cas_acq_rel(cell, &current, desired.atomicBits)
        return (done, Value(atomicBits: current))
    }
}

extension Atomic where Value: AtomicInteger {
    /// Adds `operand` (wrapping); returns the old and the new value.
    @discardableResult
    public func wrappingAdd(_ operand: Value, ordering: AtomicUpdateOrdering) -> (oldValue: Value, newValue: Value) {
        let d = operand.atomicBits
        let old: Int64 = switch ordering.kind {
        case .relaxed: pb_atomic_add_relaxed(cell, d)
        case .releasing: pb_atomic_add_release(cell, d)
        default: pb_atomic_add_acq_rel(cell, d)
        }
        return (Value(atomicBits: old), Value(atomicBits: old &+ d))
    }
}

enum AtomicOrderingKind { case relaxed, acquiring, releasing, acquiringAndReleasing, sequentiallyConsistent }

public struct AtomicLoadOrdering: Sendable {
    let kind: AtomicOrderingKind
    public static let relaxed = Self(kind: .relaxed)
    public static let acquiring = Self(kind: .acquiring)
    public static let sequentiallyConsistent = Self(kind: .sequentiallyConsistent)
}

public struct AtomicStoreOrdering: Sendable {
    let kind: AtomicOrderingKind
    public static let relaxed = Self(kind: .relaxed)
    public static let releasing = Self(kind: .releasing)
    public static let sequentiallyConsistent = Self(kind: .sequentiallyConsistent)
}

public struct AtomicUpdateOrdering: Sendable {
    let kind: AtomicOrderingKind
    public static let relaxed = Self(kind: .relaxed)
    public static let acquiring = Self(kind: .acquiring)
    public static let releasing = Self(kind: .releasing)
    public static let acquiringAndReleasing = Self(kind: .acquiringAndReleasing)
    public static let sequentiallyConsistent = Self(kind: .sequentiallyConsistent)
}

/// A value that fits a 64-bit atomic cell.
public protocol AtomicValue {
    var atomicBits: Int64 { get }
    init(atomicBits: Int64)
}
/// Integers: `wrappingAdd`.
public protocol AtomicInteger: AtomicValue {}

extension Int: AtomicInteger {
    public var atomicBits: Int64 { Int64(self) }
    public init(atomicBits: Int64) { self = Int(atomicBits) }
}
extension Int32: AtomicInteger {
    public var atomicBits: Int64 { Int64(self) }
    public init(atomicBits: Int64) { self = Int32(truncatingIfNeeded: atomicBits) }
}
extension UInt32: AtomicInteger {
    public var atomicBits: Int64 { Int64(self) }
    public init(atomicBits: Int64) { self = UInt32(truncatingIfNeeded: atomicBits) }
}
extension UInt8: AtomicInteger {
    public var atomicBits: Int64 { Int64(self) }
    public init(atomicBits: Int64) { self = UInt8(truncatingIfNeeded: atomicBits) }
}
extension Bool: AtomicValue {
    public var atomicBits: Int64 { self ? 1 : 0 }
    public init(atomicBits: Int64) { self = atomicBits != 0 }
}
