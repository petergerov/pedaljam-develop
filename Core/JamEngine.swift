import Foundation

// MARK: - PedalJam: a bass player and pads that follow the guitar, no drums
//
// The guitar comes in (an effect's input, or the app's audio input); PedalBeat's chord follower hears the chord
// (Basic Pitch on Core ML, `ChordDetector`, `ChordFollower`, `ChordMemory`); a beat clock at the tempo plays a bass
// line (`BassStyle`) moved to that chord and a pad (`PadSynth`) that holds it. The guitar is passed through.
// Everything here was taken from PedalBeat (Core/BassFollow, Core/Bass, Core/Pad) without its songs and drums.

/// The bass's rhythm: a written bar in C (the follower moves it to the chord heard, keeping each note's degree).
public enum BassStyle: Int, CaseIterable, Sendable {
    case held = 0, roots, rootFifth, pulse, walking
    /// The guitar's lowest note an octave down, as it is played (a BOSS OC-5's "Lowest"): no chord, no pattern, heard in
    /// ~60 ms (`LowNoteTracker`). The pads keep following the chord.
    case octaver
    /// An octave pedal's sound (a BOSS OC-2's divider, `OctaveDivider`): the guitar itself an octave down, every period
    /// at once; its low-pass follows the lowest note (`LowNoteTracker`). Single notes; chords stumble.
    case octavePedal

    public var name: String {
        switch self {
        case .held: "Held"
        case .roots: "Roots"
        case .rootFifth: "Root and Fifth"
        case .pulse: "Pulse"
        case .walking: "Walking"
        case .octaver: "Octaver"
        case .octavePedal: "Octave Pedal"
        }
    }

    /// The bar's notes: (beat, semitones above the written root, length in beats, velocity 0…1).
    var notes: [(beat: Double, step: Int, length: Double, velocity: Float)] {
        switch self {
        case .held: [(0, 0, 3.9, 0.8)]
        case .roots: [(0, 0, 0.9, 0.85), (1, 0, 0.9, 0.7), (2, 0, 0.9, 0.8), (3, 0, 0.9, 0.7)]
        case .rootFifth: [(0, 0, 1.9, 0.85), (2, 7, 1.9, 0.75)]
        case .pulse: (0..<8).map { (Double($0) / 2, 0, 0.42, $0 % 2 == 0 ? 0.85 : 0.6) }
        case .walking: [(0, 0, 0.9, 0.85), (1, 4, 0.9, 0.7), (2, 7, 0.9, 0.78), (3, 9, 0.9, 0.7)]
        case .octaver, .octavePedal: []
        }
    }
}

/// PedalJam's parameters (the plug-in's parameter tree uses these addresses; append only).
public enum JamParam: UInt64, CaseIterable, Sendable {
    case volume = 0, tempo, hostSync, bassOn, bassVolume, bassStyle, padOn, padVolume, padSound, guitarThru, playing,
         /// The plug-in's guitar (`JamInputSource`): Auto, the channel's input, or the Side Chain.
         inputSource,
         /// The guitar's level when it passes through (0…1.5), the mini mixer's Guitar.
         guitarLevel,
         /// How the pads change (`PadChange`): Quick (with the bass) or Smooth (hidden, slowly).
         padChange,
         /// Play Ahead: once a passage comes again (a verse, the chorus) and its chords came as learned, the bass and
         /// pads change on the learned beat by themselves, not after hearing the chord.
         playAhead
}

/// How the pads move to a new chord.
public enum PadChange: Int, CaseIterable, Sendable {
    /// With the bass, in a short crossfade.
    case quick = 0
    /// Hidden: a heard chord taken after it held, the voices moving one by one, slowly.
    case smooth

    public var name: String {
        switch self {
        case .quick: "Quick"
        case .smooth: "Smooth"
        }
    }
}

/// Where the plug-in hears the guitar.
public enum JamInputSource: Int, CaseIterable, Sendable {
    /// The Side Chain while it carries audio, else the channel's own input.
    case auto = 0, input, sideChain

    public var name: String {
        switch self {
        case .auto: "Auto"
        case .input: "Track Input"
        case .sideChain: "Side Chain"
        }
    }
}

/// The guitar inputs as the UI shows them: each one's level, whether it is connected, and the one heard.
public struct JamInputStatus: Sendable {
    public var inputLevel: Float = 0, sideChainLevel: Float = 0
    /// For the meters: each input's peak since the last look and its RMS now (linear; the plug-in's).
    public var inputPeak: Float = 0, inputRMS: Float = 0, sideChainPeak: Float = 0, sideChainRMS: Float = 0
    public var inputConnected = false, sideChainConnected = false
    /// The source heard now (nil: none).
    public var heard: JamInputSource?
    /// The plug-in (it has a Side Chain); the app has one input.
    public var hasSideChain = false
    public init() {}
}

/// Hands a loaded kit's raw pointer to the audio thread and back (see `JamKits`).
final class JamKitSlot: @unchecked Sendable {
    let published = Atomic<Int>(0)
    let inUse = Atomic<Int>(0)
}

public final class JamEngine: @unchecked Sendable {
    let bassFollow: BassFollow
    let bass = BassSynth()
    let pad = PadSynth()
    let bassKitSlot = JamKitSlot()
    let padKitSlot = JamKitSlot()

    // Parameters (any thread).
    public let volume = AtomicFloat(0.8)
    public let tempo = AtomicFloat(96)
    public let hostSync = AtomicInt(1)
    public let bassOn = AtomicInt(1)
    public let bassVolume = AtomicFloat(0.8)
    public let bassStyle = AtomicInt(BassStyle.rootFifth.rawValue)
    public let padOn = AtomicInt(1)
    public let padVolume = AtomicFloat(0.7)
    public let padSound = AtomicInt(PadSound.shimmer.rawValue)
    public let guitarThru = AtomicInt(1)
    /// Own transport (the app's Play; a host's transport when `hostSync` and the host says).
    public let playing = AtomicInt(0)
    public let inputSource = AtomicInt(JamInputSource.auto.rawValue)
    public let guitarLevel = AtomicFloat(1)
    public let padChange = AtomicInt(PadChange.quick.rawValue)
    public var playAhead: AtomicInt { bassFollow.playsAhead }
    /// The app follows a MIDI Clock (`clockIn`): its tempo, its Start and Stop, its beat. Not a plug-in parameter
    /// (a plug-in follows its host).
    public let midiClockSync = AtomicInt(0)
    /// The MIDI Clock's messages (CoreMIDI's receive thread → render).
    public let clockIn = MIDIClockQueue()

    // Status (audio thread → UI).
    /// The meters on the front screen: the guitar heard (the plug-in: its track or the Side Chain) and the output.
    public let inputMeter = PeakMeter()
    public let outputMeter = PeakMeter()
    private let beatPub = AtomicInt(0)
    private let levelPub = AtomicFloat(0)
    private let hostTempoPub = AtomicFloat(0)
    private let playingPub = AtomicInt(0)
    private let clockTempoPub = AtomicFloat(0)
    private let clockRunningPub = AtomicInt(0)
    /// The host's tempo last seen (nil: none).
    public var hostTempoSeen: Double? { hostTempoPub.value > 0 ? Double(hostTempoPub.value) : nil }
    /// The MIDI Clock's tempo while it is followed and ticking (nil: none).
    public var clockTempoSeen: Double? { clockTempoPub.value > 0 ? Double(clockTempoPub.value) : nil }
    /// The MIDI Clock followed runs (its Start came, no Stop since).
    public var clockRunning: Bool { clockRunningPub.value != 0 }

    private var sampleRate: Double = 48000
    private var beatPos: Double = 0
    private var wasPlaying = false
    private var clock = MIDIClockFollower()
    /// Host time units → seconds.
    private let secondsPerHostTick: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return Double(tb.numer) / Double(tb.denom) / 1e9
    }()
    /// The written note sounding now and the beat it ends on (Instant: moved when the chord changes between beats).
    private var soundingWritten: UInt8 = 0
    private var soundingEnd: Double = -1
    /// The Octaver style's tracker of the guitar's lowest note, and whether it ran in the last buffer.
    private let lowNote = LowNoteTracker()
    /// The style the last buffer had (a change to or from the Octaver styles resets them).
    private var lastStyle = -1
    /// Octave Pedal: the divider, the guitar in mono and its octave (one buffer, at most `maxFrames`).
    private let divider = OctaveDivider()
    private static let maxFrames = 4096
    private let monoIn = UnsafeMutablePointer<Float>.allocate(capacity: JamEngine.maxFrames)
    private let pedalOut = UnsafeMutablePointer<Float>.allocate(capacity: JamEngine.maxFrames)
    private var pedalFrames = 0

    deinit { monoIn.deallocate(); pedalOut.deallocate() }
    private var soundingVelocity: Float = 0
    private static let writtenRoot = 36    // C2: the follower moves it −5…+6 to the chord's root
    private static let writtenChord = BassChord(root: 0, quality: .major)
    private let styles: [[(beat: Double, step: Int, length: Double, velocity: Float)]] = BassStyle.allCases.map(\.notes)

    /// - Parameter offline: tools rendering faster than real time: Basic Pitch runs in step with the audio.
    public init(offline: Bool = false) {
        bassFollow = BassFollow(offlineModels: offline)
        bassFollow.setSongRoot(0)
        bassFollow.setOn(true)
        bassFollow.playsAhead.value = 1
        bass.setSampleRate(sampleRate)
        pad.setSampleRate(sampleRate)
    }

    /// The sample rate (the plug-in's Side Chain hold).
    public var sampleRateForHold: Double { sampleRate }

    public func prepare(sampleRate: Double) {
        self.sampleRate = sampleRate
        bass.setSampleRate(sampleRate)
        pad.setSampleRate(sampleRate)
        bassFollow.setSampleRate(sampleRate)
        lowNote.setSampleRate(sampleRate)
        divider.setSampleRate(sampleRate)
    }

    // MARK: Parameters

    public func set(_ p: JamParam, _ v: Float) {
        switch p {
        case .volume: volume.value = min(max(v, 0), 1.5)
        case .tempo: tempo.value = min(max(v, 30), 300)
        case .hostSync: hostSync.value = v >= 0.5 ? 1 : 0
        case .bassOn: bassOn.value = v >= 0.5 ? 1 : 0
        case .bassVolume: bassVolume.value = min(max(v, 0), 1.5)
        case .bassStyle: bassStyle.value = min(max(Int(v.rounded()), 0), BassStyle.allCases.count - 1)
        case .padOn: padOn.value = v >= 0.5 ? 1 : 0
        case .padVolume: padVolume.value = min(max(v, 0), 1.5)
        case .padSound: padSound.value = min(max(Int(v.rounded()), 0), PadSound.count - 1)
        case .guitarThru: guitarThru.value = v >= 0.5 ? 1 : 0
        case .playing: playing.value = v >= 0.5 ? 1 : 0
        case .inputSource: inputSource.value = min(max(Int(v.rounded()), 0), JamInputSource.allCases.count - 1)
        case .guitarLevel: guitarLevel.value = min(max(v, 0), 1.5)
        case .padChange: padChange.value = min(max(Int(v.rounded()), 0), PadChange.allCases.count - 1)
        case .playAhead: playAhead.value = v >= 0.5 ? 1 : 0
        }
    }

    public func get(_ p: JamParam) -> Float {
        switch p {
        case .volume: volume.value
        case .tempo: tempo.value
        case .hostSync: Float(hostSync.value)
        case .bassOn: Float(bassOn.value)
        case .bassVolume: bassVolume.value
        case .bassStyle: Float(bassStyle.value)
        case .padOn: Float(padOn.value)
        case .padVolume: padVolume.value
        case .padSound: Float(padSound.value)
        case .guitarThru: Float(guitarThru.value)
        case .playing: Float(playing.value)
        case .inputSource: Float(inputSource.value)
        case .guitarLevel: guitarLevel.value
        case .padChange: Float(padChange.value)
        case .playAhead: Float(playAhead.value)
        }
    }

    // MARK: Status (UI)

    /// The chord heard now (nil: none) and the chord the bass and pads play.
    public var heardChord: LiveChord? { bassFollow.heardChord?.chord }
    public var followedChord: String { bassFollow.chordName }
    public var inputLevel: Float { bassFollow.inputLevel }
    public var outputLevel: Float { levelPub.value }
    /// Beats since Play (the UI's beat light).
    public var beat: Int { beatPub.value }
    /// The beat clock's position (audio thread, and tools rendering on their own thread).
    var beatPosition: Double { beatPos }
    /// The engine is playing (Play here or the host's transport).
    public var isPlaying: Bool { playingPub.value != 0 }
    /// Bass Follow learned the progression and expects the next chord.
    public var isLearning: Bool { bassFollow.isLearning }
    /// Play Ahead is changing the chords by itself now (the passage came as learned).
    public var isPlayingAhead: Bool { bassFollow.isPredictionSure }

    // MARK: Render (audio thread)

    /// Hears `input` (the guitar), adds the bass and pads (and the guitar when passed through) into `left` / `right`,
    /// which may be the input's own buffers. `hostTempo` / `hostPlaying` from a host, else nil. `hostTime`: when the
    /// buffer's first frame was taken (the MIDI Clock's beat is placed against it; nil: now).
    /// - Parameters:
    ///   - thruL, thruR: what passes through when it isn't the input heard (a plug-in hearing the Side Chain passes
    ///     its own channel); nil: the input.
    public func render(frames: Int, inputL: UnsafePointer<Float>?, inputR: UnsafePointer<Float>?,
                       thruL: UnsafePointer<Float>? = nil, thruR: UnsafePointer<Float>? = nil,
                       left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
                       hostTempo: Double?, hostPlaying: Bool?, hostTime: UInt64? = nil) {
        // The guitar heard, metered before anything is written (the output may be the input's own buffers).
        inputMeter.feed(inputL, inputR, frames: frames, sampleRate: sampleRate)
        if let inputL { bassFollow.feedAudio(left: inputL, right: inputR, frames: frames) }
        // The Octaver's tracker (and the Octave Pedal's divider) hear the guitar before anything is written too.
        let octaver = bassStyle.value == BassStyle.octaver.rawValue
        let pedal = bassStyle.value == BassStyle.octavePedal.rawValue
        if bassStyle.value != lastStyle {
            if octaver || pedal || lastStyle >= BassStyle.octaver.rawValue {
                lowNote.reset(); divider.reset(); bass.allNotesOff(); soundingEnd = -1
            }
            lastStyle = bassStyle.value
        }
        if octaver || pedal, let inputL { lowNote.process(left: inputL, right: inputR, frames: frames) }
        pedalFrames = 0
        if pedal, let inputL {
            // Just above the lowest note heard (a lower one passes at once); none heard: an OC-2's ~250 Hz.
            let hz: Float = lowNote.note >= 0 ? 1.15 * 440 * powf(2, (Float(lowNote.note) - 69) / 12) : 250
            var done = 0
            while done < frames {
                let n = min(Self.maxFrames, frames - done)
                for i in 0..<n { monoIn[i] = inputR.map { 0.5 * (inputL[done + i] + $0[done + i]) } ?? inputL[done + i] }
                // Only the first `maxFrames` are kept to be mixed (hosts' buffers are smaller); the rest is followed.
                if done == 0 {
                    for i in 0..<n { pedalOut[i] = 0 }
                    divider.process(monoIn, into: pedalOut, frames: n, cutoffHz: hz, gain: 1)
                    pedalFrames = n
                } else {
                    divider.process(monoIn, into: monoIn, frames: n, cutoffHz: hz, gain: 0)
                }
                done += n
            }
        }
        // Kits handed over by `JamKits`.
        let bb = bassKitSlot.published.load(ordering: .acquiring)
        if bb != bass.sampleKitBits { bass.setSampleKit(bits: bb); bassKitSlot.inUse.store(bb, ordering: .releasing) }
        let pb = padKitSlot.published.load(ordering: .acquiring)
        if pb != pad.sampleKitBits { pad.setSampleKit(bits: pb); padKitSlot.inUse.store(pb, ordering: .releasing) }
        pad.setSound(PadSound(rawValue: padSound.value) ?? .shimmer)
        pad.setQuick(padChange.value == PadChange.quick.rawValue)

        var bpm = Double(tempo.value)
        if hostSync.value == 1, let t = hostTempo, t > 0 { bpm = t; hostTempoPub.value = Float(t) }

        // The MIDI Clock (always taken from the queue, so nothing old waits there when it is switched on).
        let now = Double(hostTime ?? mach_absolute_time()) * secondsPerHostTick
        while let m = clockIn.pop() {
            clock.handle(status: m.status, data1: m.data1, data2: m.data2, time: Double(m.hostTime) * secondsPerHostTick)
        }
        var clockBeat: Double?, clockBeatEnd: Double?
        var clockPlays = false
        if midiClockSync.value == 1, clock.isAlive(at: now) {
            if let t = clock.bpm { bpm = t }
            clockTempoPub.value = clock.bpm.map(Float.init) ?? 0
            if clock.running, let b = clock.beat(at: now) {
                // A Start timed later than this buffer begins on its own buffer.
                let bufferBeats = Double(frames) * bpm / 60 / sampleRate
                if b >= -bufferBeats {
                    clockPlays = true; clockBeat = b
                    clockBeatEnd = clock.beat(at: now + Double(frames) / sampleRate)
                }
            }
        } else {
            clockTempoPub.value = 0
        }
        clockRunningPub.value = clockPlays ? 1 : 0

        // Play here, the host's transport when it follows the host (AUM, Loopy Pro, Logic), or the MIDI Clock.
        let isPlaying = playing.value == 1 || (hostSync.value == 1 && hostPlaying == true) || clockPlays
        let bps = bpm / 60 / sampleRate     // beats per sample
        var step = bps                      // the beat clock's step (nudged towards the MIDI Clock)
        if isPlaying && !wasPlaying {
            beatPos = 0; soundingEnd = -1; beatPub.value = 0
            // With the clock: its beat (a Start within this buffer begins at its frame; a little late, on beat 1
            // anyway, caught up below; well into a song, joined there).
            if let b = clockBeat { beatPos = b >= 0.25 ? b : min(b, 0) }
        } else if isPlaying, let b = clockBeat {
            // Locked to the clock: the beat clock heads for the clock's beat at this buffer's end (a little faster or
            // slower than the tempo, by at most a fifth); far off (a new Song Position, a Start while playing), it
            // jumps there.
            if abs(b - beatPos) > 0.25 { beatPos = b }
            if let e = clockBeatEnd {
                step = min(max((e - beatPos) / Double(frames), bps * 0.8), bps * 1.25)
            }
        }
        if !isPlaying && wasPlaying { bass.allNotesOff() }
        wasPlaying = isPlaying
        playingPub.value = isPlaying ? 1 : 0

        // Guitar through (the effect's output replaces its input).
        let thru: Float = guitarThru.value == 1 ? guitarLevel.value : 0
        let tl = thruL ?? inputL, tr = thruR ?? thruL ?? inputR ?? inputL
        for i in 0..<frames {
            let l = tl?[i] ?? 0, r = tr?[i] ?? 0
            left[i] = l * thru; right[i] = r * thru
        }

        let style = styles[min(max(bassStyle.value, 0), styles.count - 1)]
        // Octaver: the bass plays the guitar's lowest note an octave down, the moment the tracker has it.
        if octaver, inputL != nil {
            if isPlaying, bassOn.value == 1, lowNote.bassChangedAt >= 0 {
                if lowNote.bassNote >= 12 {
                    bass.noteOn(UInt8(min(lowNote.bassNote - 12, 127)), velocity: lowNote.bassVelocity,
                                delay: lowNote.bassChangedAt, length: Int(8 * sampleRate))
                } else {
                    bass.allNotesOff(delay: lowNote.bassChangedAt)
                }
            }
        }
        let bassGain: Float = bassOn.value == 1 ? bassVolume.value : 0
        let chunk = 64
        var done = 0
        while done < frames {
            let n = min(chunk, frames - done)
            if isPlaying {
                let end = beatPos + Double(n) * step
                // Instant: a chord taken between beats moves the note still sounding to it now.
                if bassFollow.takeChangeBetweenBeats(), soundingEnd > beatPos, bassOn.value == 1 {
                    startBass(soundingWritten, velocity: soundingVelocity, delay: 0,
                              length: Int((soundingEnd - beatPos) / step))
                }
                var b = Int(floor(beatPos))
                while Double(b) < end {
                    // The beat first (a pending chord is taken on it), then the bar's notes of that beat.
                    if Double(b) >= beatPos { beatTick(b) }
                    for e in style where Int(e.beat) == ((b % 4) + 4) % 4 {
                        let t = Double(b) + (e.beat - floor(e.beat))
                        if t >= beatPos && t < end { playNote(e, at: t, delay: Int((t - beatPos) / step), bps: step) }
                    }
                    b += 1
                }
                beatPos = end
            }
            // Pads: the chord followed; they hold it through silence and ring out after Stop.
            let harmony = isPlaying && padOn.value == 1 ? bassFollow.padHarmony(written: nil) : nil
            pad.setPlaying(isPlaying && padOn.value == 1)
            pad.setHarmony(harmony, frames: n)
            bass.render(left: left + done, right: right + done, frames: n, gain: bassGain)
            pad.render(left: left + done, right: right + done, frames: n, gain: padVolume.value)
            done += n
        }
        // Octave Pedal: the divider's octave, at the bass's volume.
        if pedalFrames > 0, isPlaying {
            let g = 2 * bassGain
            for i in 0..<pedalFrames { left[i] += g * pedalOut[i]; right[i] += g * pedalOut[i] }
        }
        let vol = volume.value
        var peak: Float = 0, sum: Float = 0
        for i in 0..<frames {
            let l = Self.softClip(left[i] * vol), r = Self.softClip(right[i] * vol)
            left[i] = l; right[i] = r
            peak = max(peak, abs(l), abs(r))
            sum += l * l + r * r
        }
        levelPub.value = max(peak, levelPub.value * 0.85)
        outputMeter.feed(peak: peak, meanSquare: frames > 0 ? sum / Float(2 * frames) : 0, frames: frames, sampleRate: sampleRate)
    }

    /// The beat clock: Bass Follow learns and predicts on beats, and takes a pending chord on them.
    private func beatTick(_ b: Int) {
        let none = UnsafeBufferPointer<ChordStep>(start: nil, count: 0)
        bassFollow.onPartBeat(song: 0, part: 0, beat: b, songBeat: b, beatsPerBar: 4, chords: none)
        bassFollow.applyOnBeat(beatInBar: b % 4, beatsPerBar: 4)
        beatPub.value = b
    }

    private func playNote(_ e: (beat: Double, step: Int, length: Double, velocity: Float), at t: Double, delay: Int, bps: Double) {
        guard bassOn.value == 1, bassFollow.follower.appliedChord != nil else { return }
        let written = UInt8(Self.writtenRoot + e.step)
        soundingWritten = written
        soundingEnd = t + e.length
        soundingVelocity = e.velocity
        startBass(written, velocity: e.velocity, delay: delay, length: max(Int(e.length / bps), 1))
    }

    private func startBass(_ written: UInt8, velocity: Float, delay: Int, length: Int) {
        let note = bassFollow.transposed(written, chord: Self.writtenChord)
        bass.noteOn(note, velocity: velocity, delay: delay, length: max(length, 1))
    }

    /// PedalBeat's soft clip (Core/Synth.swift).
    @inline(__always) static func softClip(_ x: Float) -> Float {
        let c = min(max(x, -3), 3)
        return c * (27 + c * c) / (27 + 9 * c * c)
    }
}
