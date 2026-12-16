import Foundation
import Darwin

// MARK: - MIDI Clock in: PedalJam plays to another app's beat (PedalBeat's "PedalBeat Clock")
//
// CoreMIDI's receive thread pushes the clock's realtime messages with their timestamps into `MIDIClockQueue`; the
// audio thread takes them at the start of each render (`JamEngine.render`) and hands them to `MIDIClockFollower`,
// which knows the tempo (from the ticks' timestamps), whether the clock runs (Start / Continue / Stop) and where in
// the song it is (Song Position, ticks since Start), so the engine can say which beat is due at any host time.

/// Realtime MIDI messages with their host times, from CoreMIDI's receive thread to the audio thread (single producer,
/// single consumer, lock-free; full: the newest is dropped).
public final class MIDIClockQueue: @unchecked Sendable {
    private let capacity = 512
    private let times: UnsafeMutablePointer<UInt64>
    /// status | data 1 << 8 | data 2 << 16
    private let messages: UnsafeMutablePointer<UInt32>
    private let head = Atomic<Int>(0)
    private let tail = Atomic<Int>(0)

    public init() {
        times = .allocate(capacity: capacity); times.initialize(repeating: 0, count: capacity)
        messages = .allocate(capacity: capacity); messages.initialize(repeating: 0, count: capacity)
    }
    deinit { times.deallocate(); messages.deallocate() }

    /// CoreMIDI's receive thread. `hostTime` 0: now.
    public func push(status: UInt8, data1: UInt8 = 0, data2: UInt8 = 0, hostTime: UInt64) {
        let h = head.load(ordering: .relaxed)
        let next = (h + 1) % capacity
        guard next != tail.load(ordering: .acquiring) else { return }
        times[h] = hostTime == 0 ? mach_absolute_time() : hostTime
        messages[h] = UInt32(status) | UInt32(data1) << 8 | UInt32(data2) << 16
        head.store(next, ordering: .releasing)
    }

    /// Audio thread.
    func pop() -> (status: UInt8, data1: UInt8, data2: UInt8, hostTime: UInt64)? {
        let t = tail.load(ordering: .relaxed)
        guard t != head.load(ordering: .acquiring) else { return nil }
        let m = messages[t], time = times[t]
        tail.store((t + 1) % capacity, ordering: .releasing)
        return (UInt8(m & 0xFF), UInt8((m >> 8) & 0xFF), UInt8((m >> 16) & 0xFF), time)
    }
}

/// Follows a MIDI Clock (24 ticks per quarter note): its tempo, whether it runs, and its position. Audio thread only;
/// times in seconds (host time). Allocates nothing after `init`.
struct MIDIClockFollower {
    /// The clock runs (after Start or Continue, until Stop).
    private(set) var running = false
    /// The tempo the ticks give (nil: not enough ticks yet).
    private(set) var bpm: Double?

    /// The position (ticks since the song's start) of the next tick while running.
    private var nextTick = 0
    /// A known point: this tick position was at this time (the last tick, or Start / Continue).
    private var anchorTick: Double = 0
    private var anchorTime: Double = 0
    /// Start / Continue seen, its first tick not yet: (the time, the position it starts from).
    private var pendingStart: (time: Double, tick: Int)?
    private var lastTickTime: Double = -1
    /// The last ticks' times (a ring), for the tempo.
    private var history: ContiguousArray<Double>
    private var historyCount = 0
    private var historyNext = 0

    /// Ticks the tempo is measured over: one beat.
    private static let window = 25
    /// Without a tick for this long the clock is gone (its tempo forgotten, its Start no longer believed).
    static let timeout = 0.6

    init() { history = ContiguousArray(repeating: 0, count: Self.window) }

    /// A clock is there: ticks arrived lately (or a Start that its first tick will follow).
    func isAlive(at time: Double) -> Bool {
        if let p = pendingStart, time - p.time < Self.timeout { return true }
        return lastTickTime >= 0 && time - lastTickTime < Self.timeout
    }

    /// The clock's position in beats at `time` (running or not; nothing known yet: nil).
    func beat(at time: Double) -> Double? {
        guard lastTickTime >= 0 || pendingStart != nil else { return nil }
        let rate = (bpm ?? 120) / 60 * 24     // ticks per second
        return (anchorTick + (time - anchorTime) * rate) / 24
    }

    mutating func handle(status: UInt8, data1: UInt8, data2: UInt8, time: Double) {
        switch status {
        case 0xF8: tick(time)
        case 0xFA:  // Start: from the song's start
            start(at: time, from: 0)
        case 0xFB:  // Continue: from the Song Position (or where it stopped)
            start(at: time, from: nextTick)
        case 0xFC:  // Stop
            running = false
            pendingStart = nil
        case 0xF2:  // Song Position Pointer: sixteenths since the start (only while stopped)
            if !running { nextTick = (Int(data1 & 0x7F) | Int(data2 & 0x7F) << 7) * 6 }
        default: break
        }
    }

    private mutating func start(at time: Double, from tick: Int) {
        // The sender's ticks start anew at Start: the gap to its last idle tick says nothing about the tempo.
        historyCount = 0
        running = true
        nextTick = tick
        pendingStart = (time, tick)
        anchorTick = Double(tick)
        anchorTime = time
    }

    private mutating func tick(_ time: Double) {
        // The tempo, over the last beat's ticks (a pause in the ticks starts it anew).
        if lastTickTime >= 0, time - lastTickTime > Self.timeout { historyCount = 0; bpm = nil }
        history[historyNext] = time
        historyNext = (historyNext + 1) % Self.window
        historyCount = min(historyCount + 1, Self.window)
        lastTickTime = time
        if historyCount >= 7 {
            let span = time - history[(historyNext - historyCount + Self.window) % Self.window]
            if span > 0 {
                let measured = 60 * Double(historyCount - 1) / (24 * span)
                if measured >= 20 && measured <= 400 { bpm = measured }
            }
        }
        guard running else { return }
        if let p = pendingStart {
            // MIDI says the first tick after Start is the start; some senders (PedalBeat) send it a tick later.
            // A tick close to Start is the start itself, a later one the next tick.
            let tickLength = 60 / ((bpm ?? 120) * 24)
            nextTick = time - p.time < tickLength * 0.4 ? p.tick : p.tick + 1
            pendingStart = nil
        }
        anchorTick = Double(nextTick)
        anchorTime = time
        nextTick += 1
    }
}
