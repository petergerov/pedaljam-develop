import Foundation

/// An octave down the way a BOSS OC-2 makes it (Chris Hooker's OC-D2 manual describes the circuit): the guitar
/// low-passed towards a sine of its lowest note, a flip-flop that toggles at every positive zero crossing (a square at
/// half its frequency), and the low-passed guitar multiplied by that ±1 ("polarity multiplier"), low-passed again. No
/// note is recognised, so nothing waits: every period is followed (docs/chord-speed-plan.md, step 10).
///
/// An OC-2's low-pass is fixed, so a chord's other notes add zero crossings and the octave stumbles. Here the low-pass
/// can follow `LowNoteTracker`'s note (`cutoffHz` just above it): a new, lower note passes at once, the rest is cut.
/// Realtime-safe (no allocation after init).
final class OctaveDivider: @unchecked Sendable {
    private var sampleRate: Float = 44_100
    // The key filter: two biquads (4th-order Butterworth low-pass), and the output's (2nd order).
    private var key = Biquads(count: 2)
    private var out = Biquads(count: 1)
    private var cutoff: Float = 0
    private var outCutoff: Float = 0
    /// The flip-flop (+1 / −1) and the zero-crossing detector's state (with hysteresis on the key's envelope).
    private var flip: Float = 1
    private var armed = false
    private var envelope: Float = 0
    /// Samples since the last positive crossing, and the last period (tools: the octave's pitch).
    private var sinceCrossing = 0
    private(set) var lastPeriod = 0
    /// Total samples processed (tools: crossing times).
    private(set) var position = 0

    func setSampleRate(_ sr: Double) {
        sampleRate = Float(sr)
        cutoff = 0; outCutoff = 0
        reset()
    }

    func reset() {
        key.clear(); out.clear()
        flip = 1; armed = false; envelope = 0; sinceCrossing = 0; lastPeriod = 0
    }

    /// Audio thread: the octave of `input` (mono) added into `output` × `gain`; `cutoffHz` the key's low-pass.
    /// `crossed`: called with the sample index of each positive crossing (tools).
    func process(_ input: UnsafePointer<Float>, into output: UnsafeMutablePointer<Float>, frames: Int, cutoffHz: Float,
                 gain: Float, crossed: ((Int) -> Void)? = nil) {
        let c = min(max(cutoffHz, 40), 0.45 * sampleRate)
        if abs(c - cutoff) > 0.5 {
            cutoff = c
            key.setLowPass(hz: c, sampleRate: sampleRate, butterworth4: true)
        }
        let oc = min(max(c * 0.75, 60), 400)
        if abs(oc - outCutoff) > 0.5 {
            outCutoff = oc
            out.setLowPass(hz: oc, sampleRate: sampleRate, butterworth4: false)
        }
        let envFall = expf(-1 / (0.05 * sampleRate))
        for i in 0..<frames {
            let k = key.run(input[i])
            let a = abs(k)
            envelope = a > envelope ? a : envelope * envFall
            // A positive crossing: below −h, then above +h (h: a tenth of the envelope; noise does not toggle).
            let h = 0.1 * envelope
            if k < -h { armed = true }
            sinceCrossing += 1
            if armed && k > h {
                armed = false
                flip = -flip
                lastPeriod = sinceCrossing
                sinceCrossing = 0
                crossed?(position + i)
            }
            output[i] += gain * out.run(k * flip)
        }
        position += frames
    }
}

/// A cascade of biquads (direct form I) with the same coefficients.
struct Biquads {
    private var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
    private var s0 = (Float(0), Float(0), Float(0), Float(0)), s1 = (Float(0), Float(0), Float(0), Float(0))
    private let count: Int
    private var c1 = (Float(1), Float(0), Float(0), Float(0), Float(0))

    init(count: Int) { self.count = min(max(count, 1), 2) }

    mutating func clear() { s0 = (0, 0, 0, 0); s1 = (0, 0, 0, 0) }

    /// Low-pass at `hz`: one Butterworth biquad, or two (4th order: Q 0.541 and 1.307).
    mutating func setLowPass(hz: Float, sampleRate: Float, butterworth4: Bool) {
        let qs: (Float, Float) = butterworth4 && count == 2 ? (0.5412, 1.3066) : (0.7071, 0.7071)
        func coeffs(_ q: Float) -> (Float, Float, Float, Float, Float) {
            let w = 2 * Float.pi * hz / sampleRate, c = cosf(w), alpha = sinf(w) / (2 * q), a0 = 1 + alpha
            return ((1 - c) / 2 / a0, (1 - c) / a0, (1 - c) / 2 / a0, -2 * c / a0, (1 - alpha) / a0)
        }
        (b0, b1, b2, a1, a2) = coeffs(qs.0)
        c1 = coeffs(qs.1)
    }

    mutating func run(_ x: Float) -> Float {
        var y = b0 * x + b1 * s0.0 + b2 * s0.1 - a1 * s0.2 - a2 * s0.3
        s0 = (x, s0.0, y, s0.2)
        if count == 2 {
            let x2 = y
            y = c1.0 * x2 + c1.1 * s1.0 + c1.2 * s1.1 - c1.3 * s1.2 - c1.4 * s1.3
            s1 = (x2, s1.0, y, s1.2)
        }
        return y
    }
}
