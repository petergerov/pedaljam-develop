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

    var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model, mixerShown: $mixerShown)
                .zIndex(1)
            ScrollView {
                VStack(spacing: 14) {
                    ChordDisplay(model: model)
                    TransportRow(model: model)
                    InputCard(model: model)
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
                try? await Task.sleep(for: .milliseconds(80))
            }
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

    var body: some View {
        HStack(spacing: 10) {
            Text("PedalJam").font(.headline)
            Text("BETA").font(.system(size: 9, weight: .bold, design: .rounded))
                .padding(.horizontal, 5).padding(.vertical, 1)
                .foregroundStyle(JamTheme.accent)
                .overlay(Capsule().stroke(JamTheme.accent.opacity(0.7), lineWidth: 1))
            Spacer()
            OutputMeter(level: model.outputLevel)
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

private struct OutputMeter: View {
    let level: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(JamTheme.panelHi)
                Capsule().fill(level > 0.95 ? Color.red : JamTheme.accent).frame(width: g.size.width * min(level, 1))
            }
        }
        .frame(width: 60, height: 5)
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
            HStack(spacing: 8) {
                if let h = model.heard { Text("hears \(h)").foregroundStyle(JamTheme.dim) }
                if model.learning { Text("LEARNING").font(.caption2.bold()).foregroundStyle(JamTheme.accent) }
            }
            .font(.callout)
            Text(model.hint)
                .font(.callout.weight(.medium))
                .multilineTextAlignment(.center)
                .foregroundStyle(model.followed == "—" || model.guitarLevel < 0.003 ? JamTheme.accent : JamTheme.dim)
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
                    Text("\(Int(model.hostTempo ?? model.tempo))").font(.system(size: 20, weight: .bold, design: .monospaced))
                    Text(model.hostTempo != nil ? "BPM · HOST" : "BPM").font(.system(size: 9, design: .monospaced)).foregroundStyle(JamTheme.dim)
                }
                .frame(minWidth: 62)
                Button { model.tempo = min(300, model.tempo + 1); model.apply() } label: { Image(systemName: "plus").frame(width: 30, height: 36) }
            }
            .buttonStyle(.bordered)
            .disabled(model.hostTempo != nil)
            Button("Tap") { model.tap() }
                .buttonStyle(.bordered)
                .frame(minHeight: 36)
                .disabled(model.hostTempo != nil)
                .help("Tap the tempo")
        }
    }
}

// MARK: - The guitar

private struct InputCard: View {
    @Bindable var model: JamModel
    var body: some View {
        Card(title: "Guitar", help: model.isPlugIn ? Self.pluginHelp : Self.appHelp) {
            if model.isPlugIn {
                Picker("Listen to", selection: Binding(get: { model.inputSource }, set: { model.inputSource = $0; model.apply() })) {
                    ForEach(JamInputSource.allCases, id: \.rawValue) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                InputMeter(name: "Track Input", level: model.inputs.inputLevel, connected: model.inputs.inputConnected,
                           heard: model.inputs.heard == .input)
                InputMeter(name: "Side Chain", level: model.inputs.sideChainLevel, connected: model.inputs.sideChainConnected,
                           heard: model.inputs.heard == .sideChain)
            } else {
                AudioInterfaceRows(model: model)
                InputMeter(name: "In \(model.audioSettings.inputChannel + 1)", level: Float(model.guitarLevel),
                           connected: model.inputs.inputConnected, heard: model.inputs.heard != nil)
            }
            Toggle("Hear my guitar through PedalJam", isOn: Binding(get: { model.guitarThru }, set: { model.guitarThru = $0; model.apply() }))
                .help(model.isPlugIn ? "Off: PedalJam plays only the bass and pads (the guitar goes on another channel)."
                                     : "Off when you hear your guitar another way (an amp, your interface's direct monitoring).")
        }
    }

    static let appHelp = """
        Plug your guitar into your audio interface, then choose here: the interface, the input your guitar is on \
        (In 1, In 2 …) and where PedalJam plays (Output). Allow the microphone when asked: that is how PedalJam \
        hears the guitar. Clean guitar works best; heavy distortion makes chords harder to hear.
        """
    static let pluginHelp = """
        Auto: the Side Chain while something plays on it, else this channel's own audio. Track Input: always this \
        channel (PedalJam on your guitar's channel). Side Chain: a guitar from another track (Logic: the Side Chain \
        menu in the plug-in's header). Your channel's own audio is what passes through.
        """
}

/// The app's audio: the interface, the guitar's input channel, and the output.
private struct AudioInterfaceRows: View {
    @Bindable var model: JamModel
    var body: some View {
        Picker("Interface", selection: Binding(get: { model.audioSettings.inputDevice }, set: { model.setInputDevice($0) })) {
            Text("System Default").tag(String?.none)
            ForEach(model.inputInterfaces) { Text($0.name).tag(Optional($0.id)) }
        }
        .help("The audio interface your guitar is plugged into")
        Picker("Guitar on", selection: Binding(get: { model.audioSettings.inputChannel }, set: { model.setInputChannel($0) })) {
            ForEach(0..<max(model.inputChannelCount, 1), id: \.self) { Text("In \($0 + 1)").tag($0) }
        }
        .help("The interface's input your guitar is on")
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

private struct InputMeter: View {
    let name: String
    let level: Float
    let connected: Bool
    let heard: Bool
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: heard ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(heard ? JamTheme.accent : JamTheme.dim)
            Text(name).frame(width: 88, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(JamTheme.panelHi)
                    Capsule().fill(heard ? JamTheme.accent : Color.white.opacity(0.4))
                        .frame(width: g.size.width * CGFloat(min(level * 3, 1)))
                }
            }
            .frame(height: 6)
            Text(connected ? (level > 0.003 ? "signal" : "silent") : "not connected")
                .font(.caption).foregroundStyle(JamTheme.dim)
                .frame(width: 92, alignment: .trailing)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name): \(connected ? (level > 0.003 ? "signal" : "silent") : "not connected")\(heard ? ", heard" : "")")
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
             help: "A held harmony under your guitar. It changes so softly you don't hear it: notes both chords share stay, the others move one by one, and a chord only heard is taken after it held for a moment. Celli and Contrabass play recordings (the Cello Section and Contrabass Arco kits).") {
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
