import Foundation

/// A chord for bass follow: pitch-class root (0 = C … 11 = B) and major/minor.
public struct LiveChord: Equatable, Sendable {
    public var root: Int       // 0…11
    public var minor: Bool
    public var confidence: Float

    public init(root: Int, minor: Bool = false, confidence: Float = 1) {
        self.root = ((root % 12) + 12) % 12
        self.minor = minor
        self.confidence = confidence
    }

    public var name: String {
        let n = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]
        return n[root] + (minor ? "m" : "")
    }

    /// Index in a chord profile: root + (minor ? 12 : 0).
    public var index: Int { root + (minor ? 12 : 0) }

    /// A chord name like "A", "F#m", "Bbm" (sharps or flats).
    public init?(name: String) {
        let roots = ["C": 0, "C#": 1, "Db": 1, "D": 2, "D#": 3, "Eb": 3, "E": 4, "F": 5, "F#": 6, "Gb": 6,
                     "G": 7, "G#": 8, "Ab": 8, "A": 9, "A#": 10, "Bb": 10, "B": 11]
        let minor = name.hasSuffix("m")
        guard let r = roots[minor ? String(name.dropLast()) : name] else { return nil }
        self.init(root: r, minor: minor)
    }

    /// song.json "chords" (chord name → share) as a chord profile; unknown names are left out.
    public static func profile(_ chords: [String: Float]) -> [Float] {
        var p = [Float](repeating: 0, count: 24)
        for (name, share) in chords { if let c = LiveChord(name: name) { p[c.index] += max(share, 0) } }
        return p.contains { $0 > 0 } ? p : []
    }

    /// A chord profile as song.json "chords": the chords it plays, by name, shares rounded to 3 places.
    public static func names(_ profile: [Float]) -> [String: Float] {
        var out: [String: Float] = [:]
        for i in 0..<min(profile.count, 24) where profile[i] > 0 {
            out[LiveChord(root: i % 12, minor: i >= 12).name] = (profile[i] * 1000).rounded() / 1000
        }
        return out
    }
}

/// When the bass is allowed to adopt a new live chord. The app always uses `.instant` (since 14.12.2026, no choice in
/// the UI or the plug-in's parameters); the beat grids stay for the tools (`SongFollowEval --grid`) and tests.
public enum ChordCommitGrid: Int, CaseIterable, Sendable {
    /// Every beat line (legacy / tight tracking).
    case everyBeat = 0
    /// Beats 1 and 3 in 4/4 (beat 1 only in 3/4) — kills mid-bar chatter. A chord the song plays a lot (song chord
    /// profile) may change on every beat. The default until 13.12.2026.
    case strongBeats = 1
    /// Downbeat only.
    case bar = 2
    /// The default: a chord that comes clearly (a clear strum, the chord the chart has now or next, MIDI) changes the
    /// bass the moment it is sure, and a note still sounding moves to it (the sequencer retunes it); any other on the
    /// next beat, where a slip of the detector has often been corrected already. The fastest Bass Follow.
    case instant = 3

    public var name: String {
        switch self {
        case .everyBeat: "Every Beat"
        case .strongBeats: "Strong Beats"
        case .bar: "Bar"
        case .instant: "Instant"
        }
    }
}

/// Shared harmony state for bass follow. MIDI and audio chord detect both set a pending
/// chord; the sequencer commits it on the harmonic grid so the bass does not jitter mid-bar.
final class ChordFollower: @unchecked Sendable {
    /// When false, transpose is 0 and MIDI chord notes are ignored for follow.
    var enabled = false
    /// Pitch class the written bass line is in (Bass & Drums demos = E = 4).
    var songRoot = 4
    /// Musical-time commit policy. Default: Instant (a clear change at once, any other on the next beat).
    var commitGrid: ChordCommitGrid = .instant
    /// Consecutive matching observations before audio may change `pending` (dual timescale).
    /// MIDI bypasses this and promotes immediately.
    var slowConfirmCount = 4

    private var noteCount = [UInt8](repeating: 0, count: 128)
    private var pcCount = [Int](repeating: 0, count: 12)
    private var pending: LiveChord?
    private var applied: LiveChord?
    /// Slow-path candidate waiting for confirmation before becoming pending.
    private var slowCandidate: LiveChord?
    private var slowCount = 0
    /// True once pending is trusted enough to commit on the next allowed beat.
    private var pendingReady = false
    /// Pending is a chord the song plays a lot (may commit on any beat under Strong Beats).
    private var pendingInSong = false
    // Prediction: after the bass changed on a predicted beat, the chord before it still sounds in the
    // detector for a moment (ignored for `graceBeats`), and a correction may commit on any beat.
    private var predictedFrom: LiveChord?
    private var graceBeats = 0
    private var correctionBeats = 0
    /// The chord the MIDI notes held make (nil = none).
    private(set) var midiChord: LiveChord?
    /// The applied chord came from the prediction (true) or from what was heard (tools: where changes come from).
    private(set) var appliedByPrediction = false
    /// Instant: a chord was applied between beats; the sequencer moves the notes still sounding to it.
    private var changedBetweenBeats = false
    /// Instant: the pending chord came clearly (a clear strum, the chart's chord, MIDI): it is taken at once; any other
    /// waits for the next beat, where a slip of the detector has often been corrected already.
    private var pendingClear = true
    /// Instant takes every chord at once, clear or not. PedalJam (16.12.2026, README "Speed"): on. Slow songs
    /// waited up to a beat for a chord played without a clear strum (picked, arpeggiated): on 48 slow GuitarSet comping
    /// takes the bass followed in 0.44 s instead of 0.68 s (median), with 4.2 instead of 3.9 wrong changes a minute.
    /// (PedalBeat: off; a melody played with the chords made more wrong changes there.)
    nonisolated(unsafe) static var instantTakesAll = true
    /// UI / tests: last applied chord name code (root + (minor?12:0)), or -1.
    private let published = Atomic<Int>(-1)

    var appliedChord: LiveChord? { applied }
    var pendingChord: LiveChord? { pending }

    /// Semitones to add to written bass MIDI notes (0 when follow is off).
    /// Nearest direction (−5…+6) so E→D is −2, not +10.
    var transpose: Int {
        guard enabled, let c = applied else { return 0 }
        let up = (c.root - songRoot + 12) % 12
        return up > 6 ? up - 12 : up
    }

    var displayName: String {
        guard enabled, let c = applied ?? pending else { return "—" }
        return c.name
    }

    /// Snapshot for the UI (-1 = none).
    var publishedChordCode: Int { published.load(ordering: .relaxed) }

    func reset() {
        for i in 0..<128 { noteCount[i] = 0 }
        for i in 0..<12 { pcCount[i] = 0 }
        pending = nil
        applied = nil
        pendingInSong = false
        predictedFrom = nil
        graceBeats = 0
        correctionBeats = 0
        midiChord = nil
        changedBetweenBeats = false
        slowCandidate = nil
        slowCount = 0
        pendingReady = false
        published.store(-1, ordering: .relaxed)
    }

    /// Audio path: fast observations feed a slow accumulator; only the slow path updates
    /// `pending`, so brief detector flickers never reach the bass commit stage.
    func setLiveChord(_ chord: LiveChord, inSong: Bool = false, clear: Bool = true) {
        if graceBeats > 0, let f = predictedFrom, f.root == chord.root, f.minor == chord.minor { return }
        // Refresh confidence while the pending chord is confirmed again.
        if let p = pending, p.root == chord.root, p.minor == chord.minor {
            pending = chord
            pendingInSong = inSong
            pendingReady = true
            slowCandidate = chord
            slowCount = max(slowCount, slowConfirmCount)
            return
        }

        let isFirst = pending == nil && applied == nil
        let threshold: Float = isFirst ? 0.35 : 0.55
        guard chord.confidence >= threshold else { return }

        if let s = slowCandidate, s.root == chord.root, s.minor == chord.minor {
            slowCount += 1
            slowCandidate = chord
        } else {
            slowCandidate = chord
            slowCount = 1
        }

        let need = isFirst ? 1 : max(1, slowConfirmCount)
        guard slowCount >= need else { return }

        pending = chord
        pendingReady = true
        pendingInSong = inSong
        pendingClear = clear
        commitInstantly()
    }

    /// Instant: the pending chord becomes the bass's chord now, not on a beat.
    private func commitInstantly() {
        guard commitGrid == .instant, enabled, let p = pending, applied != p, pendingClear || Self.instantTakesAll else { return }
        commit(p)
        changedBetweenBeats = true
    }

    /// Instant (sequencer, audio thread): true once after a chord was applied between beats.
    func takeChangeBetweenBeats() -> Bool {
        guard changedBetweenBeats else { return false }
        changedBetweenBeats = false
        return true
    }

    func noteOn(_ note: UInt8) {
        guard note < 128 else { return }
        if noteCount[Int(note)] == 0 { pcCount[Int(note) % 12] += 1 }
        noteCount[Int(note)] &+= 1
        recompute()
    }

    func noteOff(_ note: UInt8) {
        guard note < 128, noteCount[Int(note)] > 0 else { return }
        noteCount[Int(note)] &-= 1
        if noteCount[Int(note)] == 0 { pcCount[Int(note) % 12] -= 1 }
        recompute()
    }

    /// Call on each beat boundary while playing.
    /// - Parameters:
    ///   - beatInBar: 0-based beat index within the bar.
    ///   - beatsPerBar: usually 3 or 4 from `barTicks / beatTicks`.
    ///   - force: apply immediately (playback start / first lock), ignoring the grid.
    func applyQuantized(beatInBar: Int = 0, beatsPerBar: Int = 4, force: Bool = false) {
        if graceBeats > 0 { graceBeats -= 1 }
        if correctionBeats > 0 { correctionBeats -= 1 }
        guard enabled, let p = pending else { return }
        if applied == p {
            publish(p)
            return
        }
        if applied == nil || force {
            commit(p)
            return
        }
        guard pendingReady else { return }
        guard allowsCommit(beatInBar: beatInBar, beatsPerBar: max(1, beatsPerBar))
                || (commitGrid == .strongBeats && pendingInSong) || correctionBeats > 0 else { return }
        commit(p)
    }

    /// Whether this beat is an allowed harmonic change point for the current grid.
    func allowsCommit(beatInBar: Int, beatsPerBar: Int) -> Bool {
        let b = ((beatInBar % beatsPerBar) + beatsPerBar) % beatsPerBar
        switch commitGrid {
        case .everyBeat:
            return true
        case .strongBeats:
            if beatsPerBar <= 3 { return b == 0 }
            return b == 0 || b == beatsPerBar / 2
        case .bar:
            return b == 0
        case .instant:
            return true
        }
    }

    /// The prediction is sure the chart changes to `chord` on this beat: the bass changes now.
    func commitPredicted(_ chord: LiveChord) {
        guard enabled else { return }
        if let a = applied, a.root == chord.root, a.minor == chord.minor { return }
        predictedFrom = applied
        graceBeats = 2
        correctionBeats = 2
        pending = chord
        pendingReady = true
        pendingInSong = true
        commit(chord)
        appliedByPrediction = true
    }

    private func commit(_ chord: LiveChord) {
        applied = chord
        appliedByPrediction = false
        pendingReady = true
        publish(chord)
    }

    private func publish(_ chord: LiveChord) {
        published.store(chord.root + (chord.minor ? 12 : 0), ordering: .relaxed)
    }

    private func recompute() {
        // MIDI is authoritative: promote immediately (no slow confirm).
        midiChord = Self.detect(pcCount: pcCount)
        if let chord = midiChord {
            pending = chord
            pendingReady = true
            pendingInSong = false   // MIDI keeps the commit grid as set
            slowCandidate = chord
            slowCount = max(slowConfirmCount, 8)
            pendingClear = true
            commitInstantly()
        }
    }

    /// Major / minor template match, or the single sounding pitch class as root.
    static func detect(pcCount: [Int]) -> LiveChord? {
        let active = pcCount.indices.filter { pcCount[$0] > 0 }
        guard !active.isEmpty else { return nil }
        if active.count == 1 {
            return LiveChord(root: active[0], minor: false, confidence: 0.55)
        }
        var best: LiveChord?
        var bestScore = 0
        for root in 0..<12 {
            let maj = score(pcCount, root: root, intervals: [0, 4, 7])
            let min = score(pcCount, root: root, intervals: [0, 3, 7])
            if maj > bestScore { bestScore = maj; best = LiveChord(root: root, minor: false, confidence: Float(maj) / 3) }
            if min > bestScore { bestScore = min; best = LiveChord(root: root, minor: true, confidence: Float(min) / 3) }
        }
        guard let best, bestScore >= 2 else {
            // Fall back to lowest sounding pitch class (guitar often voices root low).
            let low = active.min()!
            return LiveChord(root: low, minor: false, confidence: 0.4)
        }
        return best
    }

    private static func score(_ pc: [Int], root: Int, intervals: [Int]) -> Int {
        intervals.reduce(0) { $0 + (pc[(root + $1) % 12] > 0 ? 1 : 0) }
    }

    /// A bass note moved from the chord it was played over (`BassChord`; nil: written on `songRoot`) to the
    /// applied chord, by the nearest way (−5…+6), keeping its degree in the chord's scale. Off, or before a chord
    /// was applied: as written.
    func followed(_ note: UInt8, chord written: BassChord? = nil) -> UInt8 {
        guard enabled, let c = applied else { return note }
        let from = written.map { Int($0.root) } ?? songRoot
        var up = ((c.root - from) % 12 + 12) % 12
        if up > 6 { up -= 12 }
        let n = Int(Self.transpose(note, by: up))
        let iv = ((Int(note) - from) % 12 + 12) % 12
        var shift = 0
        switch written?.quality {
        case .major? where c.minor:      // → Dorian: ♭3 and ♭7, the 6 stays
            if iv == 4 || iv == 11 { shift = -1 }
        case .minor? where !c.minor:     // → Mixolydian: 3 and 6, the ♭7 stays
            if iv == 3 || iv == 8 { shift = 1 }
        case .power?, nil:               // no third known: only a major third (a minor third may be a blue note)
            if c.minor && iv == 4 { shift = -1 }
        default: break                   // same quality: as written
        }
        return UInt8(min(max(n + shift, 0), 127))
    }

    static func transpose(_ note: UInt8, by semitones: Int) -> UInt8 {
        var n = Int(note) + semitones
        // Keep written bass lines in a playable register when nearest goes below E1.
        if semitones < 0, Int(note) >= 28, n < 28 { n += 12 }
        return UInt8(max(0, min(127, n)))
    }
}
