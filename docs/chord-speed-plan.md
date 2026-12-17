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

## Below 0.35 s? Where the time goes (17.12.2026, branch fresh-notes)

All 180 comping takes, JamDemo with `JAM_DIAG=1` (what is followed 0.3 s after each change, and when the model's own
run first had the chord) and `JAM_RUNS=1` / `JAM_NOTES=1` (every model run logged, rules tried offline).

- The latency is two groups, the median of 0.35 s falls between them: ~40 % of the changes in 0.10–0.25 s, ~35 % only
  after 0.5–2 s, 26 % never. 0.3 s after a change the chord before is still followed in 40 % (Singer-Songwriter 48 %).
- The annotations are on time: the new chord's notes begin a median 0.01–0.02 s after the annotated change.
- Basic Pitch hears it fast: one run alone (no smoothing, no priors) has the new chord within 0.25 s for 67 % of the
  changes (median 0.13 s; Rock 86 %, Singer-Songwriter 75 %), against 29 % followed. But one run alone changes to a
  wrong chord 130 times a minute; the waiting is the filter against that.
- Simpler rules on the runs (k runs in a row, a margin, quick at a strum and strict while a chord rings) do no better:
  at the wrong changes of now (~5 / min) every one is back at 0.35–0.5 s. The detector's priors earn their keep.
- Holding the loud root does not act with Basic Pitch. A lower novelty (`JAM_NOVELTY=0.2`, SS and Rock): median
  0.31 → 0.27 s, wrong 2.9 → 4.1 / min.

### Fresh notes: the chord from the notes just struck

At a strum the chord is heard from the notes Basic Pitch hears begin (its onsets, `Identity_2`, newest 12 frames),
not from all that sound (the last chord's still ring). `ChordDetector.freshNotes` (off by default), knobs
`JAM_FRESH`, `JAM_FRESH_ONSET`, `JAM_FRESH_MIN` (fresh notes a strum has at least), `JAM_FRESH_BASS`, `JAM_FRESH_BLEND`.

All 180 takes:

| | right | changes followed | median | wrong / min |
|---|---:|---:|---:|---:|
| now | 57.0 % | 74 % | 0.35 s | 4.6 |
| fresh, onset 0.3 | 61.2 % | 82 % | 0.29 s | 12.9 |
| fresh, onset 0.5 | 62.8 % | 82 % | 0.29 s | 11.8 |
| fresh, onset 0.5, ≥ 3 notes | 61.6 % | 80 % | 0.33 s | 8.7 |
| fresh, onset 0.5, ≥ 4 notes | 61.2 % | 79 % | 0.34 s | 7.1 |

Singer-Songwriter and Rock (72 takes):

| | right | followed | median (Rock / SS) | wrong / min |
|---|---:|---:|---:|---:|
| now | 71.3 % | 88 % | 0.31 s (0.25 / 0.38) | 2.9 |
| fresh, onset 0.5 | 75.4 % | 92 % | 0.23 s (0.19 / 0.31) | 7.4 |
| fresh, onset 0.5, ≥ 3 notes | 74.6 % | 91 % | 0.26 s (0.21 / 0.35) | 5.2 |
| … and novelty 0.2 | 75.6 % | 92 % | 0.24 s (0.20 / 0.34) | 5.7 |

Below 0.35 s, more of the time right and more changes followed, but about twice the wrong changes: the next step is
to find where those come from (short flickers at a strum?) and keep them out without the time.

### The wrong changes of fresh notes (17.12.2026)

`JAM_DIAG=1` also logs every change (`CHG`: when, to what, wrong or not, at a strum, how long it held, the chord
played). Singer-Songwriter and Rock, fresh notes (onset 0.5, ≥ 3 notes, novelty 0.2) against now:

- Not short flickers: of 213 wrong changes 84 held ≥ 1 s (now: 61 of 109).
- The most: the right root, major and minor swapped (95; now 61); at a strum mostly minor heard for major (48).
- They are spread over the takes; e.g. 03_SS1-68-E: C♯m and Bm heard in the E chord (now too, less often): the
  player colours E (E6 has a C♯), heard sooner now.

What was tried (SS and Rock):

| | right | followed | median | wrong / min |
|---|---:|---:|---:|---:|
| now | 71.3 % | 88 % | 0.31 s | 2.9 |
| fresh, novelty 0.2 | 75.6 % | 92 % | 0.24 s | 5.7 |
| … and 0.6 of all notes mixed in at a strum (`JAM_FRESH_MIX`, the thirds) | 76.2 % | 93 % | 0.24 s | 5.4 |
| … and the instant lock stricter (`JAM_FASTCONF` 0.8 / off) | 75.9 % | 93 % | 0.24 s | 5.1–5.2 |
| **fresh, mix 0.6, novelty 0.4 (as now)** | **73.8 %** | **91 %** | **0.27 s** | **4.3** |

The last on all 180 takes: right 57.0 → 59.8 %, followed 74 → 78 %, median 0.35 → 0.33 s, wrong 4.6 → 7.1 / min (Rock
0.25 → 0.22 s, Singer-Songwriter 0.38 → 0.34 s). Faster and more often right, with more changes heard that the
annotation does not have (colour notes among them): to be judged by ear, live.

### In the app: Chord Changes Steady / Fast (17.12.2026)

A setting (Guitar card; plug-in parameter "Chord Changes", address 15): Steady as before, Fast the fresh notes (onset
0.5, ≥ 3 notes, 0.6 of all notes mixed in, novelty 0.4). Checked through the engine (`JAM_FAST=1`), SS and Rock:
Steady 71.3 % right, 0.31 s, 2.9 wrong / min (unchanged); Fast 73.8 %, 0.27 s, 4.3 / min. To be judged live.
