# PedalJam (experiment)

A bass player and pads that follow your guitar, without drums: PedalBeat's chord detection, Bass Follow, bass kits
and pads as a product of their own. An experiment (16.12.2026); PedalBeat keeps all of it.

## What it does

The guitar comes in (the app's audio input; the input channel is selectable). PedalBeat's chord follower hears the
chord (Basic Pitch on Core ML, `ChordDetector`, `ChordFollower`, `ChordMemory`, which learns a repeated
progression and then expects the next chord). A beat clock at the tempo (Play, BPM, Tap) plays:

- **Bass**: a written bar in C (`BassStyle`: Held, Roots, Root and Fifth, Pulse, Walking), moved to the chord heard
  keeping each note's degree (`BassFollow.transposed`), Instant: a chord taken between beats moves the note sounding.
  Sounds: PedalBeat's sampled bass kits (Electric Bass, Cello Section, Contrabass Arco, or any imported .pbkit) or
  the synth bass.
- **Pads**: `PadSynth` (docs/pads.md in PedalBeat): Shimmer, Glass, Cloud, Warm, Dark Drone, Strings, Celli,
  Contrabass; the change is hidden (held common tones, staggered slow crossfades, a heard chord taken after it held).
- The guitar passed through (switchable).

## The app's audio

Guitar card: **Interface** (macOS: every Core Audio device with inputs; iOS: the session's inputs: built-in, USB,
headset), **Guitar on** (In 1, In 2 … of that interface), **Output** (macOS: any device with outputs; iOS: the
system's route picker). A change builds the audio anew; an interface plugged in or out restarts it with the same
choices (the system's when one is gone). Kept across launches (`JamAudio.Settings`). The device code is PedalBeat's
(`App/AudioIO.swift`). Without microphone access PedalJam says where to allow it.

## The plug-in (AUv3)

**PedalJam: PedalJam**, a music effect (`aumf`, subtype `pjam`, manufacturer `PdJm`) for macOS and iOS, embedded in
the app (`Extension/`): put it on the guitar's channel (Logic, MainStage, GarageBand, AUM, Loopy Pro). It hears the
channel's own input, or Logic's Side Chain (bus 1) while that carries audio, passes the guitar through and adds the bass
and the pads at the host's tempo. It plays with the host's transport, or with its own Play (AUM without the transport
running). The same screen as the app; the parameters are in the host's tree (automation, the project), the bass kit in
the project's state. `auval -v aumf pjam PdJm` passes (16.12.2026).

**Guitar input** (the plug-in's Guitar card, parameter "Guitar Input"): Auto (the Side Chain while it carries audio,
else the track), Track Input, or Side Chain, with a meter for each and which one is heard. What passes through is
always the channel's own audio.

**Screen**: the chord followed, what to do next ("Press Play", "Play a chord", "No Side Chain connected…"), Play and
the tempo (the host's when it follows the host), the guitar, the bass and the pads, a "?" on every card. The speaker
opens the mixer: Volume, Guitar, Bass, Pads (vertical faders as in PedalBeat, 100 % marked). The app remembers its
settings; the plug-in keeps them in the project.

On a Mac: the app in `~/Applications` (or `/Applications`), opened once; if a host doesn't list it:
`pluginkit -e use -i com.pedaljam.app.au` (after replacing the app: `killall -9 AudioComponentRegistrar` too).

## Layout

| Folder | From PedalBeat (commit ff7cd38 on develop) | Changed here |
|---|---|---|
| `Core/ChordFollow/` | `Core/BassFollow/` (chord detection, follower, memory, predictor, Basic Pitch) | `SongFormSource` instead of `SongStore`; `SongChords` from a profile; `BassChord` copied out of `SongStore.swift`; Basic Pitch's model path |
| `Core/Bass/` | `BassSynth.swift`, `BassSampler.swift` | none |
| `Core/Pad/` | `PadSynth.swift` | none |
| `Core/KitFormat.swift` | the start of `SampleKit.swift` (the .pbkit format) | without the drums |
| `Core/Atomic.swift`, `PBAtomic.h`, `AtomicValues.swift`, `ResourceBundles.swift` | same | `AtomicValues`: the start of `DrumEngine.swift` |
| `Core/JamEngine.swift`, `Core/JamKits.swift` | new: the engine without songs and drums, the kit loader | |
| `App/` | new: SwiftUI app for macOS and iOS (`JamAudio`: AVAudioEngine input → engine → output) | |
| `Extension/` | new: the AUv3 (`JamAudioUnit`, `JamViewController`, `InputPull`), after PedalBeat's `Extension/` | |
| `Resources/BasicPitch` | `Extension/Resources/BasicPitch` (Apache 2.0, LICENSE) | |
| `Resources/BassKits` | built by PedalBeat's `Tools/KitBuilder`, gitignored (copy them in) | |
| `Tools/JamDemo` | new: guitar recordings through PedalJam to WAV, and how often it follows the played chord | |

The copies drift from PedalBeat. If PedalJam stays, the shared code (ChordFollow, Bass, Pad, KitFormat) belongs in
one Swift package both projects use.

## Build

```sh
xcodegen generate
xcodebuild -project PedalJam.xcodeproj -scheme PedalJam-macOS -configuration Release \
  -destination "generic/platform=macOS" -derivedDataPath build/dd-macOS CODE_SIGNING_ALLOWED=NO build
# iOS: -scheme PedalJam-iOS -destination "generic/platform=iOS"
```

Signed for this Mac (Developer ID): see `build/PedalJam.app` after
`xcodebuild … CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" build`.

## Measure

```sh
swiftc -O -import-objc-header Core/PedalJam-Bridging-Header.h -I Core -D PEDALBEAT_NO_ORT \
  Core/*.swift Core/*/*.swift Tools/JamDemo/main.swift -o build/jamdemo
./build/jamdemo build/jam-demo ../pedalbeat-data/datasets/guitarset/audio_mono-mic/00_BN1-129-Eb_comp_mic.wav
# JAM_PAD=celli JAM_STYLE=walking for other sounds
```

16.12.2026, three GuitarSet comping takes (bossa nova, singer-songwriter, jazz): the chord followed matches the
played one (root and major / minor) 72 %, 39 %, 39 % of the time, 47 % together (jazz chords and fast changes;
PedalBeat's own measurements: docs/bass-follow.md).

## Next

- Kit downloads from pedalbeat-resources (the catalog PedalBeat uses), instead of bundling the string kits.
- A pedal (MIDI): start, stop, freeze the chord.
- The pads following the form; MIDI out of the bass and the voicing.
