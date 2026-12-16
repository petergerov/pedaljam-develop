import Foundation

/// Built-in bass tones (synth kits). Same note stream; pick the character that fits the song.
public enum BassKit: Int, CaseIterable, Sendable {
    /// The synthesized basses are off for now (03.12.2026, like the synth drum kits): not in the Bass Kit menu while a
    /// sampled bass is there (Electric Bass is built in). They still play for a project that has one selected.
    public static let offered = false

    case upright = 0
    case electricBallad
    case acoustic
    case electricJazz

    public static let count = BassKit.allCases.count

    public var name: String {
        switch self {
        case .upright: "Acoustic Upright Bass"
        case .electricBallad: "Electric Ballad Bass"
        case .acoustic: "Acoustic Bass"
        case .electricJazz: "Electric Jazz Bass"
        }
    }

    /// Wave mixes and envelope times that define the kit.
    fileprivate var tone: Tone {
        switch self {
        case .upright:
            // Warm double bass: fundamental-heavy, soft finger, woody body, dark.
            Tone(sine: 0.72, saw: 0.12, square: 0.0, sub: 0.28,
                 attack: 0.012, decay: 5.5, release: 0.22, pluck: 0.14,
                 baseCut: 0.55, pluckCut: 0.45, drive: 0.08, noise: 0.18, body: 0.22)
        case .electricBallad:
            // Round fretted electric: smooth, dark, long, almost pad-like sustain.
            Tone(sine: 0.55, saw: 0.35, square: 0.0, sub: 0.2,
                 attack: 0.018, decay: 8.0, release: 0.28, pluck: 0.2,
                 baseCut: 0.5, pluckCut: 0.35, drive: 0.12, noise: 0.04, body: 0.06)
        case .acoustic:
            // Fretted acoustic: clearer mid, stronger pluck, shorter bloom.
            Tone(sine: 0.4, saw: 0.4, square: 0.08, sub: 0.15,
                 attack: 0.005, decay: 4.0, release: 0.14, pluck: 0.07,
                 baseCut: 0.75, pluckCut: 0.9, drive: 0.15, noise: 0.28, body: 0.12)
        case .electricJazz:
            // Jazz/P-bass growl: mid punch, pulse edge, snappy attack.
            Tone(sine: 0.25, saw: 0.35, square: 0.4, sub: 0.18,
                 attack: 0.003, decay: 5.0, release: 0.1, pluck: 0.055,
                 baseCut: 0.95, pluckCut: 1.15, drive: 0.35, noise: 0.1, body: 0.04)
        }
    }

    fileprivate struct Tone {
        var sine, saw, square, sub: Float
        var attack, decay, release, pluck: Float   // seconds
        var baseCut, pluckCut: Float               // multipliers on the default Hz curves
        var drive, noise, body: Float
    }
}

/// The bass track's sound: a synth bass (four characters, `BassKit`) or a sampled bass kit (`LoadedBassKit`).
/// Lightly polyphonic; new notes cut earlier ones like a bassist muting the last string. All memory is allocated
/// up front so `noteOn`, `allNotesOff` and `render` stay audio-thread safe.
///
/// A sampled kit plays like a bassist: staccato or ghost samples for short notes, a release noise when a finger
/// lets go, a string noise on big position shifts, and slides: a legato note a few semitones away is reached by
/// gliding the sounding string there (no new attack), and now and then a note after a rest slides in from below.
final class BassSynth {
    struct Voice {
        var active = false
        var delay = 0
        var hold = 0
        var releasing = false
        var age = 0
        var phase: Float = 0, inc: Float = 0
        var bodyPhase: Float = 0, bodyInc: Float = 0
        var amp: Float = 0
        var att: Float = 0
        var env: Float = 1
        var pluck: Float = 1
        var noiseEnv: Float = 0
        var baseCut: Float = 0, pluckCut: Float = 0
        var z1: Float = 0, z2: Float = 0
        var sine: Float = 0.5, saw: Float = 0.5, square: Float = 0, sub: Float = 0
        var drive: Float = 0, body: Float = 0
        var noiseAmt: Float = 0
        // Sampled kit.
        var sampled = false
        /// A release or string noise: not a note (never cut, slid or followed by a release noise).
        var isNoise = false
        var note: UInt8 = 0
        var velocity: Float = 0
        var root = 0                 // the zone's sounding note (pitch reference)
        var start = 0, length = 0    // region in the kit's audio (frames)
        var pos: Double = 0, step: Double = 1
        var gain: Float = 0
        /// Slide: in `glideIn` frames the step moves to `glideTo` over `glideLeft` frames.
        var glideIn = -1, glideLeft = 0
        var glideFactor: Double = 1, glideTo: Double = 1
        /// Release noise when the hold ends (0 = none).
        var releaseNoise: Float = 0
    }

    static let voiceCount = 6
    let voices: UnsafeMutablePointer<Voice>
    private var sampleRate: Float = 44100
    private var attackInc: Float = 0, decayCoef: Float = 1, releaseCoef: Float = 0, pluckCoef: Float = 0
    private var noiseCoef: Float = 0
    /// Sampled notes: a finger damping the string.
    private var sampledReleaseCoef: Float = 0
    private var noiseState: UInt32 = 0xA5A5_1234
    private var rng: UInt32 = 0x1234_5678
    private var rrCounter = 0
    /// Peak of the last `render` call (pre–master volume), for the mixer meter.
    private(set) var lastPeak: Float = 0
    private(set) var kit: BassKit = .electricJazz
    /// The sampled kit in use (raw bits of `LoadedBassKit.raw`, 0 = the synth plays).
    private(set) var sampleKitBits = 0
    private var sk: UnsafeMutablePointer<BassKitRaw>?
    /// Sampled kit: the last note started and when it ends (frames from the start of the current render call).
    private var lastNote: Int = -1

    init() {
        voices = .allocate(capacity: BassSynth.voiceCount)
        voices.initialize(repeating: Voice(), count: BassSynth.voiceCount)
        setKit(.electricJazz)
        setSampleRate(44100)
    }

    deinit { voices.deinitialize(count: BassSynth.voiceCount); voices.deallocate() }

    func setKit(_ k: BassKit) {
        kit = k
        applyEnvelopeTimes()
    }

    /// Audio thread, at the start of a render call: plays a sampled kit (0 = the synth). Voices of the old kit stop.
    func setSampleKit(bits: Int) {
        guard bits != sampleKitBits else { return }
        for i in 0..<BassSynth.voiceCount where voices[i].sampled { voices[i].active = false }
        sampleKitBits = bits
        sk = UnsafeMutablePointer<BassKitRaw>(bitPattern: bits)
    }

    func setSampleRate(_ sr: Double) {
        sampleRate = Float(sr)
        applyEnvelopeTimes()
        reset()
    }

    private func applyEnvelopeTimes() {
        let t = kit.tone
        attackInc = 1 / max(t.attack * sampleRate, 1)
        decayCoef = powf(0.001, 1 / max(t.decay * sampleRate, 1))
        releaseCoef = powf(0.001, 1 / max(t.release * sampleRate, 1))
        pluckCoef = expf(-1 / max(t.pluck * sampleRate, 1))
        noiseCoef = expf(-1 / (0.012 * sampleRate))
        sampledReleaseCoef = powf(0.001, 1 / max(0.07 * sampleRate, 1))
    }

    func reset() {
        for i in 0..<BassSynth.voiceCount { voices[i].active = false }
        lastPeak = 0
        lastNote = -1
    }

    var activeVoices: Int {
        var n = 0
        for i in 0..<BassSynth.voiceCount where voices[i].active { n += 1 }
        return n
    }

    private func random() -> Float {
        rng = rng &* 1664525 &+ 1013904223
        return Float(rng >> 8) / Float(1 << 24)
    }

    /// A free voice, else the quietest releasing one, else the oldest.
    private func freeVoice(preferNotes: Bool = true) -> Int {
        for i in 0..<BassSynth.voiceCount where !voices[i].active { return i }
        var idx = 0
        for i in 1..<BassSynth.voiceCount {
            let a = voices[idx], b = voices[i]
            let scoreA = (a.releasing ? 2 : 0) + (a.isNoise ? 1 : 0), scoreB = (b.releasing ? 2 : 0) + (b.isNoise ? 1 : 0)
            if scoreB > scoreA || (scoreB == scoreA && b.env < a.env) { idx = i }
        }
        return idx
    }

    /// Schedules a note `delay` samples into the next render call; it sounds for `length` samples.
    func noteOn(_ note: UInt8, velocity: Float, delay: Int, length: Int) {
        if let k = sk { sampledNoteOn(k, note, velocity: velocity, delay: delay, length: length); return }
        let d = max(delay, 0)
        for i in 0..<BassSynth.voiceCount where voices[i].active && (voices[i].age > 0 || voices[i].delay < d) {
            voices[i].hold = min(voices[i].hold, d - voices[i].delay)
        }
        let idx = freeVoice()
        let t = kit.tone
        let f = 440 * powf(2, (Float(note) - 69) / 12)
        let vel = min(max(velocity, 0), 1)
        var v = Voice()
        v.active = true
        v.delay = d
        v.hold = max(length, 1)
        v.inc = f / sampleRate
        v.bodyInc = f * 1.0035 / sampleRate
        v.amp = 0.42 * powf(vel, 1.25)
        v.baseCut = (180 + 2.6 * f) * t.baseCut
        v.pluckCut = (500 + 2800 * vel) * t.pluckCut
        v.sine = t.sine; v.saw = t.saw; v.square = t.square; v.sub = t.sub
        v.drive = t.drive; v.body = t.body
        v.noiseAmt = t.noise * (0.55 + 0.45 * vel)
        v.noiseEnv = v.noiseAmt
        voices[idx] = v
    }

    // MARK: Sampled kit

    /// Level of a sampled note against the synth's (both land about the same on the meter).
    private static let sampledLevel: Float = 0.55

    /// A region of `set`'s zone for `note` at `velocity`: (region index, zone root); nil if the set is empty.
    private func pick(_ k: UnsafeMutablePointer<BassKitRaw>, set: Int, note: Int, velocity: Float) -> (Int, Int)? {
        let zs = k.pointee.sets[set]
        guard zs.count > 0 else { return nil }
        let z = Int(zs.noteZone[min(max(note, 0), 127)])
        guard z >= 0 else { return nil }
        let first = Int(zs.firstLayer[z]), count = Int(zs.layerCount[z])
        let v127 = max(velocity * 127, 1)
        var li = count - 1
        for i in 0..<count where v127 <= k.pointee.layers[first + i].hiVel { li = i; break }
        let layer = k.pointee.layers[first + li]
        rrCounter &+= 1
        let r = layer.first + (rrCounter + Int(random() * Float(layer.count))) % max(layer.count, 1)
        return (r, Int(zs.roots[z]))
    }

    private func step(_ k: UnsafeMutablePointer<BassKitRaw>, note: Double, root: Int) -> Double {
        pow(2, (note - Double(root)) / 12) * k.pointee.sampleRate / Double(sampleRate)
    }

    /// Starts a sample voice (a note or a noise) in `slot` (default: a free or the quietest voice); returns it.
    @discardableResult
    private func startSample(_ k: UnsafeMutablePointer<BassKitRaw>, region: Int, root: Int, note: Double, gain: Float,
                             delay: Int, hold: Int, isNoise: Bool, velocity: Float, slot: Int? = nil) -> Int {
        let idx = slot ?? freeVoice()
        let r = k.pointee.regions[region]
        var v = Voice()
        v.active = true
        v.sampled = true
        v.isNoise = isNoise
        v.delay = max(delay, 0)
        v.hold = max(hold, 1)
        v.note = UInt8(min(max(Int(note.rounded()), 0), 127))
        v.velocity = velocity
        v.root = root
        v.start = r.start
        v.length = r.length
        v.step = step(k, note: note, root: root)
        v.gain = r.gain * gain
        v.att = 1
        v.env = 1
        voices[idx] = v
        return idx
    }

    private func sampledNoteOn(_ k: UnsafeMutablePointer<BassKitRaw>, _ note: UInt8, velocity: Float, delay: Int, length: Int) {
        // A note below the kit's lowest sustained zone (a cello's low C is above a bass guitar's low E) plays an
        // octave up instead of a sample pitched far down.
        var note = note
        let sus = k.pointee.sets[BassKitRaw.sustain]
        if sus.count > 0 {
            let lowest = Int(sus.roots[0])
            while Int(note) < lowest - 2 && note <= 115 { note += 12 }
        }
        let d = max(delay, 0)
        let vel = min(max(velocity, 0), 1)
        let sr = Float(sampleRate)
        let seconds = Float(length) / sr

        // The note sounding now (the last one started that is still held), and whether this one is legato to it:
        // it starts before that note ends or within 30 ms after.
        var prev = -1
        for i in 0..<BassSynth.voiceCount where voices[i].active && voices[i].sampled && !voices[i].isNoise
            && (voices[i].age > 0 || voices[i].delay < d) {
            if prev < 0 || voices[i].delay + voices[i].hold > voices[prev].delay + voices[prev].hold { prev = i }
        }
        let legato = prev >= 0 && !voices[prev].releasing
            && voices[prev].delay + voices[prev].hold >= d - Int(0.03 * sr)
        let interval = prev >= 0 ? Int(note) - Int(voices[prev].note) : 0
        let prevSounded = prev >= 0 ? voices[prev].age + max(d - voices[prev].delay, 0) : 0

        // Slide: a legato note 1–5 semitones away, after a note that rang at least 1/10 s, not a short one.
        if legato, interval != 0, abs(interval) <= 5, prevSounded > Int(0.1 * sr), seconds >= 0.15,
           k.pointee.sets[BassKitRaw.sustain].count > 0 {
            let chance: Float = abs(interval) <= 2 ? 0.3 : 0.18
            if random() < chance {
                var p = voices[prev]
                let from = p.delay
                let at = max(d - from, 0)                      // frames into this voice's timeline
                let glide = Int((0.045 + 0.02 * Float(abs(interval))) * sr)
                p.hold = at + max(length, 1)
                p.glideIn = max(at - glide / 3, 0)             // start a little before the beat, land on it
                p.glideLeft = glide
                p.glideTo = step(k, note: Double(note), root: p.root)
                p.glideFactor = pow(p.glideTo / p.step, 1 / Double(max(glide, 1)))
                p.note = note
                p.releaseNoise = 0
                voices[prev] = p
                lastNote = Int(note)
                return
            }
        }

        // Every earlier note ends where this one starts; a release noise only now and then when legato.
        for i in 0..<BassSynth.voiceCount where voices[i].active && !voices[i].isNoise && (voices[i].age > 0 || voices[i].delay < d) {
            voices[i].hold = min(voices[i].hold, d - voices[i].delay)
            if legato && i == prev && random() > 0.25 { voices[i].releaseNoise = 0 }
        }

        // The articulation: ghost notes for soft very short notes, staccato for short ones.
        var set = BassKitRaw.sustain
        if seconds < 0.22 && vel < 0.32 && k.pointee.sets[BassKitRaw.ghost].count > 0 { set = BassKitRaw.ghost }
        else if seconds < 0.16 && k.pointee.sets[BassKitRaw.staccato].count > 0 { set = BassKitRaw.staccato }
        guard let (region, root) = pick(k, set: set, note: Int(note), velocity: vel) else { return }
        let gain = Self.sampledLevel * (0.72 + 0.28 * vel)

        // A string noise on a big position shift, just before the note.
        if lastNote >= 0, abs(Int(note) - lastNote) >= 7, random() < 0.3,
           let (nr, _) = pick(k, set: BassKitRaw.noise, note: Int(random() * 8), velocity: 1) {
            startSample(k, region: nr, root: 0, note: 0, gain: Self.sampledLevel * 0.22, delay: max(d - Int(0.04 * sr), 0),
                        hold: Int(sr), isNoise: true, velocity: 1)
        }

        let idx = startSample(k, region: region, root: root, note: Double(note), gain: gain, delay: d,
                              hold: max(length, 1), isNoise: false, velocity: vel)
        // Release noise when this note ends (most notes after which the string is damped).
        voices[idx].releaseNoise = set == BassKitRaw.sustain && random() < 0.65 ? 0.32 + 0.25 * vel : 0
        // Now and then a note after a rest slides in from a tone below.
        if !legato, set == BassKitRaw.sustain, vel > 0.55, seconds >= 0.3, random() < 0.07 {
            let glide = Int(0.07 * sr)
            let target = voices[idx].step
            voices[idx].step = step(k, note: Double(note) - 2, root: root)
            voices[idx].glideIn = 0
            voices[idx].glideLeft = glide
            voices[idx].glideTo = target
            voices[idx].glideFactor = pow(target / voices[idx].step, 1 / Double(glide))
        }
        lastNote = Int(note)
    }

    /// A release noise for a note that ends `delay` frames into this render call (audio thread, from `render`
    /// while it renders voice `current`): only in a free voice, never taking a sounding one. A voice before
    /// `current` was already rendered this call, so its noise starts at once in the next.
    private func releaseNoise(_ k: UnsafeMutablePointer<BassKitRaw>, note: Int, gain: Float, delay: Int, current: Int) {
        guard let slot = (0..<BassSynth.voiceCount).first(where: { !voices[$0].active }),
              let (r, root) = pick(k, set: BassKitRaw.release, note: note, velocity: 1) else { return }
        startSample(k, region: r, root: root, note: Double(root), gain: Self.sampledLevel * gain,
                    delay: slot > current ? delay : 0, hold: Int(sampleRate), isNoise: true, velocity: 1, slot: slot)
    }

    /// Releases every note `delay` samples into the next render call; notes that would start later are dropped.
    func allNotesOff(delay: Int = 0) {
        for i in 0..<BassSynth.voiceCount where voices[i].active {
            if voices[i].age == 0 && voices[i].delay >= delay { voices[i].active = false }
            else {
                voices[i].hold = min(voices[i].hold, max(delay - voices[i].delay, 0))
                voices[i].releaseNoise = 0
            }
        }
        lastNote = -1
    }

    /// Adds `frames` samples of all voices, times `gain`, to both channels.
    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int, gain: Float) {
        let twoPi = 2 * Float.pi
        let wScale = twoPi / sampleRate
        let maxCut = 0.45 * sampleRate
        var peak: Float = 0
        for vi in 0..<BassSynth.voiceCount where voices[vi].active {
            var v = voices[vi]
            if v.sampled {
                guard let k = sk else { voices[vi].active = false; continue }
                let audio = k.pointee.audio
                var i = 0
                while i < frames {
                    if v.delay > 0 { v.delay -= 1; i += 1; continue }
                    if !v.releasing {
                        if v.hold > 0 { v.hold -= 1 }
                        else {
                            v.releasing = true
                            if v.releaseNoise > 0 && !v.isNoise {
                                // The finger lets go: its noise starts here (a voice already rendered this call
                                // starts it at the next one).
                                let rn = v.releaseNoise
                                v.releaseNoise = 0
                                voices[vi] = v
                                releaseNoise(k, note: Int(v.note), gain: rn, delay: i, current: vi)
                                v = voices[vi]
                            }
                        }
                    }
                    if v.glideIn >= 0 {
                        if v.glideIn > 0 { v.glideIn -= 1 }
                        else if v.glideLeft > 0 { v.step *= v.glideFactor; v.glideLeft -= 1 }
                        else { v.step = v.glideTo; v.glideIn = -1 }
                    }
                    let p = Int(v.pos)
                    if p + 1 >= v.length { v.active = false; break }
                    let f = Float(v.pos - Double(p))
                    let a = (v.start + p) * 2, b = a + 2
                    let l = (Float(audio[a]) + (Float(audio[b]) - Float(audio[a])) * f) * (1.0 / 32768)
                    let r = (Float(audio[a + 1]) + (Float(audio[b + 1]) - Float(audio[a + 1])) * f) * (1.0 / 32768)
                    if v.releasing { v.env *= v.isNoise ? 1 : sampledReleaseCoef }
                    let g = v.gain * v.env * gain
                    left[i] += l * g
                    right[i] += r * g
                    peak = max(peak, abs(l * g), abs(r * g))
                    v.pos += v.step
                    v.age += 1
                    if v.releasing && v.env < 0.0001 { v.active = false; break }
                    i += 1
                }
                voices[vi] = v
                continue
            }
            var i = 0
            while i < frames {
                if v.delay > 0 { v.delay -= 1; i += 1; continue }
                if !v.releasing {
                    if v.hold > 0 { v.hold -= 1 } else { v.releasing = true }
                }
                // Band-limited falling saw (polyBLEP).
                var saw = 1 - 2 * v.phase
                if v.phase < v.inc {
                    let t = v.phase / v.inc; saw += t + t - t * t - 1
                } else if v.phase > 1 - v.inc {
                    let t = (v.phase - 1) / v.inc; saw += t * t + t + t + 1
                }
                // Soft square via tanh of a sine (no aliasing edges).
                let sine = sinf(twoPi * v.phase)
                let square = tanhf(sine * 4)
                let sub = sinf(Float.pi * v.phase)                    // one octave down
                let body = v.body > 0.001 ? sinf(twoPi * v.bodyPhase) : 0
                // Short noise burst for the string attack.
                noiseState = noiseState &* 1664525 &+ 1013904223
                let n = Float(Int32(bitPattern: noiseState)) * (1.0 / 2_147_483_648.0)
                let noise = n * v.noiseEnv
                v.noiseEnv *= noiseCoef

                var x = v.sine * sine + v.saw * saw + v.square * square + v.sub * sub
                x += v.body * body + noise
                if v.drive > 0.001 {
                    let d = 1 + 3 * v.drive
                    x = tanhf(x * d) / tanhf(d)
                }

                v.phase += v.inc
                if v.phase >= 1 { v.phase -= 1 }
                v.bodyPhase += v.bodyInc
                if v.bodyPhase >= 1 { v.bodyPhase -= 1 }

                let w = min(v.baseCut + v.pluckCut * v.pluck, maxCut) * wScale
                let g = w / (1 + w)
                v.z1 += g * (x - v.z1)
                v.z2 += g * (v.z1 - v.z2)
                v.pluck *= pluckCoef
                if v.att < 1 { v.att = min(1, v.att + attackInc) }
                v.env *= v.releasing ? releaseCoef : decayCoef
                let s = v.z2 * v.amp * v.att * v.env * gain
                left[i] += s
                right[i] += s
                peak = max(peak, abs(s))
                v.age += 1
                if v.releasing && v.env < 0.0001 { v.active = false; break }
                i += 1
            }
            voices[vi] = v
        }
        lastPeak = peak
    }
}
