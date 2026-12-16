import Foundation

// Copied from PedalBeat (Core/DrumEngine.swift).


/// Single-producer / single-consumer lock-free queue (UI -> audio thread).
final class CommandQueue: @unchecked Sendable {
    private let capacity = 128
    private let buffer: UnsafeMutablePointer<Int>
    private let head = Atomic<Int>(0)   // next write slot
    private let tail = Atomic<Int>(0)   // next read slot
    private let producerLock = NSLock() // serializes multiple UI producers (never taken on audio thread)

    init() {
        buffer = .allocate(capacity: capacity)
        buffer.initialize(repeating: 0, count: capacity)
    }
    deinit { buffer.deallocate() }

    func push(_ value: Int) {
        producerLock.lock(); defer { producerLock.unlock() }
        let h = head.load(ordering: .relaxed)
        let next = (h + 1) % capacity
        guard next != tail.load(ordering: .acquiring) else { return } // full: drop
        buffer[h] = value
        head.store(next, ordering: .releasing)
    }

    /// Audio thread only.
    func pop() -> Int? {
        let t = tail.load(ordering: .relaxed)
        guard t != head.load(ordering: .acquiring) else { return nil }
        let v = buffer[t]
        tail.store((t + 1) % capacity, ordering: .releasing)
        return v
    }
}

/// Float stored in an atomic so UI and audio threads can share it safely.
public final class AtomicFloat: @unchecked Sendable {
    private let storage: Atomic<UInt32>
    public init(_ v: Float) { storage = Atomic(v.bitPattern) }
    public var value: Float {
        get { Float(bitPattern: storage.load(ordering: .relaxed)) }
        set { storage.store(newValue.bitPattern, ordering: .relaxed) }
    }
}

public final class AtomicInt: @unchecked Sendable {
    private let storage: Atomic<Int>
    public init(_ v: Int) { storage = Atomic(v) }
    public var value: Int {
        get { storage.load(ordering: .relaxed) }
        set { storage.store(newValue, ordering: .relaxed) }
    }
}
