import SwiftUI
import UniformTypeIdentifiers

// PedalJam's one screen (the app and the plug-in): the chord it follows and what to do next, Play and the tempo, the
// guitar input, the bass and the pads; the speaker opens the mixer.

enum JamTheme {
    static let bg = Color(white: 0.08)
    static let panel = Color(white: 0.13)
    static let panelHi = Color(white: 0.2)
    static let accent = Color.orange
    static let dim = Color.white.opacity(0.55)
}

struct ContentView: View {
    @Bindable var model: JamModel
    @State private var importing = false
    @State private var mixerShown = false
    @State private var settingsShown = false

    var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model, mixerShown: $mixerShown, settingsShown: $settingsShown)
                .zIndex(1)
            MeterStrip(model: model)
            ScrollView {
                VStack(spacing: 14) {
                    ChordDisplay(model: model)
                    TransportRow(model: model)
                    if !model.isPlugIn { ClockCard(model: model) }
                    InputCard(model: model, settingsShown: $settingsShown)
                    BassCard(model: model)
                    PadCard(model: model, importing: $importing)
                }
                .padding(16)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .simultaneousGesture(TapGesture().onEnded { if mixerShown { mixerShown = false } })
        }
        .background(JamTheme.bg)
        .preferredColorScheme(.dark)
        .tint(JamTheme.accent)
        .task {
            await model.start()
            while !Task.isCancelled {
                model.poll()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
        .sheet(isPresented: $settingsShown) {
            AudioSettingsView(model: model, done: { settingsShown = false })
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "pbkit") ?? .data],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.importKits(urls) }
        }
    }
}

// MARK: - Top bar and the mixer

private struct TopBar: View {
    @Bindable var model: JamModel
    @Binding var mixerShown: Bool
    @Binding var settingsShown: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text("PedalJam").font(.headline)
            Text("BETA").font(.system(size: 9, weight: .bold, design: .rounded))
                .padding(.horizontal, 5).padding(.vertical, 1)
                .foregroundStyle(JamTheme.accent)
                .overlay(Capsule().stroke(JamTheme.accent.opacity(0.7), lineWidth: 1))
            Spacer()
            Button { withAnimation(.easeInOut(duration: 0.15)) { mixerShown.toggle() } } label: {
                Image(systemName: speakerSymbol)
                    .font(.system(size: 17))
                    .frame(width: 40, height: 36)
                    .background(mixerShown ? JamTheme.accent.opacity(0.25) : JamTheme.panel, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Mixer: volume, guitar, bass and pads")
            .accessibilityLabel("Mixer")
            // A drop-down of its own under the speaker (a popover from a plug-in's view is clipped by some hosts).
            .overlay(alignment: .topTrailing) {
                if mixerShown {
                    MixerPanel(model: model)
                        .background(JamTheme.panel, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(JamTheme.panelHi, lineWidth: 1))
                        .shadow(color: .black.opacity(0.5), radius: 14, y: 6)
                        .offset(y: 46)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            if !model.isPlugIn {
                Button { settingsShown = true } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 17))
                        .frame(width: 40, height: 36)
                        .background(JamTheme.panel, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Audio Settings: interface, guitar input, output, buffer size")
                .accessibilityLabel("Audio Settings")
            }
            HelpButton(title: "PedalJam", text: """
                PedalJam plays a bass line and pads that follow the chords you play on your guitar.

                1. Get your guitar in: in the app, choose the input your guitar is plugged into; as a plug-in, put \
                PedalJam on your guitar's channel (or send the guitar to its Side Chain).
                2. Press Play (the plug-in also starts with the host).
                3. Play a chord. The bass and the pads take it and follow every change; once a progression comes \
                round again, PedalJam expects the next chord.

                The speaker opens the mixer: the whole volume, your guitar, the bass and the pads.
                """)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(JamTheme.bg)
    }

    private var speakerSymbol: String {
        switch model.masterVolume {
        case ..<0.005: "speaker.slash.fill"
        case ..<0.4: "speaker.wave.1.fill"
        case ..<0.9: "speaker.wave.2.fill"
        default: "speaker.wave.3.fill"
        }
    }
}

/// The front screen's meters: IN (the guitar heard; the plug-in: its track or the Side Chain) and OUT (PedalJam's
/// output), with their scale. Tap: the clip lights go out.
private struct MeterStrip: View {
    let model: JamModel
    var body: some View {
        VStack(spacing: 4) {
            LevelMeter(label: "IN", state: model.inMeter)
            LevelMeter(label: "OUT", state: model.outMeter)
            MeterScale()
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .frame(maxWidth: 592)
        .frame(maxWidth: .infinity)
        .background(JamTheme.bg)
        .contentShape(Rectangle())
        .onTapGesture { model.resetClips() }
        .help("Levels in dBFS: the bar is the loudness (RMS), the light part behind it the peaks, the line and the number the highest peak. Red: too loud (tap to clear).")
    }
}

/// The meters' geometry: −60…0 dB in 1 dB segments, the label's and the number's columns.
private enum MeterLayout {
    static let floor = MeterState.floor
    static let labelWidth: CGFloat = 28
    static let numberWidth: CGFloat = 44
    static let spacing: CGFloat = 8
    static let segments = Int(-MeterState.floor)
    static func x(_ db: Double, width w: CGFloat) -> CGFloat { w * CGFloat(min(max((db - floor) / -floor, 0), 1)) }
    /// A segment's colour by the dB at its top: green to −12, amber to −3, red above.
    static func color(_ top: Double) -> Color {
        top > -3 ? Color(red: 1, green: 0.23, blue: 0.19) : top > -12 ? Color(red: 1, green: 0.78, blue: 0.1)
                 : Color(red: 0.2, green: 0.82, blue: 0.4)
    }
}

/// One meter: a row of 1 dB segments; lit to the RMS, dimly lit to the peak, the held peak one bright segment.
private struct LevelMeter: View {
    let label: String
    let state: MeterState
    /// Without a label (empty): the bar starts at the left.
    var showsLabel: Bool { !label.isEmpty }

    var body: some View {
        HStack(spacing: MeterLayout.spacing) {
            if showsLabel {
                Text(label)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(JamTheme.dim)
                    .frame(width: MeterLayout.labelWidth, alignment: .leading)
            }
            Canvas { ctx, size in
                let n = MeterLayout.segments
                let step = size.width / CGFloat(n)
                let gap: CGFloat = step > 4 ? 1 : 0.5
                let holdSegment = state.hold > MeterState.floor + 0.5 ? Int((state.hold - MeterState.floor).rounded(.up)) - 1 : -1
                for i in 0..<n {
                    let top = MeterState.floor + Double(i + 1)        // the segment's upper dB
                    let rect = CGRect(x: CGFloat(i) * step, y: 0, width: step - gap, height: size.height)
                    let color = MeterLayout.color(top)
                    let shade: GraphicsContext.Shading
                    if top <= state.rms + 0.5 || i == holdSegment {
                        shade = .color(color)
                    } else if top <= state.peak + 0.5 {
                        shade = .color(color.opacity(0.38))
                    } else {
                        shade = .color(Color.white.opacity(0.07))
                    }
                    ctx.fill(Path(rect), with: shade)
                }
            }
            .frame(height: 6)
            Text(state.hold <= MeterState.floor + 0.5 ? "−∞" : String(format: "%.1f", state.hold))
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(state.clip ? Color.white : JamTheme.dim)
                .frame(width: MeterLayout.numberWidth - 6, alignment: .trailing)
                .padding(.horizontal, 3)
                .background(state.clip ? MeterLayout.color(0) : Color.clear, in: RoundedRectangle(cornerRadius: 3))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label == "OUT" ? "Output level" : "Input level")
        .accessibilityValue(state.hold <= MeterState.floor + 0.5 ? "silent"
                            : String(format: "peak %.0f dB%@", state.hold, state.clip ? ", clipping" : ""))
    }
}

/// The dB marks under the meters.
private struct MeterScale: View {
    var body: some View {
        HStack(spacing: MeterLayout.spacing) {
            Color.clear.frame(width: MeterLayout.labelWidth, height: 1)
            GeometryReader { g in
                ForEach([-48.0, -36, -24, -18, -12, -6, -3, 0], id: \.self) { d in
                    Text(d == 0 ? "0" : "\(Int(d))")
                        .font(.system(size: 8, design: .monospaced))
                        .foregroundStyle(JamTheme.dim.opacity(0.8))
                        .fixedSize()
                        .position(x: MeterLayout.x(d, width: g.size.width) - (d == 0 ? 3 : 0), y: 5)
                }
            }
            .frame(height: 10)
            Color.clear.frame(width: MeterLayout.numberWidth, height: 1)
        }
        .accessibilityHidden(true)
    }
}

/// The mixer: the whole volume, and the guitar (passed through), the bass and the pads.
private struct MixerPanel: View {
    @Bindable var model: JamModel
    var body: some View {
        HStack(alignment: .bottom, spacing: 14) {
            LevelStrip(title: "Volume", value: bind(\.masterVolume))
            Divider().frame(height: 220)
            LevelStrip(title: "Guitar", value: bind(\.guitarVolume), off: model.guitarThru ? nil : "Off")
            LevelStrip(title: "Bass", value: bind(\.bassVolume), off: model.bassOn ? nil : "Off")
            LevelStrip(title: "Pads", value: bind(\.padVolume), off: model.padOn ? nil : "Off")
        }
        .padding(16)
        .fixedSize()
    }

    private func bind(_ k: ReferenceWritableKeyPath<JamModel, Double>) -> Binding<Double> {
        Binding(get: { model[keyPath: k] }, set: { model[keyPath: k] = $0; model.apply() })
    }
}

/// One channel of the mixer: its level on top, the slider, its name ("Off" when that part is switched off).
private struct LevelStrip: View {
    let title: String
    @Binding var value: Double
    var off: String? = nil
    var body: some View {
        VStack(spacing: 8) {
            Text(off ?? "\(Int((value * 100).rounded()))%")
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(off == nil ? .white : JamTheme.dim)
            VerticalSlider(value: $value, label: title)
                .opacity(off == nil ? 1 : 0.4)
                .disabled(off != nil)
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(JamTheme.dim)
        }
        .frame(width: 64)
    }
}

/// A slider standing up: drag up for louder; a mark at 100 %, snapped to near it.
private struct VerticalSlider: View {
    @Binding var value: Double
    var label: String

    var body: some View {
        GeometryReader { g in
            let h = g.size.height
            let fraction = min(max(value, 0), 1.5) / 1.5
            ZStack(alignment: .bottom) {
                Capsule().fill(JamTheme.panelHi)
                Capsule().fill(JamTheme.accent).frame(height: max(6, h * fraction))
                Rectangle().fill(Color.white.opacity(0.6)).frame(width: 30, height: 1.5).offset(y: -h / 1.5)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                var new = (1 - min(max(v.location.y / h, 0), 1)) * 1.5
                if abs(new - 1) < 0.03 { new = 1 }
                value = new
            })
        }
        .frame(width: 40, height: 180)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int(value * 100)) percent")
        .accessibilityAdjustableAction { dir in
            switch dir {
            case .increment: value = min(1.5, value + 0.05)
            case .decrement: value = max(0, value - 0.05)
            @unknown default: break
            }
        }
    }
}

// MARK: - The chord and what to do next

private struct ChordDisplay: View {
    let model: JamModel
    var body: some View {
        VStack(spacing: 8) {
            Text(model.followed)
                .font(.system(size: 76, weight: .bold, design: .rounded))
                .foregroundStyle(model.followed == "—" ? JamTheme.dim : JamTheme.accent)
                .lineLimit(1).minimumScaleFactor(0.5)
            HStack(spacing: 6) {
                ForEach(0..<4, id: \.self) { i in
                    Circle().fill(model.engineSaysPlaying && model.beat % 4 == i ? JamTheme.accent : Color.white.opacity(0.15))
                        .frame(width: 10, height: 10)
                }
            }
            // Always laid out (shown or not), so the screen below never moves.
            HStack(spacing: 8) {
                Text("hears \(model.heard ?? "—")")
                    .foregroundStyle(JamTheme.dim)
                    .opacity(model.heard == nil ? 0 : 1)
                Text(model.playingAhead ? "AHEAD" : "LEARNING")
                    .font(.caption2.bold())
                    .foregroundStyle(JamTheme.accent)
                    .opacity(model.playingAhead || model.learning ? 1 : 0)
            }
            .font(.callout)
            .frame(height: 20)
            .animation(.easeInOut(duration: 0.15), value: model.heard == nil)
            Text(model.hint)
                .font(.callout.weight(.medium))
                .multilineTextAlignment(.center)
                .lineLimit(2, reservesSpace: true)
                .foregroundStyle(model.followed == "—" || model.guitarSilent ? JamTheme.accent : JamTheme.dim)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .background(JamTheme.panel, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Play and the tempo

private struct TransportRow: View {
    @Bindable var model: JamModel
    var body: some View {
        HStack(spacing: 10) {
            Button {
                model.playing.toggle(); model.apply()
            } label: {
                Label(model.engineSaysPlaying ? "Stop" : "Play", systemImage: model.engineSaysPlaying ? "stop.fill" : "play.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 46)
            }
            .buttonStyle(.borderedProminent)
            .help(model.isPlugIn ? "Plays with the host's transport too" : "Start the beat: the bass and pads play to it")
            HStack(spacing: 4) {
                Button { model.tempo = max(30, model.tempo - 1); model.apply() } label: { Image(systemName: "minus").frame(width: 30, height: 36) }
                VStack(spacing: 0) {
                    Text("\(Int(model.shownTempo.rounded()))").font(.system(size: 20, weight: .bold, design: .monospaced))
                    Text(model.hostTempo != nil ? "BPM · HOST" : model.clockTempo != nil ? "BPM · CLOCK" : "BPM")
                        .font(.system(size: 9, design: .monospaced)).foregroundStyle(JamTheme.dim)
                }
                .frame(minWidth: 62)
                Button { model.tempo = min(300, model.tempo + 1); model.apply() } label: { Image(systemName: "plus").frame(width: 30, height: 36) }
            }
            .buttonStyle(.bordered)
            .disabled(model.tempoFromOutside)
            Button("Tap") { model.tap() }
                .buttonStyle(.bordered)
                .frame(minHeight: 36)
                .disabled(model.tempoFromOutside)
                .help("Tap the tempo")
        }
    }
}

// MARK: - The tempo from another app (MIDI Clock)

private struct ClockCard: View {
    @Bindable var model: JamModel
    var body: some View {
        Card(title: "Tempo From", help: Self.help) {
            Picker("Tempo from", selection: Binding(get: { model.clockSource }, set: { model.clockSource = $0; model.apply() })) {
                Text("PedalJam (own tempo)").tag(String?.none)
                Text("Any MIDI Clock").tag(Optional(MIDIClockInput.anySource))
                ForEach(model.clockSources, id: \.self) { Text($0).tag(Optional($0)) }
                if let s = model.clockSource, s != MIDIClockInput.anySource, !model.clockSources.contains(s) {
                    Text("\(s) (not there)").tag(Optional(s))
                }
            }
            .labelsHidden()
            if let status = model.clockStatus {
                HStack(spacing: 6) {
                    Circle().fill(model.clockRunning ? JamTheme.accent : model.clockTempo != nil ? Color.green : JamTheme.dim)
                        .frame(width: 8, height: 8)
                    Text(status).font(.caption).foregroundStyle(JamTheme.dim)
                }
            }
        }
    }

    static let help = """
        PedalJam can play to another app's beat. In PedalBeat turn on Settings › MIDI Out › MIDI Clock Out, then \
        choose "PedalBeat Clock" here: PedalJam takes PedalBeat's tempo, starts and stops with it, and plays its \
        bass on PedalBeat's beat. Turn PedalBeat's own bass and pads off. Any app or device that sends MIDI Clock \
        works the same way.
        """
}

// MARK: - The guitar

private struct InputCard: View {
    @Bindable var model: JamModel
    @Binding var settingsShown: Bool
    var body: some View {
        Card(title: "Guitar", help: model.isPlugIn ? Self.pluginHelp : Self.appHelp) {
            if model.isPlugIn {
                Picker("Listen to", selection: Binding(get: { model.inputSource }, set: { model.inputSource = $0; model.apply() })) {
                    ForEach(JamInputSource.allCases, id: \.rawValue) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                SourceMeter(name: "Track Input", state: model.trackMeter, connected: model.inputs.inputConnected,
                            heard: model.inputs.heard == .input, reset: model.resetClips)
                SourceMeter(name: "Side Chain", state: model.sideChainMeter, connected: model.inputs.sideChainConnected,
                            heard: model.inputs.heard == .sideChain, reset: model.resetClips)
            } else {
                SourceMeter(name: "In \(model.audioSettings.inputChannel + 1)", state: model.inMeter,
                            connected: model.inputs.inputConnected, heard: model.inputs.heard != nil, reset: model.resetClips)
                HStack {
                    Text("\(model.inputName) · \(model.bufferFrames) samples (\(model.milliseconds(model.bufferFrames)))")
                        .font(.caption).foregroundStyle(JamTheme.dim).lineLimit(1)
                    Spacer()
                    Button("Audio Settings…") { settingsShown = true }.buttonStyle(.bordered)
                }
            }
            HStack {
                Text("Chord changes")
                Spacer()
                Picker("Chord changes", selection: Binding(get: { model.chordChanges },
                                                           set: { model.chordChanges = $0; model.apply() })) {
                    ForEach(ChordChanges.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .help("Steady: the bass and pads take a chord once all the notes sounding say so. Fast: at a strum, the chord is heard from the notes just struck, the last chord's still ringing left out: a new chord comes sooner (Rock about 0.22 s, songs about 0.34 s), with a few more wrong changes (a colour note may sound like another chord).")
            Toggle("Play ahead when a part comes again", isOn: Binding(get: { model.playAhead }, set: { model.playAhead = $0; model.apply() }))
                .help("PedalJam learns the chords as you play. When a verse or chorus comes again and its chords come as learned, the bass and pads change on the learned beat, not after hearing the chord. Off: they always wait to hear it (a little later, a few wrong changes less).")
            Toggle("Hear my guitar through PedalJam", isOn: Binding(get: { model.guitarThru }, set: { model.guitarThru = $0; model.apply() }))
                .help(model.isPlugIn ? "Off: PedalJam plays only the bass and pads (the guitar goes on another channel)."
                                     : "Off when you hear your guitar another way (an amp, your interface's direct monitoring).")
        }
    }

    static let appHelp = """
        Plug your guitar into your audio interface, then choose in Audio Settings (the gear): the interface, the \
        input your guitar is on (In 1, In 2 …), where PedalJam plays (Output) and the buffer size. Allow the \
        microphone when asked: that is how PedalJam hears the guitar. Clean guitar works best; heavy distortion makes \
        chords harder to hear.
        """
    static let pluginHelp = """
        Auto: the Side Chain while something plays on it, else this channel's own audio. Track Input: always this \
        channel (PedalJam on your guitar's channel). Side Chain: a guitar from another track (Logic: the Side Chain \
        menu in the plug-in's header). Your channel's own audio is what passes through.
        """
}

/// The app's Audio Settings (the gear; macOS also ⌘,): the interface, the guitar's input, the output, the buffer size.
struct AudioSettingsView: View {
    @Bindable var model: JamModel
    /// Closes the sheet (nil: in the Settings window).
    var done: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            if let done {
                HStack {
                    Text("Audio Settings").font(.headline)
                    Spacer()
                    Button("Done", action: done).keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 4)
            }
            Form {
                Section("Guitar") {
                    AudioInterfaceRows(model: model, part: .input)
                    VStack(spacing: 4) {
                        LevelMeter(label: "IN", state: model.inMeter)
                        MeterScale()
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                    .onTapGesture { model.resetClips() }
                    LabeledContent("Signal", value: inputStatus)
                }
                Section("Output") {
                    AudioInterfaceRows(model: model, part: .output)
                }
                Section {
                    Picker("Buffer size", selection: Binding(get: { model.audioSettings.bufferFrames },
                                                             set: { model.setBufferFrames($0) })) {
                        Text(model.audioSettings.bufferFrames == nil ? "System (\(model.bufferFrames) samples)" : "System").tag(Int?.none)
                        ForEach(bufferChoices, id: \.self) { n in
                            Text("\(n) samples · \(model.milliseconds(n))").tag(Optional(n))
                        }
                    }
                    LabeledContent("In use", value: "\(model.bufferFrames) samples · \(model.milliseconds(model.bufferFrames)) at \(Int(model.sampleRate)) Hz")
                } header: {
                    Text("Latency")
                } footer: {
                    Text("Smaller: your guitar through PedalJam and the bass come sooner, for more CPU (crackles: take a larger one). The chord detection itself takes 0.2–0.5 s whatever the buffer.")
                }
                if let e = model.audioError {
                    Section { Text(e).foregroundStyle(JamTheme.accent) }
                }
            }
            .formStyle(.grouped)
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 460)
        #endif
        // The Settings window (⌘,) may be open without the main window: it keeps the meters moving itself.
        .task {
            guard done == nil else { return }
            while !Task.isCancelled {
                model.poll()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
        .preferredColorScheme(.dark)
        .tint(JamTheme.accent)
    }

    /// The guitar's input in words: which one, and whether it sounds, is quiet or too loud.
    private var inputStatus: String {
        let input = "In \(model.audioSettings.inputChannel + 1)"
        guard model.inputs.inputConnected else { return "\(input): not running" }
        if model.inMeter.clip { return "\(input): too loud, turn the input gain down" }
        if model.inMeter.hold <= MeterState.floor + 0.5 { return "\(input): silent" }
        if model.inMeter.hold < -40 { return "\(input): very quiet, turn the input gain up" }
        return "\(input): signal"
    }

    /// The sizes offered: those the interface allows (iOS: all, the system takes the nearest).
    private var bufferChoices: [Int] {
        JamAudio.Settings.bufferChoices.filter { model.bufferRange?.contains($0) ?? true }
    }
}

/// The app's audio: the interface and the guitar's input channel, or the output.
private struct AudioInterfaceRows: View {
    enum Part { case input, output }
    @Bindable var model: JamModel
    let part: Part
    var body: some View {
        if part == .input { inputRows } else { outputRows }
    }

    @ViewBuilder private var inputRows: some View {
        Picker("Interface", selection: Binding(get: { model.audioSettings.inputDevice }, set: { model.setInputDevice($0) })) {
            Text("System Default").tag(String?.none)
            ForEach(model.inputInterfaces) { Text($0.name).tag(Optional($0.id)) }
        }
        .help("The audio interface your guitar is plugged into")
        Picker("Guitar on", selection: Binding(get: { model.audioSettings.inputChannel }, set: { model.setInputChannel($0) })) {
            ForEach(0..<max(model.inputChannelCount, 1), id: \.self) { Text("In \($0 + 1)").tag($0) }
        }
        .help("The interface's input your guitar is on")
    }

    @ViewBuilder private var outputRows: some View {
        #if os(macOS)
        Picker("Output", selection: Binding(get: { model.audioSettings.outputDevice }, set: { model.setOutputDevice($0) })) {
            Text("System Default").tag(String?.none)
            ForEach(model.outputInterfaces) { Text($0.name).tag(Optional($0.id)) }
        }
        .help("Where PedalJam plays: your interface's outputs, headphones or the speakers")
        #else
        HStack {
            Text("Output")
            Spacer()
            RoutePicker().frame(width: 36, height: 30)
        }
        #endif
    }
}

#if os(iOS)
import AVKit
/// iOS's output picker (speaker, headphones, AirPlay; a USB interface is used when plugged in).
private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white
        v.activeTintColor = .orange
        return v
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
#endif

/// A guitar input in the Guitar card: whether it is the one heard, its name and state, and its meter (as the front
/// screen's). Tap: the clip light goes out.
private struct SourceMeter: View {
    let name: String
    let state: MeterState
    let connected: Bool
    let heard: Bool
    let reset: () -> Void

    private var status: String {
        guard connected else { return "not connected" }
        if state.clip { return "too loud" }
        return state.hold > -50 ? "signal" : "silent"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: heard ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(heard ? JamTheme.accent : JamTheme.dim)
                Text(name)
                Spacer()
                Text(status).font(.caption).foregroundStyle(state.clip ? MeterLayout.color(0) : JamTheme.dim)
            }
            .font(.callout)
            LevelMeter(label: "", state: state)
                .opacity(connected ? (heard ? 1 : 0.55) : 0.3)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: reset)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name): \(status)\(heard ? ", heard" : "")")
    }
}

// MARK: - Bass and pads

private struct BassCard: View {
    @Bindable var model: JamModel
    var body: some View {
        Card(title: "Bass", on: Binding(get: { model.bassOn }, set: { model.bassOn = $0; model.apply() }),
             help: "The bass plays the chord you play, in the rhythm you pick: Held (one long note), Roots, Root and Fifth, Pulse (eighths) or Walking. Sounds: real basses, a cello section and a contrabass; more as .pbkit kits (Import Kit under Pads).") {
            Picker("Rhythm", selection: Binding(get: { model.bassStyle }, set: { model.bassStyle = $0; model.apply() })) {
                ForEach(BassStyle.allCases, id: \.rawValue) { Text($0.name).tag($0) }
            }
            Picker("Sound", selection: Binding(get: { model.bassKitID }, set: { model.bassKitID = $0; model.apply() })) {
                ForEach(model.kitList, id: \.id) { Text($0.name).tag(Optional($0.id)) }
                Text("Synth Bass").tag(String?.none)
            }
        }
    }
}

private struct PadCard: View {
    @Bindable var model: JamModel
    @Binding var importing: Bool
    var body: some View {
        Card(title: "Pads", on: Binding(get: { model.padOn }, set: { model.padOn = $0; model.apply() }),
             help: "A held harmony under your guitar. Changes Quick: the pads move to a new chord with the bass, in a short crossfade. Smooth: so softly you don't hear it: notes both chords share stay, the others move one by one, and a chord only heard is taken after it held for a moment (a wrong guess passes unheard). Celli and Contrabass play recordings (the Cello Section and Contrabass Arco kits).") {
            Picker("Sound", selection: Binding(get: { model.padSound }, set: { model.padSound = $0; model.apply() })) {
                Section("Synthesized") {
                    ForEach(PadSound.allCases.filter { !$0.isSampled }, id: \.rawValue) { Text($0.name).tag($0) }
                }
                Section("Recorded strings") {
                    ForEach(PadSound.allCases.filter(\.isSampled), id: \.rawValue) { s in
                        Text(model.hasKit(s.kitID) ? s.name : "\(s.name) (kit missing)").tag(s)
                    }
                }
            }
            Text(model.padSound.about).font(.caption).foregroundStyle(JamTheme.dim)
            Picker("Changes", selection: Binding(get: { model.padChange }, set: { model.padChange = $0; model.apply() })) {
                ForEach(PadChange.allCases, id: \.rawValue) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Quick: the pads change with the bass. Smooth: a change is hidden, the voices move slowly one by one.")
            HStack {
                if model.padKitMissing {
                    Label("\(model.padSound.name) needs its kit (.pbkit).", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(JamTheme.accent)
                }
                Spacer()
                Button("Import Kit…") { importing = true }
                    .buttonStyle(.bordered)
                    .help("PedalBeat's bass kits (.pbkit): more basses, Cello Section and Contrabass Arco for the pads")
            }
        }
    }
}

// MARK: - Cards and help

private struct Card<Content: View>: View {
    let title: String
    var on: Binding<Bool>? = nil
    let help: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if let on {
                    Toggle(isOn: on) { Text(title).font(.headline) }.toggleStyle(.switch).fixedSize()
                } else {
                    Text(title).font(.headline)
                }
                Spacer()
                HelpButton(title: title, text: help)
            }
            if on?.wrappedValue ?? true { content }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(JamTheme.panel, in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct HelpButton: View {
    let title: String
    let text: String
    @State private var shown = false
    var body: some View {
        Button { shown = true } label: {
            Image(systemName: "questionmark.circle").font(.system(size: 16)).frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(JamTheme.dim)
        .accessibilityLabel("Help: \(title)")
        .popover(isPresented: $shown) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text(text).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(width: 320)
            .presentationCompactAdaptation(.popover)
        }
    }
}
