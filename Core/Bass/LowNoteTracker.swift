import Foundation
import Accelerate

/// The guitar's lowest note, tracked period by period (docs/chord-speed-plan.md, 10: the Octaver bass, as a BOSS OC-5's
/// "Lowest"): no chord is recognised, the note the guitar plays lowest is heard in 10–40 ms.
///
/// The guitar is low-passed (two biquads at 900 Hz) and decimated to ~11 kHz; every hop (~5.8 ms) the newest
/// `window` + the longest period are analysed by one of:
/// - `.yin`: YIN (de Cheveigné & Kawahara 2002): the first dip of the normalized difference below `threshold`.
/// - `.yinHarmonic`: YIN over periods down to 38 Hz (a chord's root and fifth repeat an octave below the root), then
///   the lowest harmonic of that period that sounds (Goertzel) is the note.
/// - `.mpm`: McLeod's normalized square difference (MPM, 2005): the first key maximum above `k` × the highest.
/// A note is reported once it held for `stableHops` hops. Realtime-safe after init (no allocation in `process`).
final class LowNoteTracker: @unchecked Sendable {
    enum Method: Int { case yin = 0, yinHarmonic, mpm }

    struct Tuning {
        var method: Method = .yinHarmonic
        var threshold: Float = 0.2          // YIN: aperiodicity below this is a note
        var mpmK: Float = 0.9               // MPM: a key maximum this close to the highest
        var harmonicShare: Float = 0.03     // yinHarmonic: a harmonic's share of the low band to count as sounding
        var stableHops = 2
        var gate: Float = 0.003             // RMS of the low band below this: no note
        var lowestHz: Double = 70           // the notes looked for (yinHarmonic looks for periods down to 38 Hz)
        var highestHz: Double = 400
        /// The samples (at ~11 kHz) compared per period tried: shorter hears a new note sooner.
        var window = 256
        /// The bass (`bassNote`): a new note at a strum once the tracker holds one `settleHops` after it (within
        /// `giveUpHops`); without a strum, a note held `legatoHops` (a hammer-on, a slide); none after `releaseHops`
        /// of silence. A strum: the guitar's energy in a hop `onsetRise` × its recent level.
        var settleHops = 3
        var giveUpHops = 30
        var legatoHops = 4
        var releaseHops = 20
        var onsetRise: Float = 1.5
    }
    nonisolated(unsafe) static var tuning = Tuning()

    private(set) var sampleRate: Double = 44_100
    private var decimation = 4
    private var rate: Double = 11_025
    private static let ringSize = 2048
    private let ring = UnsafeMutablePointer<Float>.allocate(capacity: LowNoteTracker.ringSize)
    private var ringWrite = 0
    private var filled = 0
    private var sinceHop = 0
    private static let hop = 64
    private var window = 384
    private var maxLag = 290
    private let frame: UnsafeMutablePointer<Float>
    private let diff: UnsafeMutablePointer<Float>
    private let keyLags = UnsafeMutablePointer<Int>.allocate(capacity: 8)
    // Two biquads (low-pass), and the decimator's sum.
    private var b0: Float = 0, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
    private var z = [Float](repeating: 0, count: 8)
    private var decimSum: Float = 0, decimCount = 0

    /// The note heard (MIDI, fractional), and the one held `stableHops` (rounded; -1 none).
    private(set) var rawNote: Float = -1
    private(set) var note = -1
    /// How sure the last analysis was (0…1).
    private(set) var clarity: Float = 0
    private var candidate = -1, candidateHops = 0

    /// What the bass plays: the note (MIDI; -1 none), and when it last changed: in the last `process` call, at its
    /// frame `bassChangedAt` (-1: not in it). Read after `process`.
    private(set) var bassNote = -1
    private(set) var bassChangedAt = -1
    /// The strum's strength (0…1) for the bass's velocity.
    private(set) var bassVelocity: Float = 0.8
    private var hopEnergy: Float = 0, hopCount = 0, recentEnergy: Float = 0
    private var armedHops = -1          // hops since a strum (-1: none waiting)
    private var strumPeak: Float = 0
    private var otherHops = 0, quietHops = 0
    private var frameInCall = 0

    init() {
        frame = .allocate(capacity: 4096)
        diff = .allocate(capacity: 4096)
        ring.initialize(repeating: 0, count: Self.ringSize)
        frame.initialize(repeating: 0, count: 4096)
        diff.initialize(repeating: 0, count: 4096)
        setSampleRate(44_100)
    }

    deinit { ring.deallocate(); frame.deallocate(); diff.deallocate(); keyLags.deallocate() }

    func setSampleRate(_ sr: Double) {
        sampleRate = sr
        decimation = max(1, Int((sr / 11_025).rounded()))
        rate = sr / Double(decimation)
        window = min(max(Self.tuning.window, 64), 2048)
        maxLag = min(Int(rate / (Self.tuning.method == .yinHarmonic ? 38 : Self.tuning.lowestHz)), 4096 - window - 2)
        let w = 2 * Double.pi * 900 / sr, c = cos(w), alpha = sin(w) / (2 * 0.7071), a0 = 1 + alpha
        b0 = Float((1 - c) / 2 / a0); b1 = Float((1 - c) / a0); b2 = b0
        a1 = Float(-2 * c / a0); a2 = Float((1 - alpha) / a0)
        reset()
    }

    func reset() {
        ring.update(repeating: 0, count: Self.ringSize)
        for i in z.indices { z[i] = 0 }
        ringWrite = 0; filled = 0; sinceHop = 0; decimSum = 0; decimCount = 0
        rawNote = -1; note = -1; clarity = 0; candidate = -1; candidateHops = 0
        bassNote = -1; bassChangedAt = -1; hopEnergy = 0; hopCount = 0; recentEnergy = 0; armedHops = -1
        otherHops = 0; quietHops = 0
    }

    /// Audio thread: the guitar (mono, or the left channel and the right one averaged).
    func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>?, frames: Int) {
        bassChangedAt = -1
        for i in 0..<frames {
            frameInCall = i
            var x = right.map { 0.5 * (left[i] + $0[i]) } ?? left[i]
            hopEnergy += x * x
            // Two biquads (direct form I), the same coefficients.
            for s in 0..<2 {
                let y = b0 * x + b1 * z[4 * s] + b2 * z[4 * s + 1] - a1 * z[4 * s + 2] - a2 * z[4 * s + 3]
                z[4 * s + 1] = z[4 * s]; z[4 * s] = x
                z[4 * s + 3] = z[4 * s + 2]; z[4 * s + 2] = y
                x = y
            }
            decimSum += x; decimCount += 1
            guard decimCount >= decimation else { continue }
            ring[ringWrite] = decimSum / Float(decimation)
            ringWrite = (ringWrite + 1) & (Self.ringSize - 1)
            filled = min(filled + 1, Self.ringSize)
            decimSum = 0; decimCount = 0
            sinceHop += 1
            if sinceHop >= Self.hop && filled >= window + maxLag + 2 {
                sinceHop = 0
                // A strum: this hop's energy well above the recent level.
                let e = hopEnergy / Float(max(hopCount + Self.hop * decimation, 1))
                hopEnergy = 0; hopCount = 0
                let strum = e > Self.tuning.gate * Self.tuning.gate && e > Self.tuning.onsetRise * recentEnergy
                recentEnergy = max(e, recentEnergy * 0.85)
                analyse()
                followBass(strum: strum, energy: e)
            }
        }
    }

    private func analyse() {
        let t = Self.tuning
        let n = window + maxLag + 2
        for i in 0..<n { frame[i] = ring[(ringWrite - n + i + Self.ringSize) & (Self.ringSize - 1)] }
        var ms: Float = 0
        vDSP_measqv(frame, 1, &ms, vDSP_Length(n))
        guard sqrtf(ms) >= t.gate else { settle(-1, clarity: 0); return }
        let minLag = max(2, Int(rate / t.highestHz))
        let noteMaxLag = min(maxLag, Int(rate / t.lowestHz))
        var period: Double = -1
        var clear: Float = 0
        switch t.method {
        case .yin, .yinHarmonic:
            let top = t.method == .yin ? noteMaxLag : maxLag
            yinDifference(upTo: top + 1)
            var best = minLag
            for tau in minLag...top where diff[tau] < diff[best] { best = tau }
            if t.method == .yin {
                for tau in minLag...top where diff[tau] < t.threshold {
                    var k = tau
                    while k + 1 <= top && diff[k + 1] < diff[k] { k += 1 }
                    best = k
                    break
                }
            }
            guard diff[best] < max(t.threshold, 0.35) else { settle(-1, clarity: 0); return }
            clear = 1 - diff[best]
            var lag = refine(best, top: top)
            if t.method == .yinHarmonic {
                // The lowest harmonic of this period that sounds (a root and fifth repeat an octave below the root).
                var total: Float = 0
                vDSP_svesq(frame, 1, &total, vDSP_Length(window))
                var chosen = -1.0
                for k in 1...6 {
                    let p = lag / Double(k)
                    guard p >= Double(minLag) else { break }
                    guard p <= Double(noteMaxLag) else { continue }
                    if goertzelShare(hz: rate / p, total: total) >= t.harmonicShare { chosen = p; break }
                }
                guard chosen > 0 else { settle(-1, clarity: 0); return }
                lag = chosen
            }
            period = lag
        case .mpm:
            nsdf(upTo: noteMaxLag + 1)
            // Key maxima: the highest of each positive lobe after the first zero crossing.
            var highest: Float = 0
            var tau = minLag
            while tau < noteMaxLag && diff[tau] > 0 { tau += 1 }
            var keys = 0
            while tau < noteMaxLag && keys < 8 {
                while tau < noteMaxLag && diff[tau] <= 0 { tau += 1 }
                var peak = tau
                while tau < noteMaxLag && diff[tau] > 0 { if diff[tau] > diff[peak] { peak = tau }; tau += 1 }
                if diff[peak] > 0 {
                    keyLags[keys] = peak
                    keys += 1
                    highest = max(highest, diff[peak])
                }
            }
            guard keys > 0, highest > 0.5 else { settle(-1, clarity: 0); return }
            var chosen = -1
            for i in 0..<keys where diff[keyLags[i]] >= t.mpmK * highest { chosen = keyLags[i]; break }
            guard chosen > 0 else { settle(-1, clarity: 0); return }
            clear = diff[chosen]
            period = refine(chosen, top: noteMaxLag)
        }
        let midi = Float(69 + 12 * log2(rate / period / 440))
        settle(midi, clarity: clear)
    }

    /// YIN's cumulative mean normalized difference into `diff[1...top]`.
    private func yinDifference(upTo top: Int) {
        var running: Float = 0
        diff[0] = 1
        for tau in 1...top {
            var d: Float = 0
            vDSP_distancesq(frame, 1, frame + tau, 1, &d, vDSP_Length(window))
            running += d
            diff[tau] = running > 0 ? d * Float(tau) / running : 1
        }
    }

    /// McLeod's normalized square difference function into `diff[0...top]` (−1…1).
    private func nsdf(upTo top: Int) {
        for tau in 0...top {
            var r: Float = 0, m: Float = 0, a: Float = 0, b: Float = 0
            vDSP_dotpr(frame, 1, frame + tau, 1, &r, vDSP_Length(window))
            vDSP_svesq(frame, 1, &a, vDSP_Length(window))
            vDSP_svesq(frame + tau, 1, &b, vDSP_Length(window))
            m = a + b
            diff[tau] = m > 0 ? 2 * r / m : 0
        }
    }

    /// The share of the first `window` samples' energy at `hz` (Goertzel, the window's own length).
    private func goertzelShare(hz: Double, total: Float) -> Float {
        guard total > 0 else { return 0 }
        let w = 2 * Double.pi * hz / rate
        let coeff = Float(2 * cos(w))
        var s1: Float = 0, s2: Float = 0
        for i in 0..<window {
            let s0 = frame[i] + coeff * s1 - s2
            s2 = s1; s1 = s0
        }
        let power = s1 * s1 + s2 * s2 - coeff * s1 * s2
        // A sinusoid of amplitude A over N samples gives power (A N / 2)²; its energy is A² N / 2.
        return 2 * power / (Float(window) * total)
    }

    /// The vertex of the parabola through `diff[i - 1...i + 1]` (a minimum or a maximum at `i`).
    private func refine(_ i: Int, top: Int) -> Double {
        guard i > 1 && i < top else { return Double(i) }
        let a = diff[i - 1], b = diff[i], c = diff[i + 1]
        let den = a - 2 * b + c
        guard den != 0 else { return Double(i) }
        return Double(i) + min(max(Double(0.5 * (a - c) / den), -1), 1)
    }

    /// The bass's note from the tracker's (see `Tuning.settleHops`).
    private func followBass(strum: Bool, energy: Float) {
        let t = Self.tuning
        if strum { armedHops = 0; strumPeak = sqrtf(energy) } else if armedHops >= 0 { armedHops += 1 }
        quietHops = rawNote < 0 ? quietHops + 1 : 0
        if armedHops >= t.settleHops && note >= 0 && candidate == note && candidateHops >= t.stableHops {
            armedHops = -1
            bassVelocity = min(0.55 + 4 * strumPeak, 1)
            change(note)
            return
        }
        if armedHops > t.giveUpHops { armedHops = -1 }
        if armedHops < 0, note >= 0, note != bassNote, candidate == note {
            otherHops += 1
            if otherHops >= t.legatoHops { change(note) }
        } else {
            otherHops = 0
        }
        if bassNote >= 0 && quietHops >= t.releaseHops { change(-1) }
    }

    private func change(_ n: Int) {
        bassNote = n
        bassChangedAt = frameInCall
        otherHops = 0
    }

    private func settle(_ midi: Float, clarity c: Float) {
        rawNote = midi
        clarity = c
        let r = midi < 0 ? -1 : Int(midi.rounded())
        if r == candidate { candidateHops += 1 } else { candidate = r; candidateHops = 1 }
        if candidateHops >= Self.tuning.stableHops { note = candidate }
    }
}
