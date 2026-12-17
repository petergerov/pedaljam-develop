import Foundation
import AVFoundation

// Plays guitar recordings through PedalJam (JamEngine): the guitar, the bass and the pads following it, to WAV; and
// for GuitarSet's comping takes, how often the chord followed matches the one played (its .jams annotation).
//
//   swiftc -O -import-objc-header Core/PedalJam-Bridging-Header.h -I Core -D PEDALBEAT_NO_ORT \
//     Core/*.swift Core/*/*.swift Tools/JamDemo/main.swift -o build/jamdemo
//   ./build/jamdemo build/jam-demo <guitar.wav>…        (tempo from a GuitarSet name "00_BN1-129-Eb_comp_mic.wav")
//   JAM_PAD=celli JAM_STYLE=walking ./build/jamdemo …

let args = CommandLine.arguments
guard args.count >= 3 else { print("usage: jamdemo <out-dir> <guitar.wav>…"); exit(2) }
let outDir = URL(fileURLWithPath: args[1])
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let env = ProcessInfo.processInfo.environment
let padSound = PadSound.allCases.first { $0.name.lowercased().replacingOccurrences(of: " ", with: "") == (env["JAM_PAD"] ?? "shimmer") } ?? .shimmer
let style = BassStyle.allCases.first { $0.name.lowercased().replacingOccurrences(of: " ", with: "") == (env["JAM_STYLE"] ?? "rootandfifth") } ?? .rootFifth
let writeWAV = env["JAM_WAV"] != "0"
// Knobs for measuring (unset: the app's values).
if let v = env["JAM_INSTANTALL"] { ChordFollower.instantTakesAll = v == "1" }
if let v = env["JAM_HOP"].flatMap(Int.init) { BasicPitchEngine.minRunEvery = v }
if let v = env["JAM_LAG"].flatMap(Int.init) { BasicPitchEngine.lagFrames = v }
if let v = env["JAM_AVG"].flatMap(Int.init) { BasicPitchEngine.averageFrames = v }
if env["JAM_DIAG"] == "1" || env["JAM_RUNS"] == "1" { ChordDetector.measuresRaw = true }
if let v = env["JAM_ONSETFRAMES"].flatMap(Int.init) { BasicPitchEngine.onsetFrames = v }
if let v = env["JAM_FRESH"] { ChordDetector.freshNotes.on = v == "1" }
if let v = env["JAM_FRESH_ONSET"].flatMap(Float.init) { ChordDetector.freshNotes.onset = v }
if let v = env["JAM_FRESH_BASS"].flatMap(Float.init) { ChordDetector.freshNotes.bassShare = v }
if let v = env["JAM_FRESH_MIN"].flatMap(Int.init) { ChordDetector.freshNotes.minNotes = v }
if let v = env["JAM_FRESH_MIX"].flatMap(Float.init) { ChordDetector.freshNotes.mix = v }
if let v = env["JAM_FRESH_BLEND"].flatMap(Float.init) { ChordDetector.freshNotes.blend = v }
if let v = env["JAM_LOUDROOT"] { ChordDetector.holdsLoudRoot = v == "1" }
if let v = env["JAM_BLEND"].flatMap(Float.init) { ChordDetector.basicPitchTuning.onsetBlend = v }
if let v = env["JAM_FASTCONF"].flatMap(Float.init) { ChordDetector.basicPitchTuning.fastConfidence = v }
if let v = env["JAM_CONFIRM_ONSET"].flatMap(Int.init) { ChordDetector.basicPitchTuning.confirmOnset = v }
if let v = env["JAM_CONFIRM_SUSTAIN"].flatMap(Int.init) { ChordDetector.basicPitchTuning.confirmSustain = v }
if let v = env["JAM_NOVELTY"].flatMap(Float.init) { ChordDetector.basicPitchTuning.novelty = v }
if let v = env["JAM_SUSTAIN_MARGIN"].flatMap(Float.init) { ChordDetector.basicPitchTuning.sustainMargin = v }
if let v = env["JAM_FCONFIRM"].flatMap(Int.init) { BassFollow.frameConfirm = v }
if let v = env["JAM_MEMHITS"].flatMap(Int.init) { BassFollow.memoryCommitHits = v }
if let v = env["JAM_MEMMATCHED"].flatMap(Int.init) { BassFollow.memoryCommitMatched = v }
// docs/chord-speed-plan.md: the beat (1), a run at the strum (2), the key (6).
if let v = env["JAM_BEAT"] { ChordDetector.beatTuning.on = v == "1" }
if let v = env["JAM_BEAT_EARLY"].flatMap(Double.init) { ChordDetector.beatTuning.early = v }
if let v = env["JAM_BEAT_LATE"].flatMap(Double.init) { ChordDetector.beatTuning.late = v }
if let v = env["JAM_BEAT_LATESEC"].flatMap(Double.init) { ChordDetector.beatTuning.lateSeconds = v }
if let v = env["JAM_BEAT_BONUS"].flatMap(Int.init) { ChordDetector.beatTuning.bonus = v }
if let v = env["JAM_BEAT_PENALTY"].flatMap(Int.init) { ChordDetector.beatTuning.penalty = v }
if let v = env["JAM_ONSETRUN"].flatMap(Double.init) { ChordDetector.onsetRunDelay = v }
if let v = env["JAM_KEY"] { ChordDetector.estimatesKey = v == "1" }
if let v = env["JAM_KEYMIN"].flatMap(Int.init) { ChordDetector.keyMinChords = v }
/// The take played this many times in a row (GuitarSet's takes are one round of the form and start on beat 1: a
/// song whose verse comes again), and the round the latency is measured from (1: all).
let repeats = max(env["JAM_REPEAT"].flatMap(Int.init) ?? 1, 1)
let measureFrom = max(env["JAM_MEASURE_FROM"].flatMap(Int.init) ?? 1, 1)

/// The median and the 90th percentile.
func percentiles(_ xs: [Double]) -> (Double, Double) {
    guard !xs.isEmpty else { return (.nan, .nan) }
    let s = xs.sorted()
    return (s[s.count / 2], s[min(s.count - 1, Int(Double(s.count) * 0.9))])
}

/// GuitarSet's performed chords: (start, end, root, minor) from a .jams file's "chord" annotation.
func annotatedChords(_ jams: URL) -> [(Double, Double, Int, Bool)] {
    guard let d = try? Data(contentsOf: jams), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
          let anns = j["annotations"] as? [[String: Any]] else { return [] }
    let chordAnns = anns.filter { ($0["namespace"] as? String) == "chord" }
    // The second chord annotation is the performed one (the first the lead sheet's), when there are two.
    guard let ann = chordAnns.last, let data = ann["data"] as? [[String: Any]] else { return [] }
    let pcs = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]
    return data.compactMap { e in
        guard let t = e["time"] as? Double, let dur = e["duration"] as? Double, let v = e["value"] as? String,
              let first = v.first, var pc = pcs[String(first)] else { return nil }
        let rest = v.dropFirst()
        if rest.first == "#" { pc += 1 } else if rest.first == "b" { pc -= 1 }
        let quality = v.split(separator: ":").dropFirst().first.map(String.init) ?? "maj"
        let minor = quality.hasPrefix("min") || quality.hasPrefix("hdim") || quality.hasPrefix("dim")
        return (t, t + dur, (pc + 12) % 12, minor)
    }
}

var totalMatch = 0, totalFrames = 0
var allBass: [Double] = [], allPad: [Double] = [], allChanges = 0, allMissed = 0, allWrong = 0, allSeconds = 0.0
for path in args.dropFirst(2) {
    let url = URL(fileURLWithPath: path)
    let name = url.deletingPathExtension().lastPathComponent
    let parts = name.split(separator: "-")
    let bpm = parts.count >= 2 ? Double(parts[1]) ?? 96 : 96
    let file = try AVAudioFile(forReading: url)
    let fmt = file.processingFormat
    let once = Int(file.length)
    let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(once))!
    try file.read(into: buf)
    let sr = fmt.sampleRate
    let n = once * repeats
    let inL = UnsafeMutablePointer<Float>.allocate(capacity: n), inR = UnsafeMutablePointer<Float>.allocate(capacity: n)
    defer { inL.deallocate(); inR.deallocate() }
    for r in 0..<repeats {
        (inL + r * once).update(from: buf.floatChannelData![0], count: once)
        (inR + r * once).update(from: buf.floatChannelData![fmt.channelCount > 1 ? 1 : 0], count: once)
    }

    let engine = JamEngine(offline: true)
    engine.prepare(sampleRate: sr)
    let kits = JamKits(engine: engine)
    kits.selectBass(id: "pedalbeat.bass-electric")
    kits.selectPad(id: padSound.kitID)
    Thread.sleep(forTimeInterval: 1.5)
    engine.set(.hostSync, 0)
    engine.set(.tempo, Float(bpm))
    engine.set(.bassStyle, Float(style.rawValue))
    engine.set(.padSound, Float(padSound.rawValue))
    if env["JAM_PADCHANGE"] == "smooth" { engine.set(.padChange, Float(PadChange.smooth.rawValue)) }
    if env["JAM_FAST"] == "1" { engine.set(.chordChanges, Float(ChordChanges.fast.rawValue)) }
    if let v = env["JAM_MEMCOMMIT"] { engine.set(.playAhead, v == "1" ? 1 : 0) }
    engine.set(.playing, 1)

    let round = annotatedChords(url.deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("annotation").appendingPathComponent(name.replacingOccurrences(of: "_mic", with: "") + ".jams"))
    let length = Double(once) / sr
    let truth = (0..<repeats).flatMap { r in round.map { ($0.0 + Double(r) * length, $0.1 + Double(r) * length, $0.2, $0.3) } }
    let measureAfter = max(4, Double(measureFrom - 1) * length)
    let frames = 512
    var outL = [Float](repeating: 0, count: n), outR = outL
    var changes: [String] = []
    var last = ""
    var match = 0, counted = 0
    // Latency: from each played change (the annotation) to the bass following it / the pads taking it.
    var changeTimes: [(t: Double, end: Double, root: Int, minor: Bool)] = []
    var prevOf: [(Int, Bool)] = []
    for (i, c) in truth.enumerated() where i > 0 && (truth[i - 1].2 != c.2 || truth[i - 1].3 != c.3) && c.0 > measureAfter {
        changeTimes.append((c.0, c.1, c.2, c.3))
        prevOf.append((truth[i - 1].2, truth[i - 1].3))
    }
    // JAM_DIAG=1: what is followed 0.3 s after each change: right, still the chord before, another, or none.
    var diagAt = [String?](repeating: nil, count: changeTimes.count)
    // …and when the model's own run (no smoothing, no priors) first had it.
    var rawAt = [Double?](repeating: nil, count: changeTimes.count)
    var lastRuns = 0
    var changeLog: [String] = [], pendingChange: Int? = nil, changeStart = 0.0
    var bassAt = [Double?](repeating: nil, count: changeTimes.count), padAt = bassAt
    var wrong = 0
    var f = 0
    while f < n {
        let k = min(frames, n - f)
        outL.withUnsafeMutableBufferPointer { l in outR.withUnsafeMutableBufferPointer { r in
            engine.render(frames: k, inputL: inL + f, inputR: inR + f, left: l.baseAddress! + f, right: r.baseAddress! + f,
                          hostTempo: nil, hostPlaying: nil)
        } }
        let t = Double(f) / sr
        let followed = engine.followedChord
        if followed != last {
            // JAM_DIAG: every change after the first 4 s: when, to what, was it wrong, at a strum; how long it held
            // (filled in at the next change), and the chord played then.
            if env["JAM_DIAG"] == "1", t > measureAfter {
                if let i = pendingChange { changeLog[i] += String(format: " %.3f", t - changeStart) }
                let played = truth.first { $0.0 <= t && t < $0.1 }
                let before = truth.last { $0.1 <= t }
                let live = LiveChord(name: followed)
                let bad = live.map { l in !truth.contains { $0.0 - 0.3 <= t && t < $0.1 && $0.2 == l.root && $0.3 == l.minor } } ?? false
                changeLog.append(String(format: "CHG %@ %.3f %@ %d %d %@ %@ %@", name, t, followed, bad ? 1 : 0,
                                        engine.bassFollow.detector.lastRunStrum ? 1 : 0,
                                        played.map { "\($0.2)\($0.3 ? "m" : "")" } ?? "-",
                                        before.map { "\($0.2)\($0.3 ? "m" : "")" } ?? "-", last.isEmpty ? "-" : last))
                pendingChange = changeLog.count - 1; changeStart = t
            }
            changes.append(String(format: "%.1f %@", t, followed))
            // A change to a chord not played now (nor within 0.3 s): wrong.
            if t > measureAfter, let live = LiveChord(name: followed),
               !truth.contains(where: { $0.0 - 0.3 <= t && t < $0.1 && $0.2 == live.root && $0.3 == live.minor }) { wrong += 1 }
            last = followed
        }
        let liveNow = LiveChord(name: followed), padNow = engine.pad.takenHarmony
        let det = engine.bassFollow.detector
        let raw = det.rawBest
        if env["JAM_RUNS"] == "1", det.rawRuns != lastRuns {
            lastRuns = det.rawRuns
            print("RUN \(name) " + String(format: "%.4f %d ", t, det.rawNear ? 1 : 0)
                  + det.rawScores.map { String(format: "%.3f", $0) }.joined(separator: " "))
            if env["JAM_NOTES"] == "1" {
                var line = "NOTES \(name) " + String(format: "%.4f %d", t, det.rawNear ? 1 : 0)
                for i in 0..<88 { line += String(format: " %.2f", det.rawNotes[i]) }
                for i in 0..<88 { line += String(format: " %.2f", det.rawOnsets[i]) }
                print(line)
            }
        }
        for (i, c) in changeTimes.enumerated() where rawAt[i] == nil && t >= c.t - 0.05 && t < c.end
            && raw == c.root + (c.minor ? 12 : 0) { rawAt[i] = max(t - c.t, 0) }
        for (i, c) in changeTimes.enumerated() where diagAt[i] == nil && t >= c.t + 0.3 {
            let l = liveNow
            diagAt[i] = l == nil ? "none" : (l!.root == c.root && l!.minor == c.minor) ? "right"
                : (l!.root == prevOf[i].0 && l!.minor == prevOf[i].1) ? "before"
                : (l!.root == c.root) ? "quality" : "other"
            if c.end - c.t < 0.6 { diagAt[i]! += "-short" }
        }
        for (i, c) in changeTimes.enumerated() where t >= c.t - 0.05 && t < c.end {
            if bassAt[i] == nil, let l = liveNow, l.root == c.root, l.minor == c.minor { bassAt[i] = max(t - c.t, 0) }
            if padAt[i] == nil, let p = padNow, p.root == c.root, (p.quality == .minor) == c.minor { padAt[i] = max(t - c.t, 0) }
        }
        // Accuracy: after the first 4 s, the chord followed against the one played (root and major / minor).
        if t > 4, let c = truth.first(where: { $0.0 <= t && t < $0.1 }), let live = LiveChord(name: followed) {
            counted += 1
            if live.root == c.2 && live.minor == c.3 { match += 1 }
        }
        f += k
    }
    if env["JAM_DIAG"] == "1" {
        if let i = pendingChange { changeLog[i] += String(format: " %.3f", Double(n) / sr - changeStart) }
        changeLog.forEach { print($0) }
        let style = name.split(separator: "_").dropFirst().first.map { String($0.prefix { $0.isLetter }) } ?? "?"
        for (i, d) in diagAt.enumerated() {
            print(String(format: "DIAG %@ %@ %@ %.3f %.3f", style, d ?? "end", name, bassAt[i] ?? -1, rawAt[i] ?? -1))
        }
    }
    totalMatch += match; totalFrames += counted
    let bl = bassAt.compactMap { $0 }, pl = padAt.compactMap { $0 }
    allBass += bl; allPad += pl; allChanges += changeTimes.count; allMissed += changeTimes.count - bl.count
    allWrong += wrong; allSeconds += max(Double(n) / sr - measureAfter, 0)
    let acc = counted > 0 ? Double(match) / Double(counted) : 0
    print(String(format: "%@: %.0f BPM, follows the played chord %.0f %% of the time, %d changes", name, bpm, acc * 100, changes.count))
    if writeWAV {
        let out = outDir.appendingPathComponent("\(name)-jam.wav")
        let ofmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
        let of = try AVAudioFile(forWriting: out, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sr,
                                                              AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24,
                                                              AVLinearPCMIsFloatKey: false])
        let ob = AVAudioPCMBuffer(pcmFormat: ofmt, frameCapacity: AVAudioFrameCount(n))!
        ob.frameLength = AVAudioFrameCount(n)
        for i in 0..<n { ob.floatChannelData![0][i] = outL[i]; ob.floatChannelData![1][i] = outR[i] }
        try of.write(from: ob)
        print("  → \(out.path)")
        print("  " + changes.prefix(14).joined(separator: " · "))
    }
}
// Raw numbers, to combine runs in parallel (JAM_RAW=1).
if env["JAM_RAW"] == "1" {
    print("RAW match \(totalMatch) frames \(totalFrames) changes \(allChanges) wrong \(allWrong) seconds \(allSeconds)")
    print("RAW bass " + allBass.map { String(format: "%.4f", $0) }.joined(separator: " "))
    print("RAW pad " + allPad.map { String(format: "%.4f", $0) }.joined(separator: " "))
}
if totalFrames > 0 {
    print(String(format: "ALL: follows the played chord %.1f %% of the time", Double(totalMatch) / Double(totalFrames) * 100))
    let b = percentiles(allBass), p = percentiles(allPad)
    print(String(format: "ALL: %d changes, bass follows %.0f %% (median %.2f s, p90 %.2f s), pads take %.0f %% (median %.2f s, p90 %.2f s), wrong changes %.1f / min",
                 allChanges, Double(allBass.count) / Double(max(allChanges, 1)) * 100, b.0, b.1,
                 Double(allPad.count) / Double(max(allChanges, 1)) * 100, p.0, p.1, Double(allWrong) / max(allSeconds / 60, 1e-9)))
}
