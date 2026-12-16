import Foundation
import AVFoundation

// How well `LowNoteTracker` hears the guitar's lowest note (the Octaver bass, docs/chord-speed-plan.md 10), against
// GuitarSet's notes annotated per string: every 512 frames, the note it holds against the lowest note sounding then;
// and for every new lowest note, how soon the tracker holds it.
//
//   swiftc -O Core/Bass/LowNoteTracker.swift Tools/OctaverProbe/main.swift -o build/octaverprobe
//   OCT_METHOD=yin|harmonic|mpm OCT_THRESHOLD= OCT_SHARE= OCT_K= OCT_STABLE= ./build/octaverprobe <take_mic.wav>…

let env = ProcessInfo.processInfo.environment
var t = LowNoteTracker.Tuning()
switch env["OCT_METHOD"] ?? "harmonic" {
case "yin": t.method = .yin
case "mpm": t.method = .mpm
default: t.method = .yinHarmonic
}
if let v = env["OCT_THRESHOLD"].flatMap(Float.init) { t.threshold = v }
if let v = env["OCT_SHARE"].flatMap(Float.init) { t.harmonicShare = v }
if let v = env["OCT_K"].flatMap(Float.init) { t.mpmK = v }
if let v = env["OCT_STABLE"].flatMap(Int.init) { t.stableHops = v }
if let v = env["OCT_GATE"].flatMap(Float.init) { t.gate = v }
if let v = env["OCT_WINDOW"].flatMap(Int.init) { t.window = v }
if let v = env["OCT_RISE"].flatMap(Float.init) { t.onsetRise = v }
if let v = env["OCT_SETTLE"].flatMap(Int.init) { t.settleHops = v }
if let v = env["OCT_RELEASE"].flatMap(Int.init) { t.releaseHops = v }
if let v = env["OCT_LEGATO"].flatMap(Int.init) { t.legatoHops = v }
/// Only notes up to this are counted (a bass octaver's range; above it the tracker does not look).
let highestMIDI = env["OCT_HIGHEST"].flatMap(Int.init) ?? 64
LowNoteTracker.tuning = t

var frames = 0, exact = 0, octave = 0, other = 0, silentWhenNote = 0, noteWhenSilent = 0, silentFrames = 0
var latencies: [Double] = []
var events = 0
/// OCT_BASS=1: the bass's note (`bassNote`: at strums, held) instead of the tracker's.
let judgeBass = env["OCT_BASS"] == "1"
/// OCT_DIVIDER=250 (a fixed low-pass, Hz, as an OC-2) or follow:1.3 (just above the tracker's note, × that): the pitch
/// the OC-2-style divider follows (its key's zero crossings in the last 40 ms) instead of the tracker's note.
let dividerSpec = env["OCT_DIVIDER"]
var intervals = [Int](repeating: 0, count: 12)

for path in CommandLine.arguments.dropFirst() {
    let url = URL(fileURLWithPath: path)
    let name = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_mic", with: "")
    let jamsURL = url.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("annotation/\(name).jams")
    guard let j = try JSONSerialization.jsonObject(with: Data(contentsOf: jamsURL)) as? [String: Any],
          let anns = j["annotations"] as? [[String: Any]] else { continue }
    var notes: [(start: Double, end: Double, midi: Int)] = []
    for a in anns where a["namespace"] as? String == "note_midi" {
        for d in a["data"] as? [[String: Any]] ?? [] {
            if let s = d["time"] as? Double, let dur = d["duration"] as? Double, let v = d["value"] as? Double {
                notes.append((s, s + dur, Int(v.rounded())))
            }
        }
    }
    func lowest(at time: Double) -> Int? { notes.filter { $0.start <= time && time < $0.end }.map(\.midi).min() }

    let file = try AVAudioFile(forReading: url)
    let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buf)
    let sr = file.processingFormat.sampleRate
    let tracker = LowNoteTracker()
    tracker.setSampleRate(sr)
    let x = buf.floatChannelData![0]
    let n = Int(buf.frameLength)
    var held: [(Double, Int)] = []
    let divider = OctaveDivider()
    divider.setSampleRate(sr)
    var crossings: [Int] = []
    let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 512)
    defer { scratch.deallocate() }
    var f = 0
    while f < n {
        let k = min(512, n - f)
        tracker.process(left: x + f, right: nil, frames: k)
        f += k
        let time = Double(f) / sr
        var heard = judgeBass ? tracker.bassNote : tracker.note
        if let spec = dividerSpec {
            var hz: Float = Float(spec) ?? 250
            if spec.hasPrefix("follow") {
                let factor = Float(spec.split(separator: ":").last ?? "1.3") ?? 1.3
                hz = tracker.note >= 0 ? 440 * powf(2, (Float(tracker.note) - 69) / 12) * factor : 250
            }
            divider.process(x + f - k, into: scratch, frames: k, cutoffHz: hz, gain: 0) { crossings.append($0) }
            // The key's pitch: the median period of the crossings in the last 40 ms.
            let recent = crossings.suffix(12).filter { $0 >= f - Int(0.04 * sr) }
            if recent.count >= 3 {
                let periods = zip(recent.dropFirst(), recent).map { Double($0 - $1) }.sorted()
                heard = Int((69 + 12 * log2(sr / periods[periods.count / 2] / 440)).rounded())
            } else {
                heard = -1
            }
        }
        held.append((time, heard))
        let truth = lowest(at: time)
        if let tr = truth, tr <= highestMIDI {
            frames += 1
            if heard < 0 { silentWhenNote += 1 }
            else if heard == tr { exact += 1 }
            else if (heard - tr) % 12 == 0 { octave += 1 }
            else { other += 1; intervals[((heard - tr) % 12 + 12) % 12] += 1 }
        } else if truth == nil {
            silentFrames += 1
            if heard >= 0 { noteWhenSilent += 1 }
        }
    }
    // New lowest notes: a note starting below (or instead of) the lowest one sounding, held at least 0.15 s.
    for note in notes where note.end - note.start >= 0.15 && note.midi <= highestMIDI {
        guard lowest(at: note.start + 0.01) == note.midi, lowest(at: note.start - 0.01) != note.midi else { continue }
        events += 1
        if let hit = held.first(where: { $0.0 >= note.start - 0.02 && $0.0 <= min(note.start + 0.5, note.end) && $0.1 == note.midi }) {
            latencies.append(max(hit.0 - note.start, 0))
        }
    }
}

let fr = Double(max(frames, 1))
print(String(format: "method %@: while a note sounds: right %.0f %%, octave off %.0f %%, other %.0f %%, none %.0f %%; silent: a note %.0f %%",
             env["OCT_METHOD"] ?? "harmonic", 100 * Double(exact) / fr, 100 * Double(octave) / fr, 100 * Double(other) / fr,
             100 * Double(silentWhenNote) / fr, 100 * Double(noteWhenSilent) / Double(max(silentFrames, 1))))
let l = latencies.sorted()
if !l.isEmpty {
    print(String(format: "new lowest notes: %d, held within 0.5 s: %.0f %%, latency median %.0f ms, p90 %.0f ms", events,
                 100 * Double(l.count) / Double(max(events, 1)), 1000 * l[l.count / 2], 1000 * l[min(l.count - 1, l.count * 9 / 10)]))
}
print("other notes, semitones above the lowest (mod 12): " + (1..<12).map { "\($0): \(100 * intervals[$0] / max(other, 1)) %" }.joined(separator: ", "))
