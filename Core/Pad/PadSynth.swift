import Foundation

// MARK: - Pads that follow the guitar (docs/pads.md)
//
// A pad under the guitar that takes the harmony PedalBeat plays (Bass Follow's chord, else the chord the song's bass
// line is written over, else the song's root) and moves with it so that the change can't be heard, even when it comes
// a little late:
// - notes both chords share stay; the others move one voice after another (`stagger`), never all at once;
// - a moving voice crossfades slowly (`morph`) into its new note, or glides there (sampled celli, small steps);
// - a chord that isn't sure (heard, not predicted) is taken only after it has held for `holdoff`, so a wrong guess
//   of the detector never reaches the pad, and its third (major / minor) comes in last: first a sus2 colour;
// - slow motion all the time (filter, detune drift, level flutter) and a long reverb tail hide the move.
// Synthesized sounds (no samples, no rights question) and the sampled Celli (a cello section bowed, from the
// "Cello Section" bass kit; long notes are bowed again with a crossfade).

/// The pads' sounds.
public enum PadSound: Int, CaseIterable, Sendable {
    case shimmer = 0, glass, cloud, warm, darkDrone, strings, celli, contrabass

    public static let count = PadSound.allCases.count

    public var name: String {
        switch self {
        case .shimmer: "Shimmer"
        case .glass: "Glass"
        case .cloud: "Cloud"
        case .warm: "Warm"
        case .darkDrone: "Dark Drone"
        case .strings: "Strings"
        case .celli: "Celli"
        case .contrabass: "Contrabass"
        }
    }

    /// One line for the menu.
    public var about: String {
        switch self {
        case .shimmer: "Bright and airy, an octave shimmer above, a long tail"
        case .glass: "Clear, bell-like, high above the guitar"
        case .cloud: "A wide, drifting cloud that breathes"
        case .warm: "A soft analog pad in the middle"
        case .darkDrone: "Low root and fifth, never a third"
        case .strings: "A synthesized string section"
        case .celli: "A cello section, bowed (the Cello Section kit)"
        case .contrabass: "A deep bowed contrabass, root and fifth (the Contrabass Arco kit)"
        }
    }

    /// The bass kit a sampled sound plays (nil: synthesized).
    public var kitID: String? {
        switch self {
        case .celli: "pedalbeat.cello-section"
        case .contrabass: "pedalbeat.contrabass-arco"
        default: nil
        }
    }
    public var isSampled: Bool { kitID != nil }

    var preset: PadPreset {
        switch self {
        case .shimmer:
            PadPreset(register: 55, voices: 5, saw: 0.35, tri: 0.25, sine: 0.4, detune: 9, cutoff: 3600, cutoffLFO: 0.35,
                      attack: 2.2, morph: 2.4, stagger: 0.55, drift: 5, shimmer: 0.32, flutter: 0.06, vibrato: 0,
                      reverbMix: 0.55, reverbTime: 0.93, damping: 0.25, thirds: true, holdoff: 0.45, level: 0.9)
        case .glass:
            PadPreset(register: 64, voices: 4, saw: 0.05, tri: 0.35, sine: 0.6, detune: 4, cutoff: 5200, cutoffLFO: 0.2,
                      attack: 1.6, morph: 1.8, stagger: 0.45, drift: 3, shimmer: 0.22, flutter: 0.04, vibrato: 0,
                      reverbMix: 0.5, reverbTime: 0.9, damping: 0.15, thirds: true, holdoff: 0.4, level: 0.75)
        case .cloud:
            PadPreset(register: 50, voices: 5, saw: 0.55, tri: 0.25, sine: 0.2, detune: 18, cutoff: 1900, cutoffLFO: 0.5,
                      attack: 3.0, morph: 3.2, stagger: 0.7, drift: 12, shimmer: 0.12, flutter: 0.22, vibrato: 0,
                      reverbMix: 0.6, reverbTime: 0.94, damping: 0.35, thirds: true, holdoff: 0.5, level: 1.15)
        case .warm:
            PadPreset(register: 48, voices: 4, saw: 0.6, tri: 0.2, sine: 0.2, detune: 7, cutoff: 1400, cutoffLFO: 0.25,
                      attack: 1.4, morph: 1.6, stagger: 0.35, drift: 4, shimmer: 0, flutter: 0.05, vibrato: 0,
                      reverbMix: 0.35, reverbTime: 0.86, damping: 0.4, thirds: true, holdoff: 0.35, level: 1.4)
        case .darkDrone:
            PadPreset(register: 36, voices: 3, saw: 0.45, tri: 0.25, sine: 0.3, detune: 6, cutoff: 900, cutoffLFO: 0.45,
                      attack: 3.5, morph: 3.0, stagger: 0.8, drift: 6, shimmer: 0, flutter: 0.08, vibrato: 0,
                      reverbMix: 0.45, reverbTime: 0.92, damping: 0.5, thirds: false, holdoff: 0.6, level: 1.95)
        case .strings:
            PadPreset(register: 48, voices: 5, saw: 0.85, tri: 0.1, sine: 0.05, detune: 11, cutoff: 2600, cutoffLFO: 0.15,
                      attack: 1.2, morph: 1.4, stagger: 0.4, drift: 3, shimmer: 0, flutter: 0.04, vibrato: 0.18,
                      reverbMix: 0.4, reverbTime: 0.88, damping: 0.3, thirds: true, holdoff: 0.35, level: 0.75)
        case .celli:
            PadPreset(register: 43, voices: 4, saw: 0, tri: 0, sine: 0, detune: 0, cutoff: 20000, cutoffLFO: 0,
                      attack: 1.3, morph: 1.5, stagger: 0.5, drift: 0, shimmer: 0, flutter: 0, vibrato: 0,
                      reverbMix: 0.35, reverbTime: 0.87, damping: 0.35, thirds: true, holdoff: 0.4, level: 4.8)
        case .contrabass:
            PadPreset(register: 31, voices: 3, saw: 0, tri: 0, sine: 0, detune: 0, cutoff: 20000, cutoffLFO: 0,
                      attack: 1.8, morph: 2.0, stagger: 0.7, drift: 0, shimmer: 0, flutter: 0, vibrato: 0,
                      reverbMix: 0.3, reverbTime: 0.86, damping: 0.45, thirds: false, holdoff: 0.5, level: 3.2)
        }
    }
}

/// What a pad sound is made of. Times in seconds, cutoff in Hz, detune and drift in cents.
struct PadPreset {
    /// Around this note the voicing's lowest voice (the root) sits.
    var register: Int
    var voices: Int
    var saw, tri, sine: Float
    var detune: Float
    var cutoff: Float
    /// Slow filter movement, as a share of the cutoff.
    var cutoffLFO: Float
    var attack: Float
    var morph: Float
    var stagger: Float
    var drift: Float
    /// An octave above, softly.
    var shimmer: Float
    /// Slow random level movement.
    var flutter: Float
    /// Vibrato depth in semitones (strings).
    var vibrato: Float
    var reverbMix: Float
    /// Reverb feedback (0…0.97): longer tail.
    var reverbTime: Float
    var damping: Float
    /// Thirds at all (a drone never plays one).
    var thirds: Bool
    var holdoff: Float
    var level: Float
}

/// The harmony the pads play: a root (pitch class), its quality, and whether it is sure (written, or predicted by
/// Bass Follow) or only heard.
public struct PadHarmony: Equatable, Sendable {
    public var root: Int
    public var quality: ChordStep.Quality
    public var sure: Bool
    public init(root: Int, quality: ChordStep.Quality, sure: Bool) {
        self.root = ((root % 12) + 12) % 12; self.quality = quality; self.sure = sure
    }
    func sameChord(_ o: PadHarmony) -> Bool { root == o.root && quality == o.quality }
}

/// The pad engine. All memory is allocated up front so `setHarmony`, `setPlaying` and `render` are audio-thread safe.
final class PadSynth {
    /// One sounding note: up to three detuned oscillators (synth) or a sample (celli), fading toward a target level.
    struct Partial {
        var active = false
        var note: Float = 60          // MIDI note (with a glide: the current pitch)
        var glideTo: Float = 60
        var glideRate: Float = 0      // semitones per sample
        var gain: Float = 0
        var target: Float = 0
        var rate: Float = 0           // level change per sample
        var delay = 0                 // samples before it starts moving to `target`
        var p0: Float = 0, p1: Float = 0, p2: Float = 0, p3: Float = 0   // oscillator phases (p3: shimmer)
        var zl1: Float = 0, zl2: Float = 0, zr1: Float = 0, zr2: Float = 0
        var lfo: Float = 0, lfoInc: Float = 0
        var drift: Float = 0, driftInc: Float = 0
        var flutter: Float = 1, flutterTo: Float = 1
        var age = 0
        // Sampled (celli).
        var start = 0, length = 0, root = 60
        var pos: Double = 0
        var sampleGain: Float = 0
        /// Bowed again (a crossfade into a new stroke) when this many samples are left.
        var rebowAt = 0
        var rebowed = false
    }

    static let partialCount = 20
    static let maxVoices = 5
    let partials: UnsafeMutablePointer<Partial>
    /// The voicing: per voice slot, its note (-1 none) and the partial playing it (-1 none).
    private let slotNote: UnsafeMutablePointer<Int>
    private let slotPartial: UnsafeMutablePointer<Int>
    /// A chord change's wanted pitch classes and new notes per slot (no allocation on the audio thread).
    private let want: UnsafeMutablePointer<Int>
    private let notes: UnsafeMutablePointer<Int>

    private var sampleRate: Float = 48000
    private(set) var sound: PadSound = .shimmer
    private var preset = PadSound.shimmer.preset

    // Harmony: the one sounding, one waiting for `holdoff`, and the third still to come.
    private var current: PadHarmony?
    /// Quick changes (PedalJam's default): every harmony is taken at once, with its third, and the voices move
    /// together in a short crossfade. Off: a heard chord waits `holdoff`, the voices move one by one, slowly.
    private var quick = false
    /// The crossfade of a voice moving to its new note.
    private var morphTime: Float { quick ? min(preset.morph, 0.3) : preset.morph }
    /// The harmony the pads have taken (tools: how late they follow).
    var takenHarmony: PadHarmony? { current }
    private var waiting: PadHarmony?
    private var waitingFrames = 0
    private var thirdIn = true
    private var thirdTimer = 0
    private var playing = false
    private var master: Float = 0
    private var masterTarget: Float = 0
    private var rng: UInt32 = 0x9E37_79B9

    // Sampled celli: the kit (raw bits of `LoadedBassKit.raw`, 0 = none).
    private(set) var sampleKitBits = 0
    private var sk: UnsafeMutablePointer<BassKitRaw>?

    // Reverb: eight delay lines (a feedback delay network with a Householder matrix) and a damping filter each.
    private static let lineCount = 8
    private static let baseLengths: [Int] = [2473, 2767, 3109, 3359, 3671, 3923, 4241, 4513]   // at 44.1 kHz
    private let lines: UnsafeMutablePointer<UnsafeMutablePointer<Float>>
    private let lineLength: UnsafeMutablePointer<Int>
    private let linePos: UnsafeMutablePointer<Int>
    private let lineDamp: UnsafeMutablePointer<Float>
    private static let maxLineLength = 4513 * 96000 / 44100 + 8

    /// Peak of the last `render` call (pre–master volume), for the meter.
    private(set) var lastPeak: Float = 0

    init() {
        partials = .allocate(capacity: Self.partialCount)
        partials.initialize(repeating: Partial(), count: Self.partialCount)
        slotNote = .allocate(capacity: Self.maxVoices); slotNote.initialize(repeating: -1, count: Self.maxVoices)
        slotPartial = .allocate(capacity: Self.maxVoices); slotPartial.initialize(repeating: -1, count: Self.maxVoices)
        want = .allocate(capacity: Self.maxVoices); want.initialize(repeating: 0, count: Self.maxVoices)
        notes = .allocate(capacity: Self.maxVoices); notes.initialize(repeating: -1, count: Self.maxVoices)
        lines = .allocate(capacity: Self.lineCount)
        for i in 0..<Self.lineCount {
            let l = UnsafeMutablePointer<Float>.allocate(capacity: Self.maxLineLength)
            l.initialize(repeating: 0, count: Self.maxLineLength)
            (lines + i).initialize(to: l)
        }
        lineLength = .allocate(capacity: Self.lineCount); lineLength.initialize(repeating: 1000, count: Self.lineCount)
        linePos = .allocate(capacity: Self.lineCount); linePos.initialize(repeating: 0, count: Self.lineCount)
        lineDamp = .allocate(capacity: Self.lineCount); lineDamp.initialize(repeating: 0, count: Self.lineCount)
        setSampleRate(48000)
    }

    deinit {
        partials.deallocate(); slotNote.deallocate(); slotPartial.deallocate(); want.deallocate(); notes.deallocate()
        for i in 0..<Self.lineCount { lines[i].deallocate() }
        lines.deallocate(); lineLength.deallocate(); linePos.deallocate(); lineDamp.deallocate()
    }

    func setSampleRate(_ sr: Double) {
        sampleRate = Float(sr)
        for i in 0..<Self.lineCount {
            lineLength[i] = min(Self.baseLengths[i] * Int(sr) / 44100, Self.maxLineLength - 1)
            linePos[i] = 0
        }
        reset()
    }

    func reset() {
        for i in 0..<Self.partialCount { partials[i].active = false }
        for i in 0..<Self.maxVoices { slotNote[i] = -1; slotPartial[i] = -1 }
        for i in 0..<Self.lineCount { lines[i].update(repeating: 0, count: Self.maxLineLength); lineDamp[i] = 0 }
        current = nil; waiting = nil; master = 0; masterTarget = 0; playing = false; lastPeak = 0
    }

    /// The sound (a change fades the old voices out and the new ones in with the next harmony).
    func setSound(_ s: PadSound) {
        guard s != sound else { return }
        sound = s
        preset = s.preset
        // Let what sounds fade out; the next harmony starts the new sound's voicing.
        for i in 0..<Self.partialCount where partials[i].active { fade(i, to: 0, seconds: 1.2, delay: 0) }
        for i in 0..<Self.maxVoices { slotNote[i] = -1; slotPartial[i] = -1 }
        if let c = current { current = nil; apply(c) }
    }

    func setSampleKit(bits: Int) {
        guard bits != sampleKitBits else { return }
        for i in 0..<Self.partialCount where partials[i].length > 0 { partials[i].active = false; partials[i].length = 0 }
        sampleKitBits = bits
        sk = UnsafeMutablePointer<BassKitRaw>(bitPattern: bits)
        if sound.isSampled {
            for i in 0..<Self.maxVoices { slotNote[i] = -1; slotPartial[i] = -1 }
            if let c = current { current = nil; apply(c) }
        }
    }

    /// The song plays (the pads fade in) or stops (they fade out; the tail rings on).
    func setPlaying(_ on: Bool) {
        guard on != playing else { return }
        playing = on
        masterTarget = on ? 1 : 0
    }

    /// Quick changes on or off (audio thread).
    func setQuick(_ on: Bool) { quick = on }

    /// The harmony now (each render chunk). A sure one is taken at once; one only heard after it held `holdoff`.
    func setHarmony(_ h: PadHarmony?, frames: Int) {
        guard let h else { waiting = nil; return }
        if let c = current, c.sameChord(h) {
            waiting = nil
            if !thirdIn && h.sure { thirdTimer = 0 }   // sure now: the third comes at once
            return
        }
        if h.sure || current == nil || quick {
            waiting = nil
            apply(h)
            return
        }
        if let w = waiting, w.sameChord(h) {
            waitingFrames += frames
            if Float(waitingFrames) >= preset.holdoff * sampleRate { waiting = nil; apply(h) }
        } else {
            waiting = h
            waitingFrames = frames
        }
    }

    // MARK: Voicing

    private func random() -> Float {
        rng = rng &* 1664525 &+ 1013904223
        return Float(rng >> 8) / Float(1 << 24)
    }

    /// Takes a harmony: the new notes per voice slot, common tones kept, the others moved to the nearest chord tone.
    private func apply(_ h: PadHarmony) {
        let thirdNow = preset.thirds && h.quality != .power && (h.sure || quick)
        current = h
        thirdIn = thirdNow || !preset.thirds || h.quality == .power
        thirdTimer = thirdIn ? 0 : Int(1.1 * sampleRate)
        revoice(h, third: thirdNow)
    }

    /// The chord's tones for the slots (pitch classes, the root first): root, fifth, then the colour (third or a
    /// ninth while the third waits), the octave, the fifth above.
    private func tones(_ h: PadHarmony, third: Bool) -> (count: Int, pcs: (Int, Int, Int, Int, Int)) {
        let r = h.root
        let colour = third ? (r + (h.quality == .minor ? 3 : 4)) % 12 : (r + 2) % 12
        let fifth = (r + 7) % 12
        let n = min(preset.voices, Self.maxVoices)
        if !preset.thirds { return (n, (r, fifth, r, fifth, r)) }
        return (n, (r, fifth, colour, r, fifth))
    }

    private func revoice(_ h: PadHarmony, third: Bool) {
        let (n, t) = tones(h, third: third)
        want[0] = t.0; want[1] = t.1; want[2] = t.2; want[3] = t.3; want[4] = t.4
        for s in 0..<Self.maxVoices { notes[s] = -1 }
        let reg = preset.register
        // The root: the bass voice, near the register (kept when it already plays that root).
        let prevRoot = slotNote[0]
        if prevRoot >= 0, prevRoot % 12 == want[0] { notes[0] = prevRoot } else { notes[0] = nearest(pc: want[0], to: prevRoot >= 0 ? prevRoot : reg, lo: reg - 6, hi: reg + 6) }
        // The other voices: each its tone, nearest to where that voice was (else stacked above the one below).
        for s in 1..<n {
            let prev = slotNote[s]
            let floor = notes[s - 1] + 2
            let anchor = prev >= 0 ? prev : notes[s - 1] + (s == 1 ? 7 : 5)
            var note = nearest(pc: want[s], to: anchor, lo: max(floor, reg + 2), hi: reg + 26)
            // A voice already on a chord tone that another slot doesn't need stays (common tone).
            if prev >= 0, prev >= floor, prev <= reg + 26, Self.contains(want, n, prev % 12), !Self.contains(notes, s, prev) { note = prev }
            notes[s] = note
        }
        // Move: the slots whose note changes, one after another.
        var moved = 0
        for s in 0..<n {
            let old = slotNote[s], new = notes[s]
            if old == new, slotPartial[s] >= 0 { continue }
            let delay = Int(Float(moved) * preset.stagger * (quick ? 0.1 : 1) * sampleRate * (0.8 + 0.4 * random()))
            moved += 1
            startNote(slot: s, note: new, from: old, delay: delay)
        }
        // Slots this sound doesn't use any more fade out.
        for s in n..<Self.maxVoices where slotPartial[s] >= 0 {
            fade(slotPartial[s], to: 0, seconds: morphTime, delay: 0)
            slotPartial[s] = -1; slotNote[s] = -1
        }
    }

    private static func contains(_ a: UnsafeMutablePointer<Int>, _ n: Int, _ v: Int) -> Bool {
        for i in 0..<n where a[i] == v { return true }
        return false
    }

    /// The note of pitch class `pc` nearest to `to`, inside `lo…hi` when one is.
    private func nearest(pc: Int, to: Int, lo: Int, hi: Int) -> Int {
        var best = -1, dist = Int.max
        var n = max(lo, 0)
        while n <= hi {
            if n % 12 == pc, abs(n - to) < dist { best = n; dist = abs(n - to) }
            n += 1
        }
        if best >= 0 { return best }
        let base = to - ((to % 12) - pc)
        return base
    }

    /// A slot's new note: the old partial fades out (or glides there), a new one fades in, `delay` samples from now.
    private func startNote(slot s: Int, note: Int, from old: Int, delay: Int) {
        let oldPartial = slotPartial[s]
        // Celli: a step of a tone or less glides (a finger sliding), a bigger one is a new bow that swells in.
        if sound.isSampled, oldPartial >= 0, old >= 0, abs(note - old) <= 2, partials[oldPartial].active,
           partials[oldPartial].target > 0 {
            var p = partials[oldPartial]
            p.glideTo = Float(note)
            p.glideRate = Float(abs(note - old)) / max(0.35 * sampleRate, 1)
            partials[oldPartial] = p
            slotNote[s] = note
            return
        }
        if oldPartial >= 0 { fade(oldPartial, to: 0, seconds: morphTime, delay: delay) }
        let i = freePartial()
        var p = Partial()
        p.active = true
        p.note = Float(note); p.glideTo = Float(note)
        p.gain = 0
        p.delay = delay
        p.target = 1
        p.rate = 1 / max((old < 0 ? preset.attack : morphTime) * sampleRate, 1)
        p.p0 = random(); p.p1 = random(); p.p2 = random(); p.p3 = random()
        p.lfo = random(); p.lfoInc = (0.05 + 0.08 * random()) / sampleRate
        p.drift = random(); p.driftInc = (0.03 + 0.05 * random()) / sampleRate
        if sound.isSampled, let k = sk, !startSample(&p, kit: k, note: note) { return }
        partials[i] = p
        slotPartial[s] = i
        slotNote[s] = note
    }

    /// A cello stroke for `note`: the nearest sustained zone (soft layer), pitched there.
    private func startSample(_ p: inout Partial, kit k: UnsafeMutablePointer<BassKitRaw>, note: Int) -> Bool {
        let zs = k.pointee.sets[BassKitRaw.sustain]
        guard zs.count > 0 else { return false }
        let z = Int(zs.noteZone[min(max(note, 0), 127)])
        guard z >= 0 else { return false }
        let first = Int(zs.firstLayer[z])
        let layer = k.pointee.layers[first]          // the soft layer: a pad, not a solo
        let r = k.pointee.regions[layer.first + Int(random() * Float(max(layer.count, 1))) % max(layer.count, 1)]
        p.start = r.start; p.length = r.length; p.root = Int(zs.roots[z])
        p.sampleGain = r.gain
        // Start a little into the stroke now and then, so two strokes of a note don't begin alike.
        p.pos = Double(Int(random() * 0.05 * Float(k.pointee.sampleRate)))
        p.rebowAt = Int(Float(k.pointee.sampleRate) * (preset.morph + 0.6 + 0.8 * random()))
        p.rebowed = false
        return true
    }

    private func fade(_ i: Int, to target: Float, seconds: Float, delay: Int) {
        partials[i].target = target
        partials[i].rate = 1 / max(seconds * sampleRate, 1)
        partials[i].delay = max(delay, 0)
    }

    /// A free partial, else the quietest fading one.
    private func freePartial() -> Int {
        for i in 0..<Self.partialCount where !partials[i].active { return i }
        var best = 0, level = Float.greatestFiniteMagnitude
        for i in 0..<Self.partialCount where partials[i].target == 0 && partials[i].gain < level {
            best = i; level = partials[i].gain
        }
        if level == .greatestFiniteMagnitude {
            for i in 0..<Self.partialCount where partials[i].gain < level { best = i; level = partials[i].gain }
        }
        return best
    }

    // MARK: Render

    @inline(__always) private func saw(_ ph: Float, _ dt: Float) -> Float {
        var v = 2 * ph - 1
        // PolyBLEP: no aliasing whistle on high notes.
        if ph < dt { let t = ph / dt; v -= t + t - t * t - 1 }
        else if ph > 1 - dt { let t = (ph - 1) / dt; v -= t * t + t + t + 1 }
        return v
    }

    @inline(__always) private func tri(_ ph: Float) -> Float { 4 * abs(ph - 0.5) - 1 }

    /// Adds the pads to `left` / `right` at `gain`.
    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int, gain: Float) {
        let sr = sampleRate
        let pr = preset
        // The third, which tells major from minor, comes last.
        if !thirdIn, let c = current {
            thirdTimer -= frames
            if thirdTimer <= 0 { thirdIn = true; revoice(c, third: true) }
        }
        let masterRate = 1 / ((masterTarget > master ? max(pr.attack, 0.5) : 3.5) * sr)
        let shimmer = pr.shimmer
        let detune = pr.detune / 1200
        let twoPi = 2 * Float.pi
        var peak: Float = 0
        let k = sk
        let sampled = sound.isSampled
        let reverbIn = pr.reverbMix
        let fb = min(max(pr.reverbTime, 0), 0.97)
        let damp = pr.damping
        let n = Self.lineCount

        for f in 0..<frames {
            if master < masterTarget { master = min(master + masterRate, masterTarget) }
            else if master > masterTarget { master = max(master - masterRate, masterTarget) }
            var dl: Float = 0, dr: Float = 0
            for i in 0..<Self.partialCount where partials[i].active {
                var p = partials[i]
                if p.delay > 0 { p.delay -= 1 }
                else if p.gain < p.target { p.gain = min(p.gain + p.rate, p.target) }
                else if p.gain > p.target { p.gain = max(p.gain - p.rate, p.target) }
                if p.gain <= 0 && p.target <= 0 && p.delay == 0 { p.active = false; partials[i] = p; continue }
                if p.note != p.glideTo {
                    p.note = p.note < p.glideTo ? min(p.note + p.glideRate, p.glideTo) : max(p.note - p.glideRate, p.glideTo)
                }
                p.age += 1
                // Gain curve: equal power for the crossfades.
                let g = sinf(min(p.gain, 1) * 0.5 * Float.pi)
                if sampled {
                    guard let k, p.length > 0 else { p.active = false; partials[i] = p; continue }
                    let step = Double(powf(2, (p.note - Float(p.root)) / 12)) * k.pointee.sampleRate / Double(sr)
                    let idx = Int(p.pos)
                    if idx + 1 >= p.length { p.active = false; partials[i] = p; continue }
                    let frac = Float(p.pos - Double(idx))
                    // Interleaved stereo frames, as the bass kits.
                    let au = k.pointee.audio, a = (p.start + idx) * 2, b = a + 2
                    let amp = p.sampleGain * g / 32768
                    dl += (Float(au[a]) + (Float(au[b]) - Float(au[a])) * frac) * amp
                    dr += (Float(au[a + 1]) + (Float(au[b + 1]) - Float(au[a + 1])) * frac) * amp
                    p.pos += step
                    // Bow again before the stroke ends: a new partial on this note swells in, this one fades.
                    if !p.rebowed, p.target > 0, p.length - Int(p.pos) < p.rebowAt {
                        p.rebowed = true
                        partials[i] = p
                        rebow(i)
                        p = partials[i]
                    }
                } else {
                    // Pitch with a slow drift (and vibrato for strings).
                    p.drift += p.driftInc; if p.drift >= 1 { p.drift -= 1 }
                    p.lfo += p.lfoInc; if p.lfo >= 1 { p.lfo -= 1 }
                    let driftS = sinf(twoPi * p.drift) * pr.drift / 1200
                    let vib = pr.vibrato > 0 ? sinf(twoPi * Float(p.age) * 5.2 / sr) * pr.vibrato / 12 * min(Float(p.age) / sr, 1) : 0
                    let hz = 440 * powf(2, (p.note - 69) / 12 + driftS + vib)
                    let i0 = hz * powf(2, -detune) / sr, i1 = hz / sr, i2 = hz * powf(2, detune) / sr
                    p.p0 += i0; if p.p0 >= 1 { p.p0 -= 1 }
                    p.p1 += i1; if p.p1 >= 1 { p.p1 -= 1 }
                    p.p2 += i2; if p.p2 >= 1 { p.p2 -= 1 }
                    func osc(_ ph: Float, _ dt: Float) -> Float {
                        pr.saw * saw(ph, dt) + pr.tri * tri(ph) + pr.sine * sinf(twoPi * ph)
                    }
                    let o0 = osc(p.p0, i0), o1 = osc(p.p1, i1), o2 = osc(p.p2, i2)
                    var l = o0 * 0.75 + o1 * 0.5 + o2 * 0.25
                    var r = o0 * 0.25 + o1 * 0.5 + o2 * 0.75
                    if shimmer > 0 {
                        p.p3 += 2 * i1; if p.p3 >= 1 { p.p3 -= 1 }
                        let sh = sinf(twoPi * p.p3) * shimmer * (0.5 + 0.5 * sinf(twoPi * p.lfo * 1.7))
                        l += sh; r += sh
                    }
                    // Level flutter: a slow random walk.
                    if pr.flutter > 0 {
                        if p.age % 2048 == 0 { p.flutterTo = 1 - pr.flutter * random() }
                        p.flutter += (p.flutterTo - p.flutter) * 0.0005
                    }
                    // Two-pole low-pass, its cutoff moving slowly; the higher the note, a little brighter.
                    let cut = min(pr.cutoff * (1 + pr.cutoffLFO * sinf(twoPi * p.lfo)) * (0.8 + hz / 2000), sr * 0.45)
                    let c = 1 - expf(-twoPi * cut / sr)
                    p.zl1 += c * (l - p.zl1); p.zl2 += c * (p.zl1 - p.zl2)
                    p.zr1 += c * (r - p.zr1); p.zr2 += c * (p.zr1 - p.zr2)
                    let amp = g * p.flutter * 0.16
                    dl += p.zl2 * amp; dr += p.zr2 * amp
                }
                partials[i] = p
            }
            dl *= pr.level * master; dr *= pr.level * master

            // Reverb: the lines' outputs, mixed (Householder) and fed back through their damping.
            var outs: (Float, Float, Float, Float, Float, Float, Float, Float) = (0, 0, 0, 0, 0, 0, 0, 0)
            withUnsafeMutableBytes(of: &outs) { raw in
                let o = raw.baseAddress!.assumingMemoryBound(to: Float.self)
                var sum: Float = 0
                for j in 0..<n { o[j] = lines[j][linePos[j]]; sum += o[j] }
                let h = sum * 2 / Float(n)
                var wl: Float = 0, wr: Float = 0
                for j in 0..<n {
                    let y = o[j] - h
                    lineDamp[j] += (1 - damp) * (y - lineDamp[j])
                    let input = (j & 1 == 0 ? dl : dr) * 0.35
                    lines[j][linePos[j]] = lineDamp[j] * fb + input
                    linePos[j] += 1; if linePos[j] >= lineLength[j] { linePos[j] = 0 }
                    if j & 1 == 0 { wl += o[j] } else { wr += o[j] }
                }
                let wet = reverbIn * 0.5
                let outL = (dl * (1 - reverbIn * 0.4) + wl * wet) * gain
                let outR = (dr * (1 - reverbIn * 0.4) + wr * wet) * gain
                left[f] += outL; right[f] += outR
                peak = max(peak, abs(outL), abs(outR))
            }
        }
        lastPeak = peak
    }

    /// The celli's long notes: before a stroke ends, a new one on the same note swells in and this one fades.
    private func rebow(_ i: Int) {
        guard let k = sk else { return }
        var slot = -1
        for s in 0..<Self.maxVoices where slotPartial[s] == i { slot = s }
        guard slot >= 0 else { return }
        let note = Int(partials[i].glideTo.rounded())
        let j = freePartial()
        guard j != i else { return }
        var p = Partial()
        p.active = true
        p.note = Float(note); p.glideTo = Float(note)
        p.target = 1
        p.rate = 1 / max(preset.morph * sampleRate, 1)
        guard startSample(&p, kit: k, note: note) else { return }
        partials[j] = p
        fade(i, to: 0, seconds: preset.morph, delay: 0)
        slotPartial[slot] = j
    }
}
