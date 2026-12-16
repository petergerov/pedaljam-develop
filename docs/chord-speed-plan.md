# Chord detection: faster and more accurate (plan, 16.12.2026)

Where PedalJam stands (README "Speed", `Tools/JamDemo` on GuitarSet's 48 comping takes under 100 BPM, real guitar):
the bass and pads follow a change in **0.43 s** (median; 90 % within 1.57 s), **0.25 s** once a passage repeats
(Play Ahead), 80 % of the changes are followed at all, **4.4 wrong changes a minute**.

Where the time goes: Basic Pitch hears a 2 s window every 0.1 s and reports the frames ~70 ms before its end (≈ 0.15–
0.2 s), then the detector confirms a change over 1–3 runs (0.1–0.2 s). Computing is ~10 ms of it: a GPU would save
6 ms (PedalBeat docs/bass-follow.md 7.10), running more often made more wrong changes and was not faster.

Each step is measured before it stays: JamDemo on the 48 slow takes (first round, and `JAM_REPEAT=2` for the learned
round), and a check on faster takes that nothing got worse. A step that is not faster or more accurate is left out
(and written down here).

## Steps

| # | Step | Expected | Effort | Status |
|---|---|---|---|---|
| 1 | **The beat**: a change needs fewer confirmations near the strong beats (1 and 3), more between them | faster on the bar, fewer slips between beats | small | **done**: 0.46 → 0.38 s, 5.0 → 4.4 wrong / min |
| 2 | **Basic Pitch at the strum**: a run ~60 ms after an onset, not at the next 0.1 s tick | ~50 ms on average | small | **done** (80 ms): alone more wrong changes, with 1 and 6 a little faster |
| 6 | **The key**: after a few bars, the key's chords are favoured (in C, Am before A) | fewer wrong changes | small | **done**: neutral; it was always C major before |
| 3 | **The root first**: a fast pitch detector on the low strings moves the bass to the new root in 30–60 ms; Basic Pitch decides major / minor for the pads | the bass much faster | medium | **measured, not built**: too often a wrong root |
| 5 | Train the chord score (now weighted by hand) on GuitarSet, tested on a player left out | more right, fewer wrong | medium | later |
| 7 | More chord types (7, maj7, m7, sus, dim) | fewer confusions, the pads' colours | medium–large | later |
| 8 | "Learn my guitar": a few chords played once tune the detector to the player's sound | distortion, odd voicings | medium | later |
| 4 | MIDI guitar (Fishman TriplePlay, Roland GK, Jamstik): chord notes by MIDI, < 20 ms, near exact | hardware | small (MIDI notes in) | later |
| 10 | **Octaver bass** (as the BOSS OC-5 "Lowest"): a bass style that plays the guitar's lowest note an octave or two down, tracked period by period (~10–30 ms), with no chord recognised; the pads keep following the chord | instant, but it plays what the guitar plays (inversions, passing notes) | medium | idea |
| 9 | PedalBeat sends the song's chart (its chords, ahead of time) by MIDI: Predict as in PedalBeat (95 % right) | the PedalBeat songs | medium, both apps | later |

Also wanted: a recording of the player's own songs (Imagine, 2–3 min through the interface, with the chords and
their times): GuitarSet is jazz, bossa nova, singer-songwriter, funk, rock comping, not this guitar.

## Measurements

JamDemo, first round (a new song), median from the annotated change to the bass and pads taking it
(`$S/measure.sh`: 8 processes, `JAM_RAW=1`, combined):

| | 48 slow: followed | median | wrong / min | all 180: followed | median | wrong / min |
|---|---:|---:|---:|---:|---:|---:|
| Before | 80 % | 0.43 s | 4.4 | 73 % | 0.46 s | 5.0 |
| 1 the beat (0.1 before … 0.3 beat / 0.2 s after) | 80 % | 0.36 s | 4.4 | 73 % | 0.38 s | 4.4 |
| 1 with 0.25 before … 0.5 beat / 0.3 s after | 80 % | 0.36 s | 5.0 | | | |
| 1 narrower (… 0.2 beat / 0.15 s after) | 79 % | 0.37 s | 3.9 | 71 % | 0.46 s | 4.0 |
| 6 the key | 80 % | 0.43 s | 4.2 | 73 % | 0.46 s | 4.9 |
| 2 a run 0.08 s after the strum | 83 % | 0.45 s | 5.1 | | | |
| 2 0.12 s / 0.16 s | 83 % | 0.42 s | 4.9 / 4.6 | 74 % (0.12) | 0.43 s | 5.7 |
| **1 + 2 + 6 (the defaults now)** | **82 %** | **0.34 s** | **4.1** | **74 %** | **0.35 s** | 4.6 |
| 1 narrower + 2 + 6 | 81 % | 0.37 s | 3.5 | 72 % | 0.43 s | 4.0 |

Second round (learned, Play Ahead, 48 slow): 0.25 → 0.24 s, 5.0 wrong / min both.

The noise: ~100 wrong changes in the 48 slow takes (±0.4 / min), so only the 180 takes tell wrong changes apart.
GuitarSet annotates every change on beat 1 exactly (516 of 516 in the slow takes): a player's push ahead of the beat
is not in it, so the beat may help less live.

### Step 3: the root first (measured with `Tools/RootProbe`, not built)

How often the lowest note annotated at a change is its root (the ceiling of any root-first): Singer-Songwriter 85 %,
Rock 82 %, Bossa Nova 80 %, Jazz 60 %, Funk 47 %. On the 72 Rock and Singer-Songwriter takes (782 changes), the
root heard after the strum:

| From | after 90 ms: root | other note | nothing | after 150 ms: root | other |
|---|---:|---:|---:|---:|---:|
| Basic Pitch, lowest note sounding (frame 4 before the end) | 58 % | 32 % | 10 % | 69 % | 24 % |
| Basic Pitch, lowest note starting (onsets) | 59 % | 26 % | 16 % | 27 % | 26 % |
| YIN on the low-passed guitar (400 Hz), strict | 23 % | 7 % | 71 % | 28 % | 5 % |
| YIN, looser | 39 % | 19 % | 42 % | 47 % | 14 % |

Every "other" would be a wrong bass note. Basic Pitch is unreliable at its window's edge (the reason for its 70 ms
lag), and a time-domain pitch detector on a strummed chord is either rarely sure or often wrong. Left out; a model
trained for it (step 5) might do better.
