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
for path in args.dropFirst(2) {
    let url = URL(fileURLWithPath: path)
    let name = url.deletingPathExtension().lastPathComponent
    let parts = name.split(separator: "-")
    let bpm = parts.count >= 2 ? Double(parts[1]) ?? 96 : 96
    let file = try AVAudioFile(forReading: url)
    let fmt = file.processingFormat
    let n = Int(file.length)
    let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n))!
    try file.read(into: buf)
    let sr = fmt.sampleRate
    let inL = buf.floatChannelData![0], inR = fmt.channelCount > 1 ? buf.floatChannelData![1] : inL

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
    engine.set(.playing, 1)

    let truth = annotatedChords(url.deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("annotation").appendingPathComponent(name.replacingOccurrences(of: "_mic", with: "") + ".jams"))
    let frames = 512
    var outL = [Float](repeating: 0, count: n), outR = outL
    var changes: [String] = []
    var last = ""
    var match = 0, counted = 0
    var f = 0
    while f < n {
        let k = min(frames, n - f)
        outL.withUnsafeMutableBufferPointer { l in outR.withUnsafeMutableBufferPointer { r in
            engine.render(frames: k, inputL: inL + f, inputR: inR + f, left: l.baseAddress! + f, right: r.baseAddress! + f,
                          hostTempo: nil, hostPlaying: nil)
        } }
        let t = Double(f) / sr
        let followed = engine.followedChord
        if followed != last { changes.append(String(format: "%.1f %@", t, followed)); last = followed }
        // Accuracy: after the first 4 s, the chord followed against the one played (root and major / minor).
        if t > 4, let c = truth.first(where: { $0.0 <= t && t < $0.1 }), let live = LiveChord(name: followed) {
            counted += 1
            if live.root == c.2 && live.minor == c.3 { match += 1 }
        }
        f += k
    }
    totalMatch += match; totalFrames += counted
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
if totalFrames > 0 { print(String(format: "ALL: follows the played chord %.0f %% of the time", Double(totalMatch) / Double(totalFrames) * 100)) }
