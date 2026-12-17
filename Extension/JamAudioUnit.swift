import AVFoundation
import AudioToolbox
import os

/// PedalJam as an AUv3 music effect on the guitar's channel: it hears the guitar (its input, or Logic's Side Chain on
/// bus 1 when that carries audio), passes it through and adds the bass and the pads at the host's tempo; Play follows
/// the host's transport (and the plug-in's own Play).
public final class JamAudioUnit: AUAudioUnit, @unchecked Sendable {
    static let log = Logger(subsystem: "com.pedaljam.app.au", category: "audio")

    let jam = JamEngine()
    let kits: JamKits
    private var outputBus: AUAudioUnitBus!
    private var mainInputBus: AUAudioUnitBus!
    private var sideChainBus: AUAudioUnitBus!
    private var _inputBusses: AUAudioUnitBusArray!
    private var _outputBusses: AUAudioUnitBusArray!
    private var _parameterTree: AUParameterTree!

    // Render-time buffers (allocated in `allocateRenderResources`).
    private var mainIn: InputPull?
    private var sideIn: InputPull?
    private var guitarL: UnsafeMutablePointer<Float>?
    private var guitarR: UnsafeMutablePointer<Float>?
    private var outL: UnsafeMutablePointer<Float>?
    private var outR: UnsafeMutablePointer<Float>?
    private var sideL: UnsafeMutablePointer<Float>?
    private var sideR: UnsafeMutablePointer<Float>?
    private var maxFrames = 4096
    /// Frames the Side Chain stays the source after it last carried audio.
    private var sideHold = 0
    /// The inputs as the UI shows them: each one's level, whether the host connected it, and the one heard.
    private let mainLevel = AtomicFloat(0), sideLevel = AtomicFloat(0)
    private let mainConnected = AtomicInt(0), sideConnected = AtomicInt(0)
    private let heardSource = AtomicInt(0)   // 0 none, 1 input, 2 side chain
    /// The Guitar card's meters: the channel's input and the Side Chain, each on its own.
    private let mainMeter = PeakMeter(), sideMeter = PeakMeter()
    public var inputStatus: JamInputStatus {
        var st = JamInputStatus()
        st.inputLevel = mainLevel.value; st.sideChainLevel = sideLevel.value
        st.inputPeak = mainMeter.take(); st.inputRMS = mainMeter.rms
        st.sideChainPeak = sideMeter.take(); st.sideChainRMS = sideMeter.rms
        st.inputConnected = mainConnected.value != 0; st.sideChainConnected = sideConnected.value != 0
        let h = heardSource.value
        st.heard = h == 1 ? .input : h == 2 ? .sideChain : nil
        st.hasSideChain = true
        return st
    }

    public override init(componentDescription: AudioComponentDescription,
                         options: AudioComponentInstantiationOptions = []) throws {
        kits = JamKits(engine: jam)
        try super.init(componentDescription: componentDescription, options: options)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        outputBus = try AUAudioUnitBus(format: format)
        outputBus.maximumChannelCount = 2
        outputBus.name = "Output"
        mainInputBus = try AUAudioUnitBus(format: format)
        mainInputBus.maximumChannelCount = 2
        mainInputBus.name = "Input"
        sideChainBus = try AUAudioUnitBus(format: format)
        sideChainBus.maximumChannelCount = 2
        sideChainBus.name = "Side Chain"
        _outputBusses = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
        _inputBusses = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [mainInputBus, sideChainBus])
        maximumFramesToRender = 4096
        jam.set(.hostSync, 1)
        _parameterTree = makeParameterTree()
        kits.selectBass(id: kits.requestedBass)
        kits.selectPad(id: (PadSound(rawValue: Int(jam.get(.padSound))) ?? .shimmer).kitID)
    }

    public override var parameterTree: AUParameterTree? {
        get { _parameterTree }
        set { /* fixed tree */ }
    }
    public override var inputBusses: AUAudioUnitBusArray { _inputBusses }
    public override var outputBusses: AUAudioUnitBusArray { _outputBusses }
    /// Mono or stereo in, stereo out.
    public override var channelCapabilities: [NSNumber]? { [1, 2, 2, 2] }
    public override var supportsUserPresets: Bool { true }

    private static let names: [JamParam: String] = [
        .volume: "Volume", .tempo: "Tempo", .hostSync: "Follow Host Tempo", .bassOn: "Bass", .bassVolume: "Bass Level",
        .bassStyle: "Bass Style", .padOn: "Pads", .padVolume: "Pads Level", .padSound: "Pads Sound",
        .guitarThru: "Guitar Through", .playing: "Play", .inputSource: "Guitar Input", .guitarLevel: "Guitar Level",
        .padChange: "Pads Change", .playAhead: "Play Ahead", .chordChanges: "Chord Changes",
    ]

    private func makeParameterTree() -> AUParameterTree {
        let params: [AUParameter] = JamParam.allCases.map { p in
            let (lo, hi, unit, strings): (Float, Float, AudioUnitParameterUnit, [String]?) = switch p {
            case .volume, .bassVolume, .padVolume, .guitarLevel: (0, 1.5, .linearGain, nil)
            case .tempo: (30, 300, .BPM, nil)
            case .hostSync, .bassOn, .padOn, .guitarThru, .playing, .playAhead: (0, 1, .boolean, nil)
            case .bassStyle: (0, Float(BassStyle.allCases.count - 1), .indexed, BassStyle.allCases.map(\.name))
            case .padSound: (0, Float(PadSound.count - 1), .indexed, PadSound.allCases.map(\.name))
            case .inputSource: (0, Float(JamInputSource.allCases.count - 1), .indexed, JamInputSource.allCases.map(\.name))
            case .padChange: (0, Float(PadChange.allCases.count - 1), .indexed, PadChange.allCases.map(\.name))
            case .chordChanges: (0, Float(ChordChanges.allCases.count - 1), .indexed, ChordChanges.allCases.map(\.name))
            }
            let prm = AUParameterTree.createParameter(
                withIdentifier: String(describing: p), name: Self.names[p] ?? "\(p)", address: p.rawValue,
                min: lo, max: hi, unit: unit, unitName: nil,
                flags: [.flag_IsReadable, .flag_IsWritable], valueStrings: strings, dependentParameters: nil)
            prm.value = jam.get(p)
            return prm
        }
        let tree = AUParameterTree.createTree(withChildren: params)
        let jam = self.jam, kits = self.kits
        tree.implementorValueObserver = { param, value in
            guard let p = JamParam(rawValue: param.address) else { return }
            jam.set(p, value)
            if p == .padSound || p == .padOn {
                let s = PadSound(rawValue: Int(jam.get(.padSound))) ?? .shimmer
                kits.selectPad(id: jam.get(.padOn) >= 0.5 ? s.kitID : nil)
            }
        }
        tree.implementorValueProvider = { param in
            JamParam(rawValue: param.address).map { jam.get($0) } ?? 0
        }
        return tree
    }

    /// Writes a parameter as the host sees it (the UI's changes).
    func setParameter(_ p: JamParam, _ v: Float) {
        _parameterTree.parameter(withAddress: p.rawValue)?.value = v
    }

    // MARK: State: the parameters (by the tree) and the bass kit

    public override var fullState: [String: Any]? {
        get {
            var s = super.fullState ?? [:]
            s["pedaljam.bassKitID"] = kits.requestedBass ?? ""
            return s
        }
        set {
            super.fullState = newValue
            if let id = newValue?["pedaljam.bassKitID"] as? String { kits.selectBass(id: id.isEmpty ? nil : id) }
        }
    }

    // MARK: Render resources

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        maxFrames = Int(maximumFramesToRender)
        let rate = outputBus.format.sampleRate
        jam.prepare(sampleRate: rate)
        freeBuffers()
        func buf() -> UnsafeMutablePointer<Float> {
            let p = UnsafeMutablePointer<Float>.allocate(capacity: maxFrames); p.initialize(repeating: 0, count: maxFrames); return p
        }
        guitarL = buf(); guitarR = buf(); outL = buf(); outR = buf(); sideL = buf(); sideR = buf()
        mainIn = InputPull(bus: mainInputBus, maxFrames: maximumFramesToRender)
        sideIn = InputPull(bus: sideChainBus, maxFrames: maximumFramesToRender)
        sideHold = 0
        Self.log.notice("PedalJam render resources: \(Int(rate)) Hz, \(self.maxFrames) frames")
    }

    public override func deallocateRenderResources() {
        freeBuffers()
        super.deallocateRenderResources()
    }

    private func freeBuffers() {
        for p in [guitarL, guitarR, outL, outR, sideL, sideR] { p?.deallocate() }
        guitarL = nil; guitarR = nil; outL = nil; outR = nil; sideL = nil; sideR = nil
        mainIn = nil; sideIn = nil
    }

    // MARK: Render

    public override var internalRenderBlock: AUInternalRenderBlock {
        unowned(unsafe) let au = self
        let jam = self.jam
        return { _, timestamp, frameCount, _, outputData, eventList, pullInput in
            let frames = Int(frameCount)
            guard frames <= au.maxFrames, let gL = au.guitarL, let gR = au.guitarR, let oL = au.outL, let oR = au.outR,
                  let sL = au.sideL, let sR = au.sideR
            else { return kAudioUnitErr_TooManyFramesToProcess }

            // Parameter events (automation).
            var ev = eventList
            while let e = ev {
                if e.pointee.head.eventType == .parameter || e.pointee.head.eventType == .parameterRamp {
                    let p = e.pointee.parameter
                    if let a = JamParam(rawValue: p.parameterAddress) { jam.set(a, p.value) }
                }
                ev = UnsafePointer(e.pointee.head.next)
            }

            // The guitar: the source chosen (Auto: the Side Chain while it carries audio, else the channel's input).
            // Both are pulled for their meters; the one heard goes to the engine.
            let source = JamInputSource(rawValue: jam.inputSource.value) ?? .auto
            var mainOK = false, sideOK = false
            var mainPeak: Float = 0, sidePeak: Float = 0
            if let pull = pullInput {
                if let side = au.sideIn, side.pull(bus: 1, frames: frames, timestamp: timestamp, block: pull, left: sL, right: sR) {
                    sideOK = true
                    for i in 0..<frames { sidePeak = max(sidePeak, abs(sL[i]), abs(sR[i])) }
                    au.sideMeter.feed(sL, sR, frames: frames, sampleRate: jam.sampleRateForHold)
                }
                if let main = au.mainIn, main.pull(bus: 0, frames: frames, timestamp: timestamp, block: pull, left: gL, right: gR) {
                    mainOK = true
                    for i in 0..<frames { mainPeak = max(mainPeak, abs(gL[i]), abs(gR[i])) }
                    au.mainMeter.feed(gL, gR, frames: frames, sampleRate: jam.sampleRateForHold)
                }
            }
            au.sideHold = sidePeak > 0.0001 ? Int(jam.sampleRateForHold * 2) : max(au.sideHold - frames, 0)
            let useSide = sideOK && (source == .sideChain || (source == .auto && au.sideHold > 0))
            let haveGuitar = useSide || (mainOK && source != .sideChain)
            au.mainConnected.value = mainOK ? 1 : 0
            au.sideConnected.value = sideOK ? 1 : 0
            au.mainLevel.value = max(mainPeak, au.mainLevel.value * 0.85)
            au.sideLevel.value = max(sidePeak, au.sideLevel.value * 0.85)
            au.heardSource.value = !haveGuitar ? 0 : useSide ? 2 : 1
            if !mainOK { gL.update(repeating: 0, count: frames); gR.update(repeating: 0, count: frames) }
            // Heard: the source chosen; passed through: always the channel's own audio.
            let hearL: UnsafePointer<Float>? = useSide ? UnsafePointer(sL) : haveGuitar ? UnsafePointer(gL) : nil
            let hearR: UnsafePointer<Float>? = useSide ? UnsafePointer(sR) : haveGuitar ? UnsafePointer(gR) : nil

            var hostTempo: Double?
            if let ctx = au.musicalContextBlock {
                var bpm = 0.0
                if ctx(&bpm, nil, nil, nil, nil, nil), bpm > 0 { hostTempo = bpm }
            }
            var hostPlaying: Bool?
            if let tb = au.transportStateBlock {
                var flags = AUHostTransportStateFlags()
                if tb(&flags, nil, nil, nil) { hostPlaying = flags.contains(.moving) }
            }
            jam.render(frames: frames, inputL: hearL, inputR: hearR, thruL: gL, thruR: gR, left: oL, right: oR,
                       hostTempo: hostTempo, hostPlaying: hostPlaying)

            // Into the host's buffers: planar stereo, interleaved stereo (Logic), or mono.
            let abl = UnsafeMutableAudioBufferListPointer(outputData)
            guard abl.count >= 1 else { return noErr }
            if abl[0].mData == nil { abl[0].mData = UnsafeMutableRawPointer(oL) }
            if abl.count > 1 && abl[1].mData == nil { abl[1].mData = UnsafeMutableRawPointer(oR) }
            let l = abl[0].mData!.assumingMemoryBound(to: Float.self)
            if abl.count == 1 && abl[0].mNumberChannels >= 2 {
                for i in 0..<frames { l[2 * i] = oL[i]; l[2 * i + 1] = oR[i] }
            } else if abl.count > 1, let rr = abl[1].mData {
                let r = rr.assumingMemoryBound(to: Float.self)
                if l != oL { l.update(from: oL, count: frames) }
                if r != oR { r.update(from: oR, count: frames) }
            } else {
                for i in 0..<frames { l[i] = 0.5 * (oL[i] + oR[i]) }
            }
            return noErr
        }
    }
}

/// Pulls one input bus into our own buffers (mono or stereo, planar or interleaved).
final class InputPull {
    private let buffer: AVAudioPCMBuffer
    private let channels: Int
    private let interleaved: Bool

    init?(bus: AUAudioUnitBus, maxFrames: AUAudioFrameCount) {
        guard bus.isEnabled, let b = AVAudioPCMBuffer(pcmFormat: bus.format, frameCapacity: maxFrames) else { return nil }
        buffer = b
        channels = Int(bus.format.channelCount)
        interleaved = bus.format.isInterleaved
    }

    /// True when the host delivered audio.
    func pull(bus: Int, frames: Int, timestamp: UnsafePointer<AudioTimeStamp>, block: AURenderPullInputBlock,
              left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) -> Bool {
        let abl = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let original = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        for i in 0..<abl.count {
            abl[i].mData = original[i].mData
            abl[i].mDataByteSize = UInt32(frames * MemoryLayout<Float>.size * (interleaved ? channels : 1))
        }
        var flags = AudioUnitRenderActionFlags()
        guard block(&flags, timestamp, AUAudioFrameCount(frames), bus, buffer.mutableAudioBufferList) == noErr,
              let d0 = abl[0].mData?.assumingMemoryBound(to: Float.self) else { return false }
        if interleaved && channels >= 2 {
            for i in 0..<frames { left[i] = d0[2 * i]; right[i] = d0[2 * i + 1] }
        } else {
            left.update(from: d0, count: frames)
            if abl.count > 1, let d1 = abl[1].mData?.assumingMemoryBound(to: Float.self) { right.update(from: d1, count: frames) }
            else { right.update(from: d0, count: frames) }
        }
        return true
    }
}
