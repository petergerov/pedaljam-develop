import SwiftUI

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

    // Status.
    var followed = "—"
    var heard: String?
    var inputs = JamInputStatus()
    var outputLevel: Double = 0
    var beat = 0
    var engineSaysPlaying = false
    var learning = false
    var hostTempo: Double?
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
        write(.guitarThru, guitarThru ? 1 : 0)
        write(.guitarLevel, Float(guitarVolume))
        write(.volume, Float(masterVolume))
        write(.inputSource, Float(inputSource.rawValue))
        kits.selectBass(id: bassKitID)
        kits.selectPad(id: padOn ? padSound.kitID : nil)
        if !isPlugIn { save() }
    }

    func poll() {
        followed = jam.followedChord
        heard = jam.heardChord?.name
        inputs = readInputs()
        outputLevel = Double(jam.outputLevel)
        beat = jam.beat
        engineSaysPlaying = jam.isPlaying
        learning = jam.isLearning
        hostTempo = isPlugIn ? jam.hostTempoSeen : nil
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
        if audioSettings.inputChannel >= inputChannelCount { audioSettings.inputChannel = 0 }
    }

    func setInputDevice(_ uid: String?) { var s = audioSettings; s.inputDevice = uid; s.inputChannel = 0; startAudio(s) }
    func setOutputDevice(_ uid: String?) { var s = audioSettings; s.outputDevice = uid; startAudio(s) }
    func setInputChannel(_ c: Int) {
        audioSettings.inputChannel = c
        audio?.inputChannel.store(c, ordering: .relaxed)
        audioSettings.save()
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
        if inputs.heard == nil || guitarLevel < 0.003 {
            if isPlugIn {
                switch inputSource {
                case .sideChain: return inputs.sideChainConnected ? "Nothing on the Side Chain: play, or route your guitar to it" : "No Side Chain connected: choose your guitar track in the host's Side Chain menu"
                case .input: return "Nothing on this track: put PedalJam on your guitar's channel"
                case .auto: return "No guitar heard: put PedalJam on your guitar's channel, or route it to the Side Chain"
                }
            }
            return "No guitar heard: check the input below"
        }
        if !engineSaysPlaying { return isPlugIn ? "Press Play, or start the host, then play a chord" : "Press Play, then play a chord" }
        if followed == "—" { return "Play a chord: the bass and pads come in" }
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
                                "padSound": padSound.rawValue, "guitarThru": guitarThru,
                                "guitarVolume": guitarVolume, "masterVolume": masterVolume]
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
        guitarThru = d["guitarThru"] as? Bool ?? guitarThru
        guitarVolume = d["guitarVolume"] as? Double ?? guitarVolume
        masterVolume = d["masterVolume"] as? Double ?? masterVolume
    }
}
