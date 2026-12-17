import SwiftUI

/// A meter as the front screen shows it, with a hardware meter's calm: the bar is the RMS (300 ms), behind it the
/// peak (rising at once, falling 11 dB a second, as a PPM), and the held peak (the marker and the number: the highest,
/// kept 2 s, then the peak of now; it steps, it doesn't count down). The clip light stays 5 s, or until tapped.
struct MeterState: Equatable {
    static let floor = -60.0
    var rms = floor
    var peak = floor
    var hold = floor
    var clip = false
    private var holdAge = 0.0, clipAge = 0.0

    static func db(_ x: Float) -> Double { x > 0 ? max(20 * log10(Double(x)), floor) : floor }

    /// The peak since the last update and the RMS now (linear), `dt` seconds later; `clipAt`: the peak that clips.
    mutating func update(peak p: Float, rms r: Float, dt: Double, clipAt: Float) {
        let pd = Self.db(p)
        peak = max(pd, peak - 11 * dt)
        rms = min(Self.db(r), peak)
        if pd >= hold {
            hold = pd; holdAge = 0
        } else {
            holdAge += dt
            if holdAge > 2 { hold = peak; holdAge = 0 }
        }
        if p >= clipAt {
            clip = true; clipAge = 0
        } else if clip {
            clipAge += dt
            if clipAge > 5 { clip = false }
        }
    }

    mutating func resetClip() { clip = false; hold = peak; holdAge = 0 }
}

/// The app's state: the engine's parameters as the UI shows them, the status polled from the audio thread, the kits.
@MainActor
@Observable
final class JamModel {
    /// The standalone app's audio (nil in the plug-in: the host brings the guitar and plays the output).
    let audio: JamAudio?
    let kits: JamKits
    private let jam: JamEngine
    /// Writes a parameter: the app's straight to the engine, the plug-in's through its parameter tree (so the host
    /// sees and saves it).
    @ObservationIgnored private let write: (JamParam, Float) -> Void
    @ObservationIgnored private let readInputs: () -> JamInputStatus
    var isPlugIn: Bool { audio == nil }

    var playing = false
    var tempo: Double = 96
    var bassOn = true
    var bassVolume: Double = 0.8
    var bassStyle: BassStyle = .rootFifth
    var bassKitID: String? = "pedalbeat.bass-electric"
    var padOn = true
    var padVolume: Double = 0.7
    var padSound: PadSound = .shimmer
    var padChange: PadChange = .quick
    var playAhead = true
    var chordChanges: ChordChanges = .steady
    var guitarThru = true
    var guitarVolume: Double = 1
    var masterVolume: Double = 0.8
    var inputSource: JamInputSource = .auto
    var audioError: String?
    /// The app's interfaces (`JamAudio.Settings`) and what they offer.
    var audioSettings = JamAudio.Settings()
    var inputInterfaces: [InputInterface] = []
    var outputInterfaces: [InputInterface] = []
    var inputName = ""
    var inputChannelCount = 1
    /// The buffer size in use (frames per cycle), the sizes the interface allows, and the sample rate.
    var bufferFrames = 0
    var bufferRange: ClosedRange<Int>?
    var sampleRate: Double = 48000
    /// The app's tempo from a MIDI Clock: nil (its own), `MIDIClockInput.anySource`, or a MIDI source's name.
    var clockSource: String?
    /// The MIDI sources there are (the app's clock menu).
    var clockSources: [String] = []
    @ObservationIgnored private var midiClock: MIDIClockInput?

    // Status.
    var followed = "—"
    var heard: String?
    var inputs = JamInputStatus()
    var outputLevel: Double = 0
    /// The front screen's meters: the guitar heard, and PedalJam's output.
    var inMeter = MeterState()
    var outMeter = MeterState()
    /// The plug-in's Guitar card: its track's input and the Side Chain, each.
    var trackMeter = MeterState()
    var sideChainMeter = MeterState()
    @ObservationIgnored private var lastMeterTime = Date()
    @ObservationIgnored private var lastPollTime = Date.distantPast
    /// When a chord was last heard and the guitar last sounded: the screen holds both a moment, so it doesn't flicker
    /// between strums.
    @ObservationIgnored private var lastHeardTime = Date.distantPast
    @ObservationIgnored private var lastGuitarTime = Date.distantPast
    /// The guitar has been silent long enough to say so (1.5 s).
    var guitarSilent = true
    var beat = 0
    var engineSaysPlaying = false
    var learning = false
    var playingAhead = false
    var hostTempo: Double?
    /// The MIDI Clock's tempo while it is followed and ticks (nil: none), and whether it runs.
    var clockTempo: Double?
    var clockRunning = false
    var kitList: [JamKits.Kit] = []
    @ObservationIgnored private var tapTimes: [Date] = []
    @ObservationIgnored private var started = false

    /// The standalone app.
    convenience init() {
        let audio = JamAudio()
        self.init(jam: audio.jam, kits: JamKits(engine: audio.jam), audio: audio, write: { audio.jam.set($0, $1) },
                  inputStatus: {
                      var s = JamInputStatus()
                      s.inputLevel = audio.jam.inputLevel; s.inputConnected = audio.running
                      s.heard = audio.running ? .input : nil
                      return s
                  })
        loadSaved()
    }

    init(jam: JamEngine, kits: JamKits, audio: JamAudio?, write: @escaping (JamParam, Float) -> Void,
         inputStatus: @escaping () -> JamInputStatus) {
        self.jam = jam; self.kits = kits; self.audio = audio; self.write = write; self.readInputs = inputStatus
        if audio == nil { pull() }
    }

    /// The settings as the engine has them (a plug-in's restored project).
    func pull() {
        playing = jam.get(.playing) >= 0.5
        tempo = Double(jam.get(.tempo))
        bassOn = jam.get(.bassOn) >= 0.5
        bassVolume = Double(jam.get(.bassVolume))
        bassStyle = BassStyle(rawValue: Int(jam.get(.bassStyle))) ?? .rootFifth
        padOn = jam.get(.padOn) >= 0.5
        padVolume = Double(jam.get(.padVolume))
        padSound = PadSound(rawValue: Int(jam.get(.padSound))) ?? .shimmer
        padChange = PadChange(rawValue: Int(jam.get(.padChange))) ?? .quick
        playAhead = jam.get(.playAhead) >= 0.5
        chordChanges = ChordChanges(rawValue: Int(jam.get(.chordChanges))) ?? .steady
        guitarThru = jam.get(.guitarThru) >= 0.5
        guitarVolume = Double(jam.get(.guitarLevel))
        masterVolume = Double(jam.get(.volume))
        inputSource = JamInputSource(rawValue: Int(jam.get(.inputSource))) ?? .auto
        bassKitID = kits.requestedBass
    }

    func start() async {
        guard !started else { return }
        started = true
        if let audio {
            jam.set(.hostSync, 0)
            audioSettings = audio.settings
            if await AudioIO.requestInputAccess() {
                startAudio(audioSettings)
            } else {
                #if os(macOS)
                audioError = "PedalJam may not hear your guitar: allow it under System Settings › Privacy & Security › Microphone."
                #else
                audioError = "PedalJam may not hear your guitar: allow it under Settings › PedalJam › Microphone."
                #endif
            }
            audio.onRestart = { [weak self] in self?.refreshAudio() }
            let clock = MIDIClockInput(queue: jam.clockIn)
            clock.onSourcesChange = { [weak self] in self?.clockSources = MIDIClockInput.sourceNames() }
            midiClock = clock
            clockSources = MIDIClockInput.sourceNames()
        }
        kitList = kits.all
        kits.onChange = { [weak self] in Task { @MainActor in self?.kitList = self?.kits.all ?? [] } }
        apply()
    }

    /// Writes every setting to the engine (and loads the kits they need); the app remembers them.
    func apply() {
        write(.playing, playing ? 1 : 0)
        write(.tempo, Float(tempo))
        write(.bassOn, bassOn ? 1 : 0)
        write(.bassVolume, Float(bassVolume))
        write(.bassStyle, Float(bassStyle.rawValue))
        write(.padOn, padOn ? 1 : 0)
        write(.padVolume, Float(padVolume))
        write(.padSound, Float(padSound.rawValue))
        write(.padChange, Float(padChange.rawValue))
        write(.playAhead, playAhead ? 1 : 0)
        write(.chordChanges, Float(chordChanges.rawValue))
        write(.guitarThru, guitarThru ? 1 : 0)
        write(.guitarLevel, Float(guitarVolume))
        write(.volume, Float(masterVolume))
        write(.inputSource, Float(inputSource.rawValue))
        if let midiClock {
            midiClock.select(clockSource)
            jam.midiClockSync.value = clockSource != nil ? 1 : 0
        }
        kits.selectBass(id: bassKitID)
        kits.selectPad(id: padOn ? padSound.kitID : nil)
        if !isPlugIn { save() }
    }

    func poll() {
        let now = Date()
        // Two screens polling (the main window and the Settings window): once is enough, the meters' peaks aren't split.
        guard now.timeIntervalSince(lastPollTime) >= 0.02 else { return }
        lastPollTime = now
        followed = jam.followedChord
        if let h = jam.heardChord?.name {
            if h != heard { heard = h }
            lastHeardTime = now
        } else if heard != nil, now.timeIntervalSince(lastHeardTime) > 0.8 {
            heard = nil
        }
        inputs = readInputs()
        outputLevel = Double(jam.outputLevel)
        if inputs.heard != nil, guitarLevel >= 0.003 { lastGuitarTime = now }
        let silent = now.timeIntervalSince(lastGuitarTime) > 1.5
        if silent != guitarSilent { guitarSilent = silent }
        let dt = min(now.timeIntervalSince(lastMeterTime), 0.25)
        lastMeterTime = now
        inMeter.update(peak: jam.inputMeter.take(), rms: jam.inputMeter.rms, dt: dt, clipAt: 0.989)    // −0.1 dBFS
        outMeter.update(peak: jam.outputMeter.take(), rms: jam.outputMeter.rms, dt: dt, clipAt: 0.98)  // soft clip
        if isPlugIn {
            trackMeter.update(peak: inputs.inputPeak, rms: inputs.inputRMS, dt: dt, clipAt: 0.989)
            sideChainMeter.update(peak: inputs.sideChainPeak, rms: inputs.sideChainRMS, dt: dt, clipAt: 0.989)
        }
        beat = jam.beat
        engineSaysPlaying = jam.isPlaying
        learning = jam.isLearning
        playingAhead = jam.isPlayingAhead
        hostTempo = isPlugIn ? jam.hostTempoSeen : nil
        clockTempo = isPlugIn ? nil : jam.clockTempoSeen
        clockRunning = !isPlugIn && jam.clockRunning
    }

    func resetClips() {
        inMeter.resetClip(); outMeter.resetClip(); trackMeter.resetClip(); sideChainMeter.resetClip()
    }

    func tap() {
        let now = Date()
        tapTimes = tapTimes.filter { now.timeIntervalSince($0) < 3 } + [now]
        guard tapTimes.count >= 2 else { return }
        let gaps = zip(tapTimes.dropFirst(), tapTimes).map { $0.timeIntervalSince($1) }
        tempo = min(max((60 / (gaps.reduce(0, +) / Double(gaps.count))).rounded(), 30), 300)
        apply()
    }

    // MARK: The app's audio interfaces

    /// Starts (again) with these interfaces and the guitar's channel.
    func startAudio(_ s: JamAudio.Settings) {
        guard let audio else { return }
        do {
            try audio.start(s)
            audioError = nil
        } catch {
            audioError = "The audio couldn't start on \(audio.inputName): \(error.localizedDescription) Choose another interface."
        }
        refreshAudio()
    }

    func refreshAudio() {
        guard let audio else { return }
        audioSettings = audio.settings
        inputInterfaces = audio.inputInterfaces
        outputInterfaces = audio.outputInterfaces
        inputName = audio.inputName
        inputChannelCount = audio.inputChannels
        bufferFrames = audio.bufferFrames
        bufferRange = audio.bufferRange
        sampleRate = audio.sampleRate
        if audioSettings.inputChannel >= inputChannelCount { audioSettings.inputChannel = 0 }
    }

    func setInputDevice(_ uid: String?) { var s = audioSettings; s.inputDevice = uid; s.inputChannel = 0; startAudio(s) }
    func setOutputDevice(_ uid: String?) { var s = audioSettings; s.outputDevice = uid; startAudio(s) }
    /// The buffer size (frames per cycle; nil: the system's): the audio starts again with it.
    func setBufferFrames(_ frames: Int?) { var s = audioSettings; s.bufferFrames = frames; startAudio(s) }

    /// Frames as milliseconds at the sample rate in use.
    func milliseconds(_ frames: Int) -> String { String(format: "%.1f ms", Double(frames) / max(sampleRate, 1) * 1000) }
    func setInputChannel(_ c: Int) {
        audioSettings.inputChannel = c
        audio?.inputChannel.store(c, ordering: .relaxed)
        audioSettings.save()
    }

    /// The tempo playing: the host's, the MIDI Clock's, or the app's own.
    var shownTempo: Double { hostTempo ?? clockTempo ?? tempo }
    /// The tempo comes from outside (the host, a MIDI Clock): − / + and Tap don't change it.
    var tempoFromOutside: Bool { hostTempo != nil || clockTempo != nil }

    /// What the MIDI Clock does, in one line (nil: the app's own tempo).
    var clockStatus: String? {
        guard let clockSource else { return nil }
        let name = clockSource == MIDIClockInput.anySource ? "a MIDI Clock" : clockSource
        if let e = midiClock?.error { return e }
        if clockSource != MIDIClockInput.anySource && !clockSources.contains(clockSource) {
            return "\(name) isn't there: open the app that sends it (PedalBeat: Settings › MIDI Out › MIDI Clock Out)"
        }
        guard let t = clockTempo else { return "Waiting for \(name)… (PedalBeat: turn on MIDI Clock Out)" }
        return clockRunning ? "Playing with \(name) at \(Int(t.rounded())) BPM"
                            : "\(name) at \(Int(t.rounded())) BPM: PedalJam starts with it"
    }

    /// The level of the guitar heard now (0…1).
    var guitarLevel: Double {
        switch inputs.heard {
        case .sideChain: Double(inputs.sideChainLevel)
        case .input: Double(isPlugIn ? inputs.inputLevel : Float(jam.inputLevel))
        default: 0
        }
    }

    /// What to do next, in one line.
    var hint: String {
        if let audioError { return audioError }
        if inputs.heard == nil || guitarSilent {
            if isPlugIn {
                switch inputSource {
                case .sideChain: return inputs.sideChainConnected ? "Nothing on the Side Chain: play, or route your guitar to it" : "No Side Chain connected: choose your guitar track in the host's Side Chain menu"
                case .input: return "Nothing on this track: put PedalJam on your guitar's channel"
                case .auto: return "No guitar heard: put PedalJam on your guitar's channel, or route it to the Side Chain"
                }
            }
            return "No guitar heard: check the input in Audio Settings (the gear)"
        }
        if !engineSaysPlaying {
            if isPlugIn { return "Press Play, or start the host, then play a chord" }
            return clockSource != nil ? "Start the drums (or press Play), then play a chord" : "Press Play, then play a chord"
        }
        if followed == "—" { return "Play a chord: the bass and pads come in" }
        if playingAhead { return "Playing ahead: this part comes as learned" }
        return learning ? "Following you, and learning the progression" : "Following you"
    }

    /// A kit's availability for a sampled pad sound.
    func hasKit(_ id: String?) -> Bool { id.map { id in kitList.contains { $0.id == id } } ?? true }
    var padKitMissing: Bool { padOn && !hasKit(padSound.kitID) }

    func importKits(_ urls: [URL]) {
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            _ = try? kits.importKit(from: url)
        }
        kitList = kits.all
        apply()
    }

    // MARK: The app remembers its settings

    private static let savedKey = "pedaljam.settings"

    private func save() {
        let d: [String: Any] = ["tempo": tempo, "bassOn": bassOn, "bassVolume": bassVolume, "bassStyle": bassStyle.rawValue,
                                "bassKitID": bassKitID ?? "", "padOn": padOn, "padVolume": padVolume,
                                "padSound": padSound.rawValue, "padChange": padChange.rawValue, "playAhead": playAhead,
                                "chordChanges": chordChanges.rawValue, "guitarThru": guitarThru,
                                "guitarVolume": guitarVolume, "masterVolume": masterVolume,
                                "clockSource": clockSource ?? ""]
        UserDefaults.standard.set(d, forKey: Self.savedKey)
    }

    private func loadSaved() {
        guard let d = UserDefaults.standard.dictionary(forKey: Self.savedKey) else { return }
        tempo = d["tempo"] as? Double ?? tempo
        bassOn = d["bassOn"] as? Bool ?? bassOn
        bassVolume = d["bassVolume"] as? Double ?? bassVolume
        bassStyle = (d["bassStyle"] as? Int).flatMap(BassStyle.init(rawValue:)) ?? bassStyle
        if let k = d["bassKitID"] as? String { bassKitID = k.isEmpty ? nil : k }
        padOn = d["padOn"] as? Bool ?? padOn
        padVolume = d["padVolume"] as? Double ?? padVolume
        padSound = (d["padSound"] as? Int).flatMap(PadSound.init(rawValue:)) ?? padSound
        padChange = (d["padChange"] as? Int).flatMap(PadChange.init(rawValue:)) ?? padChange
        playAhead = d["playAhead"] as? Bool ?? playAhead
        chordChanges = (d["chordChanges"] as? Int).flatMap(ChordChanges.init(rawValue:)) ?? chordChanges
        guitarThru = d["guitarThru"] as? Bool ?? guitarThru
        guitarVolume = d["guitarVolume"] as? Double ?? guitarVolume
        masterVolume = d["masterVolume"] as? Double ?? masterVolume
        if let c = d["clockSource"] as? String { clockSource = c.isEmpty ? nil : c }
    }
}
