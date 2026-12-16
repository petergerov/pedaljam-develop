import Accelerate
import Foundation

/// Chord Check (Bass Follow, optional: `BassFollow.checksChords`): does an *expected* chord sound — the chord the
/// song's chart has now, or the next one — rather than which chord it is. A harmonic comb per chord tone (energy at
/// f0…5·f0 against the floor between the harmonics) and the energy outside the chord, after guitarist.tools
/// (`src/audio/harmonicComb.ts`, `src/domain/openChords.ts`; MIT License, © 2026 Minko Gechev). There the voicing
/// is known string by string; here only the chord is, so each chord tone is looked for in every guitar octave.
///
/// Audio thread: `push` every block, `analyse` when it says a new window is due, then `check` the expected chords.
/// Nothing allocates after `init`.
final class ChordVerifier: @unchecked Sendable {
    static let fftSize = 8192          // ≈ 5.9 Hz bins at 48 kHz, ≈ 0.17 s window
    static let hop = 2048              // a new look every ≈ 43 ms
    private static let log2n = vDSP_Length(13)
    private static let harmonics = 5
    /// Where between two harmonics the floor is probed (× f0 after harmonic h).
    private static let floorOffsets: [Float] = [0.35, 0.5, 0.65]
    /// Guitar range of chord tones looked for (E2 … E5).
    private static let lowMIDI = 40, highMIDI = 76

    var sampleRate: Double = 48000
    private let setup: FFTSetup
    private var ring = [Float](repeating: 0, count: fftSize)
    private var write = 0
    private var sinceRun = 0
    private var filled = 0
    private var frame = [Float](repeating: 0, count: fftSize)
    private var window = [Float](repeating: 0, count: fftSize)
    private var real = [Float](repeating: 0, count: fftSize / 2)
    private var imag = [Float](repeating: 0, count: fftSize / 2)
    private var mags = [Float](repeating: 0, count: fftSize / 2)
    private var rms: Float = 0
    private var avgBinEnergy: Float = 0
    // Scratch for `check` (fixed sizes: no allocation on the audio thread).
    private var targetHarmonics = [Float](repeating: 0, count: 64)
    private var floorSamples = [Float](repeating: 0, count: 16)

    init() {
        setup = vDSP_create_fftsetup(Self.log2n, FFTRadix(kFFTRadix2))!
        vDSP_hann_window(&window, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func reset() {
        for i in ring.indices { ring[i] = 0 }
        write = 0; sinceRun = 0; filled = 0; rms = 0
    }

    /// Takes a block of audio (mono or the mean of two channels). True when a new window is due (`analyse`).
    func push(left: UnsafePointer<Float>, right: UnsafePointer<Float>?, frames: Int) -> Bool {
        let n = Self.fftSize
        for i in 0..<frames {
            ring[write] = right.map { 0.5 * (left[i] + $0[i]) } ?? left[i]
            write = (write + 1) & (n - 1)
        }
        filled = min(n, filled + frames)
        sinceRun += frames
        guard filled == n, sinceRun >= Self.hop else { return false }
        sinceRun = 0
        return true
    }

    /// The magnitude spectrum of the latest window (Hann).
    func analyse() {
        let n = Self.fftSize
        var sum: Float = 0
        for i in 0..<n {
            let s = ring[(write + i) & (n - 1)]
            sum += s * s
            frame[i] = s * window[i]
        }
        rms = (sum / Float(n)).squareRoot()
        real.withUnsafeMutableBufferPointer { re in
            imag.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                frame.withUnsafeBufferPointer { f in
                    f.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, Self.log2n, FFTDirection(FFT_FORWARD))
                re[0] = 0; im[0] = 0      // DC and Nyquist (packed in bin 0) are of no use here
                vDSP_zvabs(&split, 1, &mags, 1, vDSP_Length(n / 2))
            }
        }
        var energy: Float = 0
        vDSP_svesq(mags, 1, &energy, vDSP_Length(n / 2))
        avgBinEnergy = energy / Float(n / 2)
    }

    /// Whether `code` (root + 12 × quality: 0 major, 1 minor, 2 power) sounds in the latest window, and how
    /// clearly (the weaker of its root's and third's comb ratio).
    func check(_ code: Int) -> (present: Bool, strength: Float) {
        guard code >= 0, rms >= 0.003 else { return (false, 0) }
        let root = code % 12, quality = code / 12
        let third = quality == 2 ? -1 : (root + (quality == 1 ? 3 : 4)) % 12
        let fifth = (root + 7) % 12
        let binHz = Float(sampleRate) / Float(Self.fftSize)
        func f0(_ midi: Int) -> Float { 440 * powf(2, Float(midi - 69) / 12) }
        func inChord(_ pc: Int) -> Bool { pc == root || pc == third || pc == fifth }

        // Every chord tone's harmonics in the guitar range: the floor probes must not land on them.
        var nh = 0
        for midi in Self.lowMIDI...Self.highMIDI where inChord(midi % 12) {
            for h in 1...Self.harmonics where nh < targetHarmonics.count { targetHarmonics[nh] = f0(midi) * Float(h); nh += 1 }
        }
        func collides(_ hz: Float) -> Bool {
            for i in 0..<nh where abs(targetHarmonics[i] - hz) <= targetHarmonics[i] * 0.045 { return true }
            return false
        }

        // Per chord tone: the best comb ratio of its notes that pass (fundamental there, in tune).
        var rootSNR: Float = 0, thirdSNR: Float = 0, fifthSNR: Float = 0
        for midi in Self.lowMIDI...Self.highMIDI {
            let pc = midi % 12
            guard inChord(pc) else { continue }
            let base = f0(midi)
            var harm: Float = 0, fund: Float = 0, fundHz = base, maxHarm: Float = 0
            for h in 1...Self.harmonics {
                let pk = peak(near: base * Float(h), binHz: binHz)
                harm += pk.mag * pk.mag
                if h == 1 { fund = pk.mag; fundHz = pk.hz }
                maxHarm = max(maxHarm, pk.mag)
            }
            var nf = 0
            for h in 1..<Self.harmonics {
                for offset in Self.floorOffsets {
                    let probe = base * (Float(h) + offset)
                    if collides(probe) || nf >= floorSamples.count { continue }
                    let pk = peak(near: probe, binHz: binHz)
                    floorSamples[nf] = pk.mag * pk.mag; nf += 1
                }
            }
            var floor = avgBinEnergy
            if nf > 0 {
                // Median without sorting the whole scratch array (insertion sort of ≤ 12 values).
                for i in 1..<nf { var j = i; while j > 0 && floorSamples[j - 1] > floorSamples[j] { floorSamples.swapAt(j, j - 1); j -= 1 } }
                floor = floorSamples[nf / 2]
            }
            let snr = (harm / Float(Self.harmonics)) / max(floor, avgBinEnergy * 0.35, 1e-18)
            let fundRatio = maxHarm > 1e-12 ? fund / maxHarm : 0
            let cents = fundHz > 0 ? 1200 * log2(fundHz / base) : 1e9
            let bass = midi <= 52
            let passes = bass ? (snr >= 1.25 && fundRatio >= 0.14 && abs(cents) <= 135)
                              : (snr >= 2.4 && fundRatio >= 0.14 && abs(cents) <= 75)
            guard passes else { continue }
            if pc == root { rootSNR = max(rootSNR, snr) } else if pc == third { thirdSNR = max(thirdSNR, snr) } else { fifthSNR = max(fifthSNR, snr) }
        }

        // Energy of the tones outside the chord (their bins skipped where a chord tone's overtone lies).
        var inE: Float = 0, outE: Float = 0
        for midi in Self.lowMIDI...82 {
            let hz = f0(midi), pc = midi % 12
            let member = inChord(pc)
            if !member && collides(hz) { continue }
            let bin = Int((hz / binHz).rounded())
            guard bin > 1, bin < mags.count - 1 else { continue }
            let e = mags[bin] * mags[bin]
            if member { inE += e } else { outE += e }
        }
        let outShare = outE / max(inE + outE, 1e-18)

        let needed = quality == 2 ? rootSNR > 0 && fifthSNR > 0 : rootSNR > 0 && thirdSNR > 0
        let present = needed && outShare < 0.45
        return (present, present ? min(rootSNR, quality == 2 ? fifthSNR : thirdSNR) : 0)
    }

    /// The strongest bin within ±3 % of `hz`, refined by a parabola through its neighbours.
    private func peak(near hz: Float, binHz: Float) -> (hz: Float, mag: Float) {
        let lo = max(1, Int((hz * 0.97 / binHz).rounded(.down)))
        let hi = min(mags.count - 2, Int((hz * 1.03 / binHz).rounded(.up)))
        guard lo <= hi else { return (hz, 0) }
        var best = lo
        for b in lo...hi where mags[b] > mags[best] { best = b }
        let a = mags[best - 1], m = mags[best], c = mags[best + 1]
        let denom = a - 2 * m + c
        let delta = abs(denom) > 1e-12 ? 0.5 * (a - c) / denom : 0
        return ((Float(best) + max(-0.5, min(0.5, delta))) * binHz, m)
    }
}
