import Foundation

/// What Bass Follow listens for in the song shown: its chords (from the original MIDI, most played
/// first) in the key the player plays in, and that key's root.
struct SongChords {
    /// Pitch class of the song's written key, and whether it is minor.
    let tonic: Int
    let minorKey: Bool
    /// Semitones the player is above the written key.
    let shift: Int
    /// The chord names in the player's key, most played first.
    let chords: [String]

    /// PedalJam: from a chord profile (24 shares, root + 12 for minor) and the key's root, no song store.
    init?(profile: [Float], tonic root: Int, shift: Int) {
        guard profile.count >= 24 else { return nil }
        tonic = ((root % 12) + 12) % 12
        minorKey = profile[tonic + 12] > profile[tonic]
        self.shift = ((shift % 12) + 12) % 12
        chords = profile.indices
            .filter { profile[$0] >= 0.08 }
            .sorted { profile[$0] > profile[$1] }
            .prefix(8)
            .map { (i: Int) -> String in LiveChord(root: i % 12 + ((shift % 12) + 12) % 12, minor: i >= 12).name }
    }

    var songKey: String { LiveChord(root: tonic, minor: minorKey).name }
    var playedKey: String { LiveChord(root: tonic + shift, minor: minorKey).name }
}

/// One step of a part's chord progression: a chord held for `beats` song beats (laneextract reads them
/// from the original MIDI, in order, from the start of the sections where the part's groove plays).
public struct ChordStep: Sendable, Equatable {
    /// Pitch class, -1 = no chord.
    public var root: Int8
    public var quality: Quality
    public var beats: UInt8

    public enum Quality: UInt8, Sendable { case major = 0, minor, power }

    public init(root: Int, quality: Quality, beats: Int) {
        self.root = Int8(root < 0 ? -1 : root % 12)
        self.quality = quality
        self.beats = UInt8(min(max(beats, 1), 255))
    }

    /// "Bm", "F#", "E5" (power chord), "N" (none).
    public var name: String {
        guard root >= 0 else { return "N" }
        let base = LiveChord(root: Int(root)).name
        switch quality {
        case .major: return base
        case .minor: return base + "m"
        case .power: return base + "5"
        }
    }

    /// A progression as song.json writes it: "Bm:4 F#:2 E5:2 N:4" (chord:beats); bad steps are left out.
    public static func parse(_ text: String) -> [ChordStep] {
        text.split(separator: " ").compactMap { item in
            let f = item.split(separator: ":")
            guard f.count == 2, let beats = Int(f[1]), beats > 0 else { return nil }
            var name = String(f[0])
            if name == "N" { return ChordStep(root: -1, quality: .major, beats: beats) }
            let power = name.hasSuffix("5")
            if power { name.removeLast() }
            guard let c = LiveChord(name: name) else { return nil }
            return ChordStep(root: c.root, quality: power ? .power : (c.minor ? .minor : .major), beats: beats)
        }
    }

    public static func encode(_ steps: [ChordStep]) -> String {
        steps.map { "\($0.name):\($0.beats)" }.joined(separator: " ")
    }
}

/// One section of a song's form (laneextract, from the original MIDI): its name ("Verse 2"), the part
/// whose groove plays there (-1 = none found) and its chords in order with their lengths in beats.
public struct SongSection: Sendable, Equatable {
    public var name: String
    public var part: Int
    public var chords: [ChordStep]
    public init(name: String, part: Int = -1, chords: [ChordStep]) { self.name = name; self.part = part; self.chords = chords }
    /// Length in beats.
    public var beats: Int { chords.reduce(0) { $0 + Int($1.beats) } }
}
