import Foundation

/// A level meter from the audio thread to the UI:
/// - the peak: the highest sample since the UI last read it, so no peak is missed between two reads however short
///   (lock-free: a non-negative float's bits grow with it);
/// - the RMS: the mean square over the last 300 ms (an exponential average), what the meter's calm bar shows.
public final class PeakMeter: @unchecked Sendable {
    private let bits = Atomic<UInt32>(0)
    private let meanSquare = AtomicFloat(0)
    /// The RMS's averaging time.
    static let rmsSeconds: Double = 0.3

    public init() {}

    /// Audio thread: a buffer of one or two channels (`right` nil or the same: mono) at `sampleRate`.
    func feed(_ left: UnsafePointer<Float>?, _ right: UnsafePointer<Float>?, frames: Int, sampleRate: Double) {
        guard frames > 0 else { return }
        var peak: Float = 0, sum: Float = 0, count = 0
        if let left {
            for i in 0..<frames { let v = left[i]; peak = max(peak, abs(v)); sum += v * v }
            count += frames
        }
        if let right, right != left {
            for i in 0..<frames { let v = right[i]; peak = max(peak, abs(v)); sum += v * v }
            count += frames
        }
        feed(peak: peak, meanSquare: count > 0 ? sum / Float(count) : 0, frames: frames, sampleRate: sampleRate)
    }

    /// Audio thread: a buffer's peak and mean square.
    func feed(peak: Float, meanSquare ms: Float, frames: Int, sampleRate: Double) {
        let k = Float(1 - exp(-Double(frames) / (Self.rmsSeconds * max(sampleRate, 1))))
        let old = meanSquare.value
        let new = old + (ms - old) * k
        meanSquare.value = new.isFinite ? new : 0
        guard peak > 0, peak.isFinite else { return }
        let b = peak.bitPattern
        var current = bits.load(ordering: .relaxed)
        while b > current {
            let r = bits.compareExchange(expected: current, desired: b, ordering: .acquiringAndReleasing)
            if r.exchanged { return }
            current = r.original
        }
    }

    /// UI: the peak since the last call (linear), and starts over.
    public func take() -> Float {
        var current = bits.load(ordering: .relaxed)
        while true {
            let r = bits.compareExchange(expected: current, desired: 0, ordering: .acquiringAndReleasing)
            if r.exchanged { return Float(bitPattern: current) }
            current = r.original
        }
    }

    /// UI: the RMS now (linear).
    public var rms: Float { sqrtf(max(meanSquare.value, 0)) }
}
