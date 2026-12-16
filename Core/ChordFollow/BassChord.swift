import Foundation

// Copied from PedalBeat (Core/SongStore.swift), without the song store and the bass line files.


/// The chord a bass note was played over. Lines cut from a song (`MIDISongSplitter`) keep the notes as the song
/// plays them, each with the song's chord on its beat; Bass Follow moves a note from that chord to the one played
/// live, keeping its degree (like iBassist): over a chord of the same quality nothing changes (a dominant's ♭7 and
/// a Dorian 6 stay), a major-chord note over a minor chord plays Dorian (♭3, ♭7), a minor-chord note over a major
/// chord Mixolydian (3, 6); notes outside the chord's scale keep their interval. Notes without a chord (generated
/// lines, the beats' lines) are written on the song's root (`SongData.bassRootPitchClass`), quality unknown.
public struct BassChord: Sendable, Equatable {
    public var root: UInt8                 // pitch class 0…11
    public var quality: ChordStep.Quality  // power: no third (a power chord, or not known)

    public init(root: Int, quality: ChordStep.Quality) {
        self.root = UInt8(((root % 12) + 12) % 12)
        self.quality = quality
    }

    /// "A", "Am", "A5" (song.json "bassChords").
    public var name: String {
        let base = LiveChord(root: Int(root)).name
        switch quality {
        case .major: return base
        case .minor: return base + "m"
        case .power: return base + "5"
        }
    }

    public init?(name: String) {
        var n = name
        let power = n.hasSuffix("5")
        if power { n.removeLast() }
        guard let c = LiveChord(name: n) else { return nil }
        self.init(root: c.root, quality: power ? .power : (c.minor ? .minor : .major))
    }

    /// The song pack's byte: root + 12 × quality, 255 = none.
    static func code(_ c: BassChord?) -> UInt8 { c.map { $0.root + 12 * $0.quality.rawValue } ?? 255 }
    init?(code: UInt8) {
        guard code < 36, let q = ChordStep.Quality(rawValue: code / 12) else { return nil }
        self.init(root: Int(code % 12), quality: q)
    }
}
