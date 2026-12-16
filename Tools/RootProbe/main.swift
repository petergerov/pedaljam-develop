import Foundation
import AVFoundation
import CoreML

// How soon after a strum Basic Pitch hears the new chord's root as the lowest note (docs/chord-speed-plan.md, step 3):
// for every chord change in GuitarSet comping takes, the strum (the first note annotated near the change) and the
// model run on the 2 s ending `delay` after it; the lowest note sounding in the frame `lag` frames before the window's
// end (11.6 ms each), compared with the chord's root. Also: how often the lowest note annotated is the root at all.
//
//   swiftc -O Tools/RootProbe/main.swift -o build/rootprobe
//   ./build/rootprobe <guitar_comp_mic.wav>…

let sr = 22_050.0, windowSamples = 43_844, frames = 172, pitches = 88, lowestMIDI = 21
let frameSeconds = Double(windowSamples) / sr / Double(frames)
let delays = [0.03, 0.05, 0.07, 0.09, 0.12, 0.15, 0.2]
let lags = [0, 1, 2, 4]
let thresholds: [Float] = [0.3, 0.5]

let package = URL(fileURLWithPath: "Resources/BasicPitch/nmp.mlpackage")
let config = MLModelConfiguration()
config.computeUnits = .cpuOnly
let model = try MLModel(contentsOf: try MLModel.compileModel(at: package), configuration: config)
let input = try MLMultiArray(shape: [1, NSNumber(value: windowSamples), 1], dataType: .float32)
let features = try MLDictionaryFeatureProvider(dictionary: ["input_2": MLFeatureValue(multiArray: input)])

func read22k(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let from = file.processingFormat
    let buf = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buf)
    let to = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sr, channels: 1, interleaved: false)!
    let conv = AVAudioConverter(from: from, to: to)!
    conv.sampleRateConverterQuality = AVAudioQuality.high.rawValue
    let out = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: AVAudioFrameCount(Double(file.length) * sr / from.sampleRate) + 1024)!
    var fed = false
    var err: NSError?
    _ = conv.convert(to: out, error: &err) { _, status in
        if fed { status.pointee = .endOfStream; return nil }
        fed = true; status.pointee = .haveData; return buf
    }
    return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
}

/// The note activations and the onsets (frames × 88 each) of the 2 s ending at `end` seconds.
func run(_ audio: [Float], end: Double) -> (notes: [Float], onsets: [Float]) {
    let e = Int(end * sr)
    let dst = input.dataPointer.bindMemory(to: Float.self, capacity: windowSamples)
    for i in 0..<windowSamples { let k = e - windowSamples + i; dst[i] = k >= 0 && k < audio.count ? audio[k] : 0 }
    let prediction = try! model.prediction(from: features)
    func grid(_ name: String) -> [Float] {
        let out = prediction.featureValue(for: name)!.multiArrayValue!
        let s1 = out.strides[1].intValue, s2 = out.strides[2].intValue
        let p = out.dataPointer.bindMemory(to: Float.self, capacity: out.count)
        var g = [Float](repeating: 0, count: frames * pitches)
        for f in 0..<frames { for q in 0..<pitches { g[f * pitches + q] = p[f * s1 + q * s2] } }
        return g
    }
    return (grid("Identity_1"), grid("Identity_2"))
}

/// Low-passed copy (two biquads at `cutoff` Hz, Butterworth) for the pitch detector.
func lowpass(_ x: [Float], cutoff: Double) -> [Float] {
    let w = 2 * Double.pi * cutoff / sr, q = [0.5412, 1.3066]
    var y = x
    for qq in q {
        let alpha = sin(w) / (2 * qq), c = cos(w), a0 = 1 + alpha
        let b0 = (1 - c) / 2 / a0, b1 = (1 - c) / a0, b2 = b0, a1 = -2 * c / a0, a2 = (1 - alpha) / a0
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        for i in 0..<y.count {
            let xi = Double(y[i])
            let yi = b0 * xi + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1; x1 = xi; y2 = y1; y1 = yi
            y[i] = Float(yi)
        }
    }
    return y
}

/// YIN on `x[from..<to]`: the period (samples) in `minLag...maxLag` whose normalized difference first dips below
/// `threshold` (its local minimum), else the deepest; and that difference (aperiodicity, 0 = periodic).
func yin(_ x: [Float], from: Int, to: Int, minLag: Int, maxLag: Int, threshold: Float) -> (lag: Double, ap: Float)? {
    let w = to - from - maxLag
    guard w >= 32, from >= 0, to <= x.count else { return nil }
    var d = [Float](repeating: 0, count: maxLag + 2)
    for tau in 1...maxLag + 1 {
        var s: Float = 0
        for i in from..<(from + w) { let e = x[i] - x[i + tau]; s += e * e }
        d[tau] = s
    }
    var cmnd = [Float](repeating: 1, count: maxLag + 2)
    var run: Float = 0
    for tau in 1...maxLag + 1 { run += d[tau]; cmnd[tau] = run > 0 ? d[tau] * Float(tau) / run : 1 }
    var best = minLag
    for tau in minLag...maxLag where cmnd[tau] < cmnd[best] { best = tau }
    for tau in minLag...maxLag where cmnd[tau] < threshold {
        var t = tau
        while t + 1 <= maxLag && cmnd[t + 1] < cmnd[t] { t += 1 }
        best = t
        break
    }
    // Parabolic refinement.
    var lag = Double(best)
    if best > 1 && best < maxLag + 1 {
        let a = cmnd[best - 1], b = cmnd[best], c = cmnd[best + 1]
        let den = a - 2 * b + c
        if den > 0 { lag += Double(0.5 * (a - c) / den) }
    }
    return (lag, cmnd[best])
}
struct YinKey: Hashable { let delay: Double; let cutoff: Double; let maxHz: Double; let gate: Float }
var yinRight: [YinKey: Int] = [:], yinWrong: [YinKey: Int] = [:]
let yinCutoffs = [250.0, 400.0], yinMaxHz = [270.0], yinMinHz = 38.0, yinGates: [Float] = [0.1, 0.2, 0.35, 1]

let roots = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]
func root(_ v: String) -> Int? {
    guard let f = v.first, var pc = roots[String(f)] else { return nil }
    let rest = v.dropFirst()
    if rest.first == "#" { pc += 1 } else if rest.first == "b" { pc -= 1 }
    return (pc + 12) % 12
}

struct Key: Hashable { let delay: Double; let lag: Int; let threshold: Float; let onsets: Bool }
var right: [Key: Int] = [:], wrong: [Key: Int] = [:], none: [Key: Int] = [:], previous: [Key: Int] = [:]
var changes = 0, lowestIsRoot = 0

for path in CommandLine.arguments.dropFirst() {
    let url = URL(fileURLWithPath: path)
    let name = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_mic", with: "")
    let jamsURL = url.deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("annotation/\(name).jams")
    guard let j = try JSONSerialization.jsonObject(with: Data(contentsOf: jamsURL)) as? [String: Any],
          let anns = j["annotations"] as? [[String: Any]] else { continue }
    var notes: [(Double, Double)] = []   // (start, midi)
    for a in anns where a["namespace"] as? String == "note_midi" {
        for d in a["data"] as? [[String: Any]] ?? [] {
            if let t = d["time"] as? Double, let v = d["value"] as? Double { notes.append((t, v)) }
        }
    }
    guard let chordAnn = anns.last(where: { $0["namespace"] as? String == "chord" }),
          let chords = chordAnn["data"] as? [[String: Any]] else { continue }
    let audio = try read22k(url)
    let lowpassed = Dictionary(uniqueKeysWithValues: yinCutoffs.map { ($0, lowpass(audio, cutoff: $0)) })
    for k in 1..<chords.count {
        guard let v = chords[k]["value"] as? String, v != chords[k - 1]["value"] as? String, v != "N",
              let r = root(v), let t = chords[k]["time"] as? Double else { continue }
        let before = (chords[k - 1]["value"] as? String).flatMap(root)
        let near = notes.filter { $0.0 >= t - 0.15 && $0.0 <= t + 0.3 }
        guard let strum = near.map({ $0.0 }).min(), let low = near.min(by: { $0.1 < $1.1 }) else { continue }
        changes += 1
        if Int(low.1.rounded()) % 12 == r { lowestIsRoot += 1 }
        for d in delays { for c in yinCutoffs { for mx in yinMaxHz { for g in yinGates {
            // From 10 ms after the strum (its scratch) to `d` after it.
            let from = Int((strum + 0.01) * sr), to = Int((strum + d) * sr)
            guard let r0 = yin(lowpassed[c]!, from: from, to: to, minLag: Int(sr / mx), maxLag: Int(sr / yinMinHz), threshold: 0.15),
                  r0.ap <= g else { continue }
            let midi = 69 + 12 * log2(sr / r0.lag / 440)
            let key = YinKey(delay: d, cutoff: c, maxHz: mx, gate: g)
            if (Int(midi.rounded()) % 12 + 12) % 12 == r { yinRight[key, default: 0] += 1 } else { yinWrong[key, default: 0] += 1 }
        } } } }
        if ProcessInfo.processInfo.environment["ROOTPROBE_YIN_ONLY"] == "1" { continue }
        for d in delays {
            let out = run(audio, end: strum + d)
            for lag in lags {
                let f = frames - 1 - lag
                for th in thresholds { for useOnsets in [false, true] {
                    let key = Key(delay: d, lag: lag, threshold: th, onsets: useOnsets)
                    // Notes: the lowest sounding in frame f. Onsets: the lowest that started in the 4 frames up to f.
                    // Strongest (ROOTPROBE_MODE=strong): the note of E2…B3 sounding most, if above the threshold.
                    let strong = ProcessInfo.processInfo.environment["ROOTPROBE_MODE"] == "strong"
                    let grid = useOnsets ? out.onsets : out.notes
                    func level(_ p: Int) -> Float { useOnsets ? (max(0, f - 3)...f).map { grid[$0 * pitches + p] }.max()! : grid[f * pitches + p] }
                    let hit: Int? = strong
                        ? (19...38).max { level($0) < level($1) }.flatMap { level($0) > th ? $0 : nil }
                        : (0..<pitches).first { level($0) > th }
                    if let p = hit {
                        if (p + lowestMIDI) % 12 == r { right[key, default: 0] += 1 } else { wrong[key, default: 0] += 1 }
                        if (p + lowestMIDI) % 12 == before { previous[key, default: 0] += 1 }
                    } else {
                        none[key, default: 0] += 1
                    }
                } }
            }
        }
    }
    FileHandle.standardError.write("\(name): \(changes) changes so far\n".data(using: .utf8)!)
}

print(String(format: "%d changes; the lowest note annotated is the root in %.0f %%", changes,
             100 * Double(lowestIsRoot) / Double(max(changes, 1))))
print("from    delay  lag  thr   root   other (old root)  nothing")
for useOnsets in [false, true] { for d in delays { for lag in lags { for th in thresholds {
    let key = Key(delay: d, lag: lag, threshold: th, onsets: useOnsets)
    let n = Double(max(changes, 1))
    print(String(format: "%@ %4.0f ms %2d  %.1f  %4.0f %%  %4.0f %% (%3.0f %%)   %4.0f %%", useOnsets ? "onsets" : "notes ",
                 d * 1000, lag, th, 100 * Double(right[key, default: 0]) / n, 100 * Double(wrong[key, default: 0]) / n,
                 100 * Double(previous[key, default: 0]) / n, 100 * Double(none[key, default: 0]) / n))
} } } }

print("YIN: delay  cutoff  gate   root   other   nothing")
for d in delays { for c in yinCutoffs { for mx in yinMaxHz { for g in yinGates {
    let key = YinKey(delay: d, cutoff: c, maxHz: mx, gate: g)
    let n = Double(max(changes, 1)), ok = Double(yinRight[key, default: 0]), bad = Double(yinWrong[key, default: 0])
    print(String(format: "YIN %4.0f ms  %3.0f Hz  %.2f  %4.0f %%  %4.0f %%  %4.0f %%", d * 1000, c, g, 100 * ok / n, 100 * bad / n,
                 100 * (n - ok - bad) / n))
} } } }
