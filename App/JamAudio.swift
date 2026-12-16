import AVFoundation

/// The standalone app's audio: the chosen interface's input channel (the guitar) into the `JamEngine`, its output
/// (the guitar passed through, the bass and the pads) to the chosen output. An `AVAudioSinkNode` hears the input and
/// renders the engine; an `AVAudioSourceNode` plays what it rendered, through a small lock-free ring buffer.
final class JamAudio: @unchecked Sendable {
    /// The interfaces and the guitar's channel, kept across launches.
    struct Settings: Codable, Equatable {
        /// Device UIDs (macOS) or the input port's UID (iOS); nil: the system's.
        var inputDevice: String?
        var outputDevice: String?
        /// The input channel the guitar is on (0 = In 1).
        var inputChannel = 0
        /// Frames per audio cycle (the buffer size); nil: the system's.
        var bufferFrames: Int?

        /// The buffer sizes offered.
        static let bufferChoices = [64, 128, 256, 512, 1024]

        private static let key = "pedaljam.audio.v1"
        static func load() -> Settings {
            guard let d = UserDefaults.standard.data(forKey: key), let s = try? JSONDecoder().decode(Settings.self, from: d)
            else { return Settings() }
            return s
        }
        func save() { if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) } }
    }

    let jam = JamEngine()
    private var av = AVAudioEngine()
    private let ring = StereoRing(capacity: 8192)
    private let scratchL = UnsafeMutablePointer<Float>.allocate(capacity: 4096)
    private let scratchR = UnsafeMutablePointer<Float>.allocate(capacity: 4096)
    private(set) var running = false
    /// The input channel the guitar is on (audio thread).
    let inputChannel = Atomic<Int>(0)
    /// The input's channel count and the sample rate of the running engine.
    private(set) var inputChannels = 1
    private(set) var sampleRate: Double = 48000
    private(set) var settings = Settings.load()
    private var configObserver: NSObjectProtocol?
    /// Called (main thread) when the engine restarted by itself (an interface plugged in or out).
    var onRestart: (() -> Void)?

    deinit { scratchL.deallocate(); scratchR.deallocate() }

    /// Starts with `settings` (again, after a change: the engine is built anew).
    func start(_ settings: Settings) throws {
        stop()
        self.settings = settings
        settings.save()
        inputChannel.store(settings.inputChannel, ordering: .relaxed)
        av = AVAudioEngine()
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement,
                                options: [.defaultToSpeaker, .allowBluetoothA2DP, .mixWithOthers])
        let frames = settings.bufferFrames.map(Double.init) ?? 0.005 * max(session.sampleRate, 44100)
        try session.setPreferredIOBufferDuration(frames / max(session.sampleRate, 44100))
        try session.setActive(true)
        let port = settings.inputDevice.flatMap { uid in session.availableInputs?.first { $0.uid == uid } }
        try? session.setPreferredInput(port)
        try? session.setPreferredInputNumberOfChannels(session.maximumInputNumberOfChannels)
        #else
        if let uid = settings.outputDevice, let au = av.outputNode.audioUnit { AudioIO.setDevice(uid: uid, on: au) }
        if let uid = settings.inputDevice, let au = av.inputNode.audioUnit { AudioIO.setDevice(uid: uid, on: au) }
        if let frames = settings.bufferFrames {
            for uid in Set([inputDeviceUID, outputDeviceUID].compactMap { $0 }) { AudioIO.setBufferFrames(frames, uid: uid) }
        }
        #endif
        let input = av.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.channelCount > 0, inFormat.sampleRate > 0 else {
            throw NSError(domain: "PedalJam", code: 1, userInfo: [NSLocalizedDescriptionKey: "The interface has no audio input."])
        }
        sampleRate = inFormat.sampleRate
        inputChannels = Int(inFormat.channelCount)
        if settings.inputChannel >= inputChannels { inputChannel.store(0, ordering: .relaxed) }
        jam.prepare(sampleRate: sampleRate)
        let stereo = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!

        let sink = AVAudioSinkNode { [unowned self] timestamp, frames, abl -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: abl))
            let n = min(Int(frames), 4096)
            let ch = min(self.inputChannel.load(ordering: .relaxed), max(buffers.count - 1, 0))
            let input = buffers.count > ch ? buffers[ch].mData?.assumingMemoryBound(to: Float.self) : nil
            // When the input was taken: the MIDI Clock's beat is placed against it.
            let ts = timestamp.pointee
            let hostTime = ts.mFlags.contains(.hostTimeValid) && ts.mHostTime != 0 ? ts.mHostTime : nil
            self.jam.render(frames: n, inputL: input, inputR: input, left: self.scratchL, right: self.scratchR,
                            hostTempo: nil, hostPlaying: nil, hostTime: hostTime)
            self.ring.write(self.scratchL, self.scratchR, frames: n)
            return noErr
        }
        let source = AVAudioSourceNode(format: stereo) { [unowned self] _, _, frames, abl -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(abl)
            guard buffers.count >= 2, let l = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            self.ring.read(l, r, frames: Int(frames))
            return noErr
        }
        av.attach(sink)
        av.attach(source)
        // Every channel of the interface, so the guitar's channel can be picked.
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(inputChannels))
        let all = inputChannels <= 2 ? inFormat
            : layout.map { AVAudioFormat(standardFormatWithSampleRate: sampleRate, channelLayout: $0) } ?? inFormat
        av.connect(input, to: sink, format: all)
        av.connect(source, to: av.mainMixerNode, format: stereo)
        av.prepare()
        try av.start()
        running = true
        // An interface plugged in or out: start again with the same choices (the system's when one is gone).
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: av,
                                                                queue: .main) { [weak self] _ in
            guard let self else { return }
            try? self.start(self.settings)
            self.onRestart?()
        }
    }

    func stop() {
        if let o = configObserver { NotificationCenter.default.removeObserver(o); configObserver = nil }
        if running { av.stop() }
        running = false
    }

    // MARK: The interfaces

    /// Interfaces with inputs (macOS) or iOS's inputs (built-in, USB, headset …).
    var inputInterfaces: [InputInterface] {
        #if os(macOS)
        AudioIO.devices().filter { $0.inputs > 0 }.map { InputInterface(id: $0.uid, name: "\($0.name) (\($0.inputs) in)") }
        #else
        (AVAudioSession.sharedInstance().availableInputs ?? []).map { InputInterface(id: $0.uid, name: $0.portName) }
        #endif
    }

    /// Interfaces with outputs (macOS; iOS: the route, AirPlay picker).
    var outputInterfaces: [InputInterface] {
        #if os(macOS)
        AudioIO.devices().filter { $0.outputs > 0 }.map { InputInterface(id: $0.uid, name: "\($0.name) (\($0.outputs) out)") }
        #else
        []
        #endif
    }

    /// The buffer size in use (frames per cycle) and the sample rate.
    var bufferFrames: Int {
        #if os(macOS)
        inputDeviceUID.flatMap { AudioIO.bufferFrames(uid: $0) } ?? 512
        #else
        Int((AVAudioSession.sharedInstance().ioBufferDuration * AVAudioSession.sharedInstance().sampleRate).rounded())
        #endif
    }

    /// The buffer sizes the interface allows (nil: unknown, iOS: the system decides).
    var bufferRange: ClosedRange<Int>? {
        #if os(macOS)
        inputDeviceUID.flatMap { AudioIO.bufferFrameRange(uid: $0) }
        #else
        nil
        #endif
    }

    #if os(macOS)
    private var inputDeviceUID: String? { settings.inputDevice ?? AudioIO.defaultDeviceUID(input: true) }
    private var outputDeviceUID: String? { settings.outputDevice ?? AudioIO.defaultDeviceUID(input: false) }
    #endif

    /// The input interface in use, by name.
    var inputName: String {
        #if os(macOS)
        let uid = settings.inputDevice ?? AudioIO.defaultDeviceUID(input: true)
        return AudioIO.devices().first { $0.uid == uid }?.name ?? "System Default"
        #else
        return AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName ?? "Built-in"
        #endif
    }
}

/// Single producer (the input), single consumer (the output): stereo frames; silence when it runs dry.
final class StereoRing: @unchecked Sendable {
    private let l: UnsafeMutablePointer<Float>, r: UnsafeMutablePointer<Float>
    private let capacity: Int
    private let writePos = Atomic<Int>(0), readPos = Atomic<Int>(0)

    init(capacity: Int) {
        self.capacity = capacity
        l = .allocate(capacity: capacity); l.initialize(repeating: 0, count: capacity)
        r = .allocate(capacity: capacity); r.initialize(repeating: 0, count: capacity)
    }
    deinit { l.deallocate(); r.deallocate() }

    func write(_ a: UnsafePointer<Float>, _ b: UnsafePointer<Float>, frames: Int) {
        var w = writePos.load(ordering: .relaxed)
        let rd = readPos.load(ordering: .acquiring)
        // Full: drop the oldest (the output fell behind).
        if w - rd + frames > capacity { readPos.store(w + frames - capacity, ordering: .releasing) }
        for i in 0..<frames { l[w % capacity] = a[i]; r[w % capacity] = b[i]; w += 1 }
        writePos.store(w, ordering: .releasing)
    }

    func read(_ a: UnsafeMutablePointer<Float>, _ b: UnsafeMutablePointer<Float>, frames: Int) {
        var rd = readPos.load(ordering: .relaxed)
        let w = writePos.load(ordering: .acquiring)
        // Keep the latency low: more than two buffers waiting, skip ahead.
        if w - rd > 3 * frames { rd = w - frames }
        for i in 0..<frames {
            if rd < w { a[i] = l[rd % capacity]; b[i] = r[rd % capacity]; rd += 1 } else { a[i] = 0; b[i] = 0 }
        }
        readPos.store(rd, ordering: .releasing)
    }
}
