# PedalJam (experiment)

A bass player and pads that follow your guitar, without drums: PedalBeat's chord detection, Bass Follow, bass kits
and pads as a product of their own. An experiment (16.12.2026); PedalBeat keeps all of it.

## What it does

The guitar comes in (the app's audio input; the input channel is selectable). PedalBeat's chord follower hears the
chord (Basic Pitch on Core ML, `ChordDetector`, `ChordFollower`, `ChordMemory`, which learns a repeated
progression and then expects the next chord). A beat clock at the tempo (Play, BPM, Tap) plays:

- **Bass**: a written bar in C (`BassStyle`: Held, Roots, Root and Fifth, Pulse, Walking), moved to the chord heard
  keeping each note's degree (`BassFollow.transposed`), Instant: a chord taken between beats moves the note sounding.
  Or **Octaver** (try, 16.12.2026): the guitar's lowest note an octave down as it is played, no chord and no pattern
  (`LowNoteTracker`, like a BOSS OC-5's "Lowest"; docs/chord-speed-plan.md, step 10).
  Or **Octave Pedal** (try, 17.12.2026): the guitar itself an octave down, as a BOSS OC-2 makes it (`OctaveDivider`:
  a flip-flop at the zero crossings), its low-pass following the lowest note; instant, for single notes.
  Sounds: PedalBeat's sampled bass kits (Electric Bass, Cello Section, Contrabass Arco, or any imported .pbkit) or
  the synth bass.
- **Pads**: `PadSynth` (docs/pads.md in PedalBeat): Shimmer, Glass, Cloud, Warm, Dark Drone, Strings, Celli,
  Contrabass; the change is hidden (held common tones, staggered slow crossfades, a heard chord taken after it held).
- The guitar passed through (switchable).

## The app's audio

**Audio Settings** (the gear at the top; macOS also ⌘,): **Interface** (macOS: every Core Audio device with inputs;
iOS: the session's inputs: built-in, USB, headset), **Guitar on** (In 1, In 2 … of that interface) with its meter,
**Output** (macOS: any device with outputs; iOS: the system's route picker), and the **Buffer size** (System, or 64 …
1024 samples, those the interface allows; macOS: the devices' buffer for PedalJam alone, other apps keep theirs; iOS:
the session's preferred I/O duration, the system takes the nearest). The Guitar card keeps the meter, the interface
and buffer in use, and a link there. A change builds the audio anew; an interface plugged in or out restarts it with the same
choices (the system's when one is gone). Kept across launches (`JamAudio.Settings`). The device code is PedalBeat's
(`App/AudioIO.swift`). Without microphone access PedalJam says where to allow it.

## With PedalBeat: the drums from PedalBeat, bass and pads from PedalJam (MIDI Clock)

The app plays to another app's beat: **Tempo From** (under Play) picks a MIDI Clock source, "PedalBeat Clock" or any
other (a DAW, a drum machine), or Any MIDI Clock. In PedalBeat turn on Settings › MIDI Out › **MIDI Clock Out** (and
"Clock Also While Stopped", so PedalJam has the tempo before the song starts), and turn PedalBeat's own bass and pads
off. PedalJam then takes the clock's tempo, starts with its Start (Song Position 0: bar 1), stops with its Stop, and
keeps its bass on the clock's beat (`MIDIClockFollower`: the ticks' timestamps give the tempo and the position; the
beat clock heads for the clock's beat at each buffer's end, and jumps there when far off: a sync switched on during a
song joins it). Play still works on its own (at the clock's tempo). The bass bar is 4/4: songs in 3/4 drift through
the bar. Kept across launches.

The plug-in follows its host instead (both plug-ins in one host: PedalBeat's Sync Tempo to Host and Start/Stop with
Host, PedalJam's Follow Host Tempo; start the host at a bar's start: PedalJam counts from its own Play).

`Tools/ClockTest` checks it against simulated clocks (PedalBeat's first tick a tick after Start, MIDI's at Start,
jitter, a tempo change, joining a running clock, a clock that goes away):

```sh
swiftc -O -import-objc-header Core/PedalJam-Bridging-Header.h -I Core -D PEDALBEAT_NO_ORT \
  Core/*.swift Core/*/*.swift Tools/ClockTest/main.swift -o build/clocktest && build/clocktest
```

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

**Meters** (the front screen, the app and the plug-in, under the title): IN, the guitar heard (the plug-in: its track or
the Side Chain, whichever it hears), and OUT, PedalJam's output; −60…0 dBFS in 1 dB segments (green to −12, amber to
−3, red) with a scale under them. As a hardware meter: the bar is the RMS (300 ms), the dim segments behind it the
peak (rising at once, falling 11 dB a second), one bright segment and the number the highest peak (held 2 s, then the
peak of now: it steps, it doesn't count down). The number turns red when the signal clips (the input at −0.1 dBFS,
the output in its soft clip; 5 s, or tap the meters). The audio thread hands over the highest peak since the screen
last looked and a running mean square (`PeakMeter`), so no short peak is missed.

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
| `Core/MIDIClockFollower.swift`, `App/MIDIClockInput.swift`, `Tools/ClockTest` | new: MIDI Clock in (the app) | |
| `Core/Bass/LowNoteTracker.swift`, `Core/Bass/OctaveDivider.swift`, `Tools/OctaverProbe` | new: the Octaver style's lowest-note tracker, and its measurement against GuitarSet's notes | |
| `Tools/RootProbe` | new: how soon after a strum the root can be heard (Basic Pitch, YIN): the measurement that left "the root first" out | |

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

## Installer (macOS)

```sh
./Tools/package-macos.sh              # build/package/PedalJam-<version>.pkg
NOTARIZE=1 ./Tools/package-macos.sh   # notarized (once: xcrun notarytool store-credentials PedalJam)
```

A signed installer (Developer ID Application / Installer, team C9LBGZNZ6P, hardened runtime) that puts PedalJam.app,
with its plug-in, Basic Pitch and the bass kits (`Resources/BassKits`, copied in from PedalBeat), into /Applications.
It checks that the app carries the model, the kits and the audio input entitlement. Not notarized, other Macs refuse
it (Gatekeeper: "Unnotarized Developer ID").

## Measure

```sh
swiftc -O -import-objc-header Core/PedalJam-Bridging-Header.h -I Core -D PEDALBEAT_NO_ORT \
  Core/*.swift Core/*/*.swift Tools/JamDemo/main.swift -o build/jamdemo
./build/jamdemo build/jam-demo ../pedalbeat-data/datasets/guitarset/audio_mono-mic/00_BN1-129-Eb_comp_mic.wav
# JAM_PAD=celli JAM_STYLE=walking for other sounds; JAM_WAV=0 only measures
# JAM_REPEAT=2 JAM_MEASURE_FROM=2: each take twice, measured in the second round (learning)
# JAM_BEAT=0, JAM_BEAT_EARLY/LATE/LATESEC/BONUS/PENALTY=, JAM_ONSETRUN=-1 (off), JAM_KEY=0, JAM_RAW=1 (numbers to combine),
# JAM_PADCHANGE=smooth, JAM_MEMCOMMIT=0 (Play Ahead off), JAM_MEMHITS=, JAM_INSTANTALL=0, JAM_HOP=, JAM_FASTCONF=,
# JAM_CONFIRM_ONSET=, JAM_CONFIRM_SUSTAIN=, JAM_NOVELTY=, JAM_SUSTAIN_MARGIN=, JAM_FCONFIRM= (detection knobs)
```

16.12.2026, three GuitarSet comping takes (bossa nova, singer-songwriter, jazz): the chord followed matches the
played one (root and major / minor) 72 %, 39 %, 39 % of the time, 47 % together (jazz chords and fast changes;
PedalBeat's own measurements: docs/bass-follow.md).

## Speed (16.12.2026)

A slow song (Imagine) felt late: a chord played without a clear strum (picked, arpeggiated) waited for the next beat
(up to 0.8 s at 75 BPM), and the pads hid every change (a heard chord taken after 0.35–0.6 s, the voices moving one
by one over 1.4–3.2 s, the third 1.1 s after the rest). What changed:

- **Every chord at once** (`ChordFollower.instantTakesAll` on; PedalBeat keeps it off, a melody played with the
  chords made more wrong changes there).
- **Pads: Changes Quick / Smooth** (parameter "Pads Change", Quick by default): Quick takes the bass's chord at once,
  with its third, all voices in a 0.3 s crossfade; Smooth is the hidden change as before.
- **Play Ahead** (parameter "Play Ahead", on by default; the Guitar card): `ChordMemory` learns the chords as they are
  played; once a passage comes again and four guesses in a row came true, the bass and pads change on the learned
  beat by themselves ("AHEAD" under the chord), not after hearing the chord. A wrong guess ends the run.

The buffer size does not matter here: Basic Pitch hears a 2 s window every 0.1 s and reports ~70 ms before its end;
128 instead of 512 frames would save 8 ms of 0.4–0.7 s. It does make the guitar through PedalJam and the bass come
sooner: the app's Audio Settings choose it (a plug-in can't: its host does, Logic: Settings › Audio › I/O Buffer Size).

Measured with `Tools/JamDemo` on GuitarSet's 48 comping takes under 100 BPM (real guitar; each change of the
annotation to the bass / the pads taking that chord, median and 90th percentile, and changes to a chord not played).
The learned part: every take played twice in a row (`JAM_REPEAT=2 JAM_MEASURE_FROM=2`: the second round; the same
recording twice, so kinder than a real second verse).

| First round | Bass | Pads | Wrong / min |
|---|---:|---:|---:|
| Before | 0.68 s (p90 1.84) | 1.12 s | 3.9 |
| Every chord at once | 0.44 s (1.57) | 0.86 s | 4.2 |
| **Now** (+ Quick pads, Play Ahead) | **0.43 s (1.57)** | **0.43 s** | 4.4 |

| Second round (learned) | Bass | Pads | Wrong / min |
|---|---:|---:|---:|
| Before | 0.40 s (1.41) | 0.84 s | 3.8 |
| Every chord at once, Quick pads | 0.38 s (1.34) | 0.38 s | 3.8 |
| **Now** (+ Play Ahead, 4 hits) | **0.25 s (1.27)** | **0.25 s** | 5.0 |
| Play Ahead after 2 / 3 hits | 0.22 / 0.23 s | | 6.0 / 5.4 |

Tried and left out: Basic Pitch every 0.05 s (no faster in the median, 6.3 wrong / min), one confirmation less in
the detector (the same, 6.0 / min). Pads "take" is where their crossfade starts.

### The beat, the strum, the key (16.12.2026, docs/chord-speed-plan.md)

- **The beat** (`ChordDetector.BeatTuning`, Bass Follow's beat clock): chords change on beats 1 and 3. A change heard
  from 0.1 beat before one of them to 0.3 beat (at least 0.2 s) after it needs a model run less, one between them a
  run more. Only while the beats run (playing, any tempo source).
- **A run at the strum** (`ChordDetector.onsetRunDelay`, 0.08 s): Basic Pitch runs 80 ms after a strum, not only on
  its 0.1 s grid (`BasicPitchEngine.requestRun`).
- **The key** (`ChordDetector.estimatesKey`): the key prior took C major / A minor (PedalJam's song root 0) for every
  song; now it is the key the chords played so far fit (from three chords on; none before).

| First round | 48 slow takes: followed | Bass and pads | Wrong / min | All 180 comping takes | | |
|---|---:|---:|---:|---:|---:|---:|
| Before | 80 % | 0.43 s (p90 1.57) | 4.4 | 73 % | 0.46 s (1.30) | 5.0 |
| The beat | 80 % | 0.36 s (1.61) | 4.4 | 73 % | 0.38 s (1.36) | 4.4 |
| The key | 80 % | 0.43 s (1.57) | 4.2 | 73 % | 0.46 s (1.30) | 4.9 |
| A run at the strum (0.12 s) | 83 % | 0.42 s (1.43) | 4.9 | 74 % | 0.43 s (1.25) | 5.7 |
| **Now** (all three) | **82 %** | **0.34 s (1.51)** | **4.1** | **74 %** | **0.35 s (1.31)** | 4.6 |

The second round (learned, Play Ahead): 0.24 s (1.36), 5.0 wrong / min (before: 0.25 s, 5.0). A note: GuitarSet
annotates every change exactly on beat 1 (a player's push ahead of the beat is not in it), so the beat may help less
live than here; a narrower window (to 0.2 beat after) made fewer wrong changes (4.0 / min on all) but was not faster.

### The Octaver bass, and the bass on time (16.12.2026, branch octaver-bass)

- **Octaver** (Bass › Rhythm): `LowNoteTracker` (YIN over periods down to 38 Hz, then the lowest harmonic that
  sounds) and the bass an octave below it. `Tools/OctaverProbe` against GuitarSet's notes (Rock and Singer-Songwriter,
  the mic'd acoustic guitar): single notes 93 % within 0.5 s (median 80 ms); strummed chords 81 % within 0.5 s
  (median 61 ms), but the bass holds another note half the time (mostly the fifth or fourth above the lowest). Not
  tried yet with an electric guitar's pickup (stronger fundamentals). The whole comparison: docs/chord-speed-plan.md.
- **The bass on time**: the pattern styles scheduled a note `done` frames late (its chunk's offset counted twice):
  up to a buffer (11 ms at 512 frames). Fixed.

```sh
swiftc -O Core/Bass/LowNoteTracker.swift Tools/OctaverProbe/main.swift -o build/octaverprobe
OCT_METHOD=yin|harmonic|mpm OCT_SHARE=0.03 OCT_BASS=1 ./build/octaverprobe <GuitarSet take_mic.wav>…
swiftc -O Tools/RootProbe/main.swift -o build/rootprobe && ./build/rootprobe <comp_mic.wav>…
JAM_STYLE=octaver ./build/jamdemo build/octaver-demo <guitar.wav>…   # to listen
```

## Next

- Kit downloads from pedalbeat-resources (the catalog PedalBeat uses), instead of bundling the string kits.
- A pedal (MIDI): start, stop, freeze the chord (the MIDI in is there: `MIDIClockInput`).
- A latency offset for the MIDI Clock (PedalJam's output is a buffer or two behind its input's time), set by ear.
- The pads following the form; MIDI out of the bass and the voicing.
- Octaver: try it live with an electric guitar; GuitarSet's pickup mix (`audio_mono-pickup_mix`) to measure it;
  a note's end when the guitar is damped; -2 octaves; a gate on the octaver at strums only (tried: worse so far).
- Chord detection (docs/chord-speed-plan.md): a chord score trained on GuitarSet (5), more chord types (7), MIDI
  guitar in (4), PedalBeat's chart by MIDI (9).
