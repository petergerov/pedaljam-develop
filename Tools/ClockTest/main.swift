import Foundation

// MIDI Clock in: a simulated sender against JamEngine's beat clock.
var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
let ticksPerSec = 1e9 * Double(tb.denom) / Double(tb.numer)
func ht(_ s: Double) -> UInt64 { UInt64(s * ticksPerSec) }

var failures = 0
func check(_ ok: Bool, _ msg: String) { print(ok ? "  ok  " : "  FAIL", msg); if !ok { failures += 1 } }

struct Event { var time: Double; var status: UInt8; var d1: UInt8 = 0; var d2: UInt8 = 0 }

/// A sender: idle ticks from 0 s, Start at `start`, tempo `bpm` (changing to `bpm2` at `changeAt`), Stop at `stop`.
func clock(bpm: Double, start: Double, stop: Double, firstTickAtStart: Bool, bpm2: Double? = nil, changeAt: Double = 1e9,
           jitter: Double = 0, end: Double) -> [Event] {
    var ev: [Event] = []
    var t = 0.0
    var rng = SystemRandomNumberGenerator()
    // idle ticks up to Start
    let tick0 = 60 / (bpm * 24)
    while t < start - 1e-9 { ev.append(Event(time: t, status: 0xF8)); t += tick0 }
    ev.append(Event(time: start, status: 0xF2)); ev.append(Event(time: start, status: 0xFA))
    t = firstTickAtStart ? start : start + tick0
    while t < end {
        if t >= stop { ev.append(Event(time: stop, status: 0xFC)); break }
        let j = jitter > 0 ? Double.random(in: -jitter...jitter, using: &rng) : 0
        ev.append(Event(time: t + j, status: 0xF8))
        let b = (t >= changeAt ? bpm2 ?? bpm : bpm)
        t += 60 / (b * 24)
    }
    return ev.sorted { $0.time < $1.time }
}

/// Renders until `end`; events are delivered `lookahead` seconds before their time (as PedalBeat stamps them ahead).
/// Calls `probe(time, engine)` after each buffer (time: the next buffer's start).
func run(_ events: [Event], end: Double, sync: Bool = true, syncAt: Double = 0, lookahead: Double = 0.01,
         frames: Int = 256, sr: Double = 48000, probe: (Double, JamEngine) -> Void) {
    let e = JamEngine(offline: true)
    e.prepare(sampleRate: sr)
    e.set(.hostSync, 0)
    let inp = [Float](repeating: 0, count: frames)
    var l = [Float](repeating: 0, count: frames), r = l
    var i = 0
    var t = 0.0
    while t < end {
        e.midiClockSync.value = sync && t >= syncAt ? 1 : 0
        while i < events.count && events[i].time - lookahead <= t {
            e.clockIn.push(status: events[i].status, data1: events[i].d1, data2: events[i].d2, hostTime: ht(events[i].time)); i += 1
        }
        inp.withUnsafeBufferPointer { ip in
            e.render(frames: frames, inputL: ip.baseAddress, inputR: ip.baseAddress, left: &l, right: &r,
                     hostTempo: nil, hostPlaying: nil, hostTime: ht(t))
        }
        t += Double(frames) / sr
        probe(t, e)
    }
}

func scenario(_ name: String, firstTickAtStart: Bool, jitter: Double = 0) {
    print(name)
    let bpm = 100.0, start = 1.0
    let ev = clock(bpm: bpm, start: start, stop: 6, firstTickAtStart: firstTickAtStart, jitter: jitter, end: 7)
    var startedAt: Double?
    var maxErrAfter2s = 0.0
    var tempoSeen: Double?
    var stoppedAt: Double?
    run(ev, end: 7) { t, e in
        if startedAt == nil, e.isPlaying { startedAt = t }
        if t < 0.9 { tempoSeen = e.clockTempoSeen }
        if t > start + 2, t < 5.9 { maxErrAfter2s = max(maxErrAfter2s, abs(e.beatPosition - (t - start) * bpm / 60)) }
        if stoppedAt == nil, startedAt != nil, !e.isPlaying { stoppedAt = t }
    }
    check(abs((tempoSeen ?? 0) - bpm) < 0.5, "tempo before Start: \(tempoSeen.map { String(format: "%.2f", $0) } ?? "nil")")
    check(startedAt.map { $0 >= start && $0 - start < 256.0 / 48000 + 1e-6 } ?? false,
          "starts in the buffer of Start: \(startedAt.map { String(format: "%.4f", $0 - start) } ?? "nil") s after")
    check(maxErrAfter2s < 0.01, String(format: "locked: max error %.4f beat (%.1f ms)", maxErrAfter2s, maxErrAfter2s * 60 / bpm * 1000))
    check(stoppedAt.map { $0 >= 6 && $0 < 6.01 } ?? false, "stops on Stop")
}

scenario("PedalBeat-like (first tick a tick after Start)", firstTickAtStart: false)
scenario("MIDI spec (first tick at Start)", firstTickAtStart: true)
scenario("hardware jitter ±1 ms", firstTickAtStart: false, jitter: 0.001)

print("tempo change 100 → 130 at 3 s")
do {
    let ev = clock(bpm: 100, start: 1, stop: 9, firstTickAtStart: false, bpm2: 130, changeAt: 3, end: 9)
    // the expected beat: 100 bpm until 3 s (+ the tick grid), 130 after
    var maxErr = 0.0, tempo = 0.0
    run(ev, end: 9) { t, e in
        let expect = t < 3 ? (t - 1) * 100 / 60 : 2 * 100 / 60 + (t - 3) * 130 / 60
        if t > 4.5 && t < 8.9 { maxErr = max(maxErr, abs(e.beatPosition - expect)) }
        if t > 8 { tempo = e.clockTempoSeen ?? 0 }
    }
    check(abs(tempo - 130) < 0.5, String(format: "tempo %.2f", tempo))
    check(maxErr < 0.02, String(format: "locked after the change: max error %.4f beat", maxErr))
}

print("joining a running clock (sync switched on at 4.3 s)")
do {
    let ev = clock(bpm: 120, start: 1, stop: 9, firstTickAtStart: false, end: 9)
    var at: Double?, err = 0.0
    run(ev, end: 6, syncAt: 4.3) { t, e in
        if at == nil, e.isPlaying { at = t }
        if t > 4.6 { err = max(err, abs(e.beatPosition - (t - 1) * 2)) }
    }
    check(at.map { $0 > 4.3 && $0 < 4.31 } ?? false, "starts at once")
    check(err < 0.01, String(format: "on the clock's beat: max error %.4f", err))
}

print("clock off: own tempo, no start")
do {
    let ev = clock(bpm: 120, start: 1, stop: 9, firstTickAtStart: false, end: 9)
    var played = false
    run(ev, end: 3, sync: false) { _, e in if e.isPlaying { played = true } }
    check(!played, "ignores the clock")
}

print("clock gone (ticks stop without Stop)")
do {
    var ev = clock(bpm: 120, start: 1, stop: 9, firstTickAtStart: false, end: 9)
    ev.removeAll { $0.time > 3 }
    var playingAt4 = true
    run(ev, end: 4.5) { t, e in if t > 4 { playingAt4 = e.isPlaying } }
    check(!playingAt4, "stops once the ticks are gone")
}

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
