import Foundation

// MARK: - Sampled bass kits (.pbkit, category "bass")
//
// The same file format as the drum kits (`KitFile`): one Apple Lossless stream and a manifest whose `drums` keys
// are articulation + zone: "n<note>" sustained notes, "s<note>" staccato, "g<note>" ghost notes, "r<note>"
// release noises (the zone's sounding MIDI note), "x<i>" string / body noises. Built by Tools/KitBuilder from
// open-licensed SFZ libraries (pedalbeat-data/bass-src). `BassSynth` plays them: each zone pitched to the notes
// around it, the articulation by the note's length and velocity, release noises at a note's end, string noises
// on big position shifts, and slides between legato notes (no sample: the sounding note glides to the next).

extension KitManifest {
    /// A sampled bass kit for the bass track, not a drum or percussion kit.
    public var isBass: Bool { category == "bass" }
    /// A drum kit (not a percussion-only or bass kit).
    public var isDrumKit: Bool { !isPercussionOnly && !isBass }
}

/// A bass articulation's zones: sorted by root, with a note → zone table.
struct BassZoneSet {
    var roots: UnsafeMutablePointer<Int32>     // zone root (sounding MIDI note); noises: their number
    var firstLayer: UnsafeMutablePointer<Int32>
    var layerCount: UnsafeMutablePointer<Int32>
    var count: Int
    var noteZone: UnsafeMutablePointer<Int16>  // 128 entries: the nearest zone (lower one on a tie)
}

/// Plain pointers for the audio thread (no retain / release).
struct BassKitRaw {
    var audio: UnsafeMutablePointer<Int16>
    var frames: Int
    var sampleRate: Double
    var layers: UnsafeMutablePointer<SLayer>
    var regions: UnsafeMutablePointer<SRegion>
    /// Sustained, staccato, ghost, release, noise (count 0 when the kit has none).
    var sets: UnsafeMutablePointer<BassZoneSet>
    static let sustain = 0, staccato = 1, ghost = 2, release = 3, noise = 4, setCount = 5
    static let prefixes: [Character] = ["n", "s", "g", "r", "x"]
}

/// Owns a loaded bass kit's memory. Freed only after the audio thread has left it (`KitManager.reclaim`).
public final class LoadedBassKit: @unchecked Sendable {
    public let manifest: KitManifest
    let raw: UnsafeMutablePointer<BassKitRaw>
    private let audio: UnsafeMutableBufferPointer<Int16>
    var bits: Int { Int(bitPattern: raw) }
    public var memoryBytes: Int { audio.count * 2 }

    public init(url: URL) throws {
        let m = try KitFile.readManifest(url: url)
        guard m.isBass else { throw KitFileError.badManifest("not a bass kit") }
        manifest = m
        audio = try KitFile.readAudio(url: url, manifest: m)
        var layers: [SLayer] = [], regions: [SRegion] = []
        var sets: [(roots: [Int32], first: [Int32], count: [Int32])] = Array(repeating: ([], [], []), count: BassKitRaw.setCount)
        for (s, prefix) in BassKitRaw.prefixes.enumerated() {
            let zones = m.drums.compactMap { key, map -> (Int, KitManifest.DrumMap)? in
                guard key.first == prefix, let n = Int(key.dropFirst()) else { return nil }
                return (n, map)
            }.sorted { $0.0 < $1.0 }
            for (root, map) in zones {
                let first = layers.count
                for l in map.layers.sorted(by: { $0.hiVelocity < $1.hiVelocity }) {
                    let valid = l.regions.filter { $0.start >= 0 && $0.length > 4 && $0.start + $0.length <= m.frames }
                    guard !valid.isEmpty else { continue }
                    layers.append(SLayer(hiVel: Float(min(max(l.hiVelocity, 1), 127)), first: regions.count, count: valid.count))
                    regions += valid.map { SRegion(start: $0.start, length: $0.length, gain: $0.gain * map.volume) }
                }
                guard layers.count > first else { continue }
                sets[s].roots.append(Int32(root)); sets[s].first.append(Int32(first)); sets[s].count.append(Int32(layers.count - first))
            }
        }
        guard !sets[BassKitRaw.sustain].roots.isEmpty else { audio.deallocate(); throw KitFileError.badManifest("no sustained notes") }
        let lp = UnsafeMutablePointer<SLayer>.allocate(capacity: layers.count); lp.initialize(from: layers, count: layers.count)
        let rp = UnsafeMutablePointer<SRegion>.allocate(capacity: regions.count); rp.initialize(from: regions, count: regions.count)
        let sp = UnsafeMutablePointer<BassZoneSet>.allocate(capacity: BassKitRaw.setCount)
        for (i, s) in sets.enumerated() {
            let n = s.roots.count
            let roots = UnsafeMutablePointer<Int32>.allocate(capacity: max(n, 1)); roots.initialize(from: s.roots, count: n)
            let first = UnsafeMutablePointer<Int32>.allocate(capacity: max(n, 1)); first.initialize(from: s.first, count: n)
            let count = UnsafeMutablePointer<Int32>.allocate(capacity: max(n, 1)); count.initialize(from: s.count, count: n)
            let table = UnsafeMutablePointer<Int16>.allocate(capacity: 128)
            for note in 0..<128 {
                var best = -1, dist = Int.max
                for z in 0..<n where abs(Int(s.roots[z]) - note) < dist { best = z; dist = abs(Int(s.roots[z]) - note) }
                (table + note).initialize(to: Int16(best))
            }
            (sp + i).initialize(to: BassZoneSet(roots: roots, firstLayer: first, layerCount: count, count: n, noteZone: table))
        }
        raw = .allocate(capacity: 1)
        raw.initialize(to: BassKitRaw(audio: audio.baseAddress!, frames: m.frames, sampleRate: m.sampleRate,
                                      layers: lp, regions: rp, sets: sp))
    }

    deinit {
        let r = raw.pointee
        for i in 0..<BassKitRaw.setCount {
            let s = r.sets[i]
            s.roots.deallocate(); s.firstLayer.deallocate(); s.layerCount.deallocate(); s.noteZone.deallocate()
        }
        r.sets.deallocate(); r.layers.deallocate(); r.regions.deallocate()
        raw.deallocate()
        audio.deallocate()
    }
}
