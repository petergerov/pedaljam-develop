import Foundation

/// Bass Follow's look-ahead: follows a chord chart along with the playing, like a player reading one.
///
/// Two charts:
/// - the **song's form** (`SongData.form`: intro, verses, choruses … with their chords, read from the
///   original MIDI in order). The player can be anywhere in the song; the part the drums play hints where
///   (a section where that part's groove plays is likelier), and a part started with the pedal points at
///   the starts of its sections. Changes across section ends are predicted too.
/// - else the **part's progression** (`PartData.chords`: one cycle from the part's start), counted from
///   the part's start.
///
/// It learns *where* in the chart the player is (the alignment, in whole bars) from the chords the
/// detector hears. The detector hears a change up to two beats late; that lag is allowed for, not learned
/// as an offset (which would make every prediction late). How far it trusts the alignment grows only with
/// chord changes it predicted right:
///
/// - trust > 0: the detector prefers the chord expected now (and the next one just before it comes);
/// - confident (two changes in a row predicted right, recent playing, and every reading of the chart
///   nearly as likely as the best agreeing on the coming chord): the bass changes on the predicted beat
///   itself, before the new chord could be heard. A change it got wrong drops the confidence, and the
///   detector's chord takes over again.
///
/// Chords are compared in the song's written key (the player's key shift taken off), roots first: a
/// chart's G for a played Gm still counts, only less.
///
/// **Autopilot** (like a bass player who knows the song): once confident, it stays *locked* while the player is
/// silent (sings, pauses, tunes), so the bass keeps changing on the chart's beats. Where the block of sections of
/// the part the drums play ends while the player is silent, it plays that block again from its start (the drums
/// still play the part); a part started with the pedal moves it to the next section of that part. Two beats of
/// another chord heard, or the playing moving the reading elsewhere, unlock it: the detector leads again until
/// changes come true.
final class ChordPredictor {
    static let maxBeats = 4096
    static let maxSections = 512
    /// Chart, one code per beat: root + 12 × quality (0 major, 1 minor, 2 power), -1 none.
    private var chart = [Int16](repeating: -1, count: maxBeats)
    private(set) var length = 0
    /// Offsets are whole bars of this many beats (any beat when the chart is no whole number of bars).
    private var barBeats = 4
    /// How many beats late the detector may hear a change.
    static let maxLag = 2
    /// How much better another reading of the chart must fit before a sure alignment moves (≈ three bars
    /// of chords that fit it and not the current one).
    static let stickyMargin: Float = 6
    /// Sure after one right change (instead of two) when the reading fits this much better than any
    /// other (`.infinity` = never). 3: on 12 songs (Tools/SongFollowEval) marginally better on all
    /// counts (56.9 % vs 56.4 % right, 0.94 vs 0.95 s, 2.4 vs 2.5 wrong changes/min).
    nonisolated(unsafe) static var fastMargin: Float = 3
    /// How much of a reading's score is kept from one beat to the next (its memory: ≈ 1 / (1 − decay)
    /// beats), and how much better another reading must fit to move an alignment that is not sure yet.
    /// 0.99 / 12 (≈ 25 bars of memory, ≈ 3 bars of evidence to move): on 12 songs (Tools/SongFollowEval)
    /// the section shown right 81 % of the time instead of 66 %, 3.1 changes/min instead of 8 (2.3
    /// played), the bass right 63 % instead of 56 %, 0.77 s instead of 0.95 s; coming in 60 s into the
    /// song: 59 % / 76 % instead of 54 % / 65 %. Repeated sections (verses, a solo over verse chords)
    /// fit equally well except for a bar or two, and a short memory let one misheard bar flip them.
    nonisolated(unsafe) static var decay: Float = 0.99
    nonisolated(unsafe) static var moveMargin: Float = 12
    /// Alignment score per offset (beats added to the beat counter).
    private var score = [Float](repeating: 0, count: maxBeats)
    private(set) var offset = 0
    private var margin: Float = 0
    /// Chord changes predicted right in a row (0 after a miss or a re-alignment).
    private(set) var hits = 0
    private var beatsHeard = 0
    private var silentBeats = 0
    private var lastHeard: Int16 = -1
    /// Beats in a row the chord heard was not the chart's (as aligned, allowing for the lag).
    private var contradicted = 0
    /// Autopilot: sure of the reading, kept through silence (see the type's notes).
    private(set) var locked = false
    /// The reading jumped this beat (a part played again, or started with the pedal): its chord applies at once.
    private var jumped = false
    /// Scores grow with the memory: thresholds in "beats of evidence" scale with it (1 at decay 0.94).
    private var scale: Float { 0.06 / max(1 - Self.decay, 0.001) }

    // Song form: the section of each chart beat, each section's first beat and part (-1 none).
    private(set) var songMode = false
    private var sectionOfBeat = [Int16](repeating: 0, count: maxBeats)
    private var sectionStart = [Int32](repeating: 0, count: maxSections)
    private var sectionPart = [Int8](repeating: -1, count: maxSections)
    private(set) var sectionCount = 0
    /// The part the drums play (song mode's hint), -1 = none.
    private var currentPart = -1
    /// Counter beat the drums' part started (the pedal; 0 = the song's start): the bars since then are the drums'
    /// clock — where in that part's block of sections the song is.
    private var partStartBeat = 0
    /// The pedal started a part in this song: the player steers the parts, so the drums' part says where the song
    /// is (part played again, the drums' clock). Without it the drums' part is no hint: the song just goes on.
    private var pedalSteers = false

    /// A part's progression (cycle), counted from the part's start.
    func load(_ steps: UnsafeBufferPointer<ChordStep>, beatsPerBar: Int = 4) {
        songMode = false
        sectionCount = 0
        barBeats = max(1, beatsPerBar)
        length = 0
        append(steps)
        finishLoad()
    }

    /// The song's form: `section(i)` gives section i's chords and part.
    func loadForm(sections: Int, beatsPerBar: Int, section: (Int) -> (chords: UnsafeBufferPointer<ChordStep>, part: Int)) {
        songMode = true
        barBeats = max(1, beatsPerBar)
        length = 0
        sectionCount = 0
        for i in 0..<min(sections, Self.maxSections) where length < Self.maxBeats {
            let s = section(i)
            sectionStart[sectionCount] = Int32(length)
            sectionPart[sectionCount] = Int8(clamping: s.part)
            let from = length
            append(s.chords)
            for b in from..<length { sectionOfBeat[b] = Int16(sectionCount) }
            sectionCount += 1
        }
        finishLoad()
    }

    private func append(_ steps: UnsafeBufferPointer<ChordStep>) {
        for st in steps {
            let code: Int16 = st.root < 0 ? -1 : Int16(st.root) + 12 * Int16(st.quality.rawValue)
            for _ in 0..<Int(st.beats) where length < Self.maxBeats {
                chart[length] = code
                length += 1
            }
        }
    }

    private func finishLoad() {
        if !(0..<length).contains(where: { chart[$0] >= 0 }) { length = 0; songMode = false; sectionCount = 0; return }
        // Bass Ahead (chart lock): fill "N" gaps by carrying the previous chord forward (and leading
        // gaps from the first known chord). Empty bars in the form used to leave the predictor with
        // nothing to lock onto through fills/breaks; carry-forward keeps sure-time up without inventing
        // a new harmony analysis.
        var last: Int16 = -1
        for i in 0..<length {
            if chart[i] >= 0 { last = chart[i] } else if last >= 0 { chart[i] = last }
        }
        if let first = (0..<length).first(where: { chart[$0] >= 0 }) {
            let c = chart[first]
            for i in 0..<first where chart[i] < 0 { chart[i] = c }
        }
        if length % barBeats != 0 { barBeats = 1 }
        reset()
    }

    /// A new start: aligned to the chart's first beat until the playing says otherwise.
    func reset() {
        for i in 0..<Self.maxBeats { score[i] = 0 }
        if length > 0 { score[0] = 1.5 }
        offset = 0
        margin = 1.5
        hits = 0
        beatsHeard = 0
        silentBeats = 0
        lastHeard = -1
        contradicted = 0
        locked = false
        jumped = false
        partStartBeat = 0
        pedalSteers = false
    }

    private func wrap(_ b: Int) -> Int { ((b % length) + length) % length }

    /// The chart's chord on beat `beat` of the counter (written key), -1 none.
    func code(at beat: Int) -> Int16 {
        guard length > 0 else { return -1 }
        return chart[wrap(beat + offset)]
    }

    /// The chart beat that counter beat `beat` is aligned to (-1 without a chart).
    func chartBeat(at beat: Int) -> Int { length > 0 ? wrap(beat + offset) : -1 }
    /// Beats per bar of the chart.
    var beatsPerBar: Int { barBeats }

    /// Song mode: the section at counter beat `beat`, its bar (1-based) and how many bars it has.
    func section(at beat: Int) -> (index: Int, bar: Int, bars: Int)? {
        guard songMode, length > 0, sectionCount > 0 else { return nil }
        let pos = wrap(beat + offset)
        let s = Int(sectionOfBeat[pos])
        let start = Int(sectionStart[s])
        let end = s + 1 < sectionCount ? Int(sectionStart[s + 1]) : length
        return (s, (pos - start) / barBeats + 1, max(1, (end - start) / barBeats))
    }

    /// 0…1: how much the alignment is to be believed (0 = not at all).
    var trust: Float {
        guard length > 0 else { return 0 }
        if locked { return 1 }
        guard beatsHeard >= 4, silentBeats < 8 else { return 0 }
        if confident { return 1 }
        return margin >= 1 ? 0.5 : 0.25
    }

    /// Enough right changes heard: two, or one when the reading is far ahead of any other.
    private var proven: Bool {
        guard length > 0, silentBeats < 4 else { return false }
        guard contradicted < 2 else { return false }
        return (hits >= 2 && beatsHeard >= 8) || (hits >= 1 && beatsHeard >= 4 && margin >= Self.fastMargin * scale)
    }

    /// The bass may change on the predicted beat (proven now, or locked through silence: autopilot).
    var confident: Bool { (proven && margin >= 1) || locked }

    /// Nothing heard for two beats or more (with `locked`: the bass plays on by itself).
    var isSilent: Bool { silentBeats >= 2 }

    /// Song mode: the drums started part `part` at counter beat `beat` (the pedal): the starts of the
    /// sections where that part plays get likelier.
    func partStarted(_ part: Int, at beat: Int) {
        currentPart = part
        partStartBeat = beat
        pedalSteers = true
        guard songMode, length > 0 else { return }
        // Locked: the pedal says where the song goes: on to the next section of that part after the one played
        // (none when the reading is in that part's section already).
        if locked {
            if Int(sectionPart[Int(sectionOfBeat[wrap(beat + offset)])]) == part { return }
            let was = Int(sectionOfBeat[wrap(beat - 1 + offset)])
            for k in 1...max(sectionCount, 1) {
                let s = (was + k) % sectionCount
                if Int(sectionPart[s]) == part { jump(to: Int(sectionStart[s]), at: beat); return }
            }
            return
        }
        var boosted = false
        for o in stride(from: 0, to: length, by: barBeats) {
            let pos = wrap(beat + o)
            let s = Int(sectionOfBeat[pos])
            if Int(sectionStart[s]) == pos && Int(sectionPart[s]) == part {
                score[o] += 3 * scale
                boosted = true
            }
        }
        if boosted { realign() }
    }

    /// The part the drums play (song mode's hint while following).
    func setPart(_ part: Int) { currentPart = part }

    /// Autopilot at a part's end: the next section belongs to another part but the drums still play this one, so
    /// the block of this part's sections starts again (Verse 1 · Verse 2 · Verse 1 …).
    private func playPartAgainIfItEnds(at beat: Int) {
        guard songMode, currentPart >= 0, sectionCount > 1 else { return }
        let here = Int(sectionOfBeat[wrap(beat + offset)]), was = Int(sectionOfBeat[wrap(beat - 1 + offset)])
        guard here != was, Int(sectionPart[was]) == currentPart, Int(sectionPart[here]) != currentPart else { return }
        var first = was
        while first > 0, Int(sectionPart[first - 1]) == currentPart { first -= 1 }
        jump(to: Int(sectionStart[first]), at: beat)
    }

    /// Autopilot: the reading must be in a section of the part the drums play. Where it is not (the ears took a
    /// bridge for a verse, or the song moved on while the drums stayed), it goes to that part's block of sections
    /// at the bar the drums' clock says (bars since the part started, around the block): the one after the
    /// reading's section, else the first.
    private func followDrumsClock(at beat: Int) {
        guard songMode, currentPart >= 0, sectionCount > 1 else { return }
        let here = Int(sectionOfBeat[wrap(beat + offset)])
        guard Int(sectionPart[here]) != currentPart else { return }
        let hereStart = Int(sectionStart[here])
        var firstBlock: (start: Int, length: Int)?, nextBlock: (start: Int, length: Int)?
        var s = 0
        while s < sectionCount {
            guard Int(sectionPart[s]) == currentPart else { s += 1; continue }
            var e = s
            while e + 1 < sectionCount, Int(sectionPart[e + 1]) == currentPart { e += 1 }
            let start = Int(sectionStart[s]), end = e + 1 < sectionCount ? Int(sectionStart[e + 1]) : length
            if firstBlock == nil { firstBlock = (start, end - start) }
            if nextBlock == nil && start > hereStart { nextBlock = (start, end - start) }
            s = e + 1
        }
        guard let block = nextBlock ?? firstBlock, block.length > 0 else { return }
        jump(to: block.start + max(0, beat - partStartBeat) % block.length, at: beat)
    }

    /// All readings nearly as likely as the best expect the same chords for the next two bars (two identical
    /// verses: which one it is does not matter for the bass).
    private func readingsAgree(from beat: Int) -> Bool {
        let best = score[offset]
        for o in stride(from: 0, to: length, by: barBeats) where o != offset && score[o] >= best - 1 {
            for d in 0..<(2 * barBeats) where chart[wrap(beat + d + o)] != chart[wrap(beat + d + offset)] { return false }
        }
        return true
    }

    /// Moves the reading so counter beat `beat` is chart beat `chartBeat` (a whole-bar offset), keeping its weight.
    private func jump(to chartBeat: Int, at beat: Int) {
        var o = wrap(chartBeat - beat)
        o -= o % barBeats
        guard o != offset else { return }
        score[o] = max(score[o], score[offset]) + 1
        offset = o
        jumped = true
        contradicted = 0
    }

    private func realign() {
        var best = offset
        for o in stride(from: 0, to: length, by: barBeats) where score[o] > score[best] { best = o }
        if best != offset && score[best] > score[offset] + 0.5 {
            offset = best
            hits = 0          // a new reading of the chart has to prove itself
        }
    }

    /// At the start of counter beat `beat`: learns from `heard` (the chord held through the beat before,
    /// in the written key; nil = nothing heard). Returns the chord to change to now when it is confident
    /// and the chart changes on this beat.
    func beat(_ beat: Int, heard: LiveChord?) -> LiveChord? {
        guard length > 0 else { return nil }
        let prev = beat - 1
        if let h = heard {
            silentBeats = 0
            beatsHeard += 1
            let heardCode = Int16(h.root + (h.minor ? 12 : 0))
            // A change heard: did the chart (as aligned) change to that root up to `maxLag` beats before
            // (the detector's lag) or a beat after (played early)?
            if lastHeard >= 0 && heardCode != lastHeard {
                var predicted = false
                for d in -Self.maxLag...1 {
                    let c = code(at: prev + d), before = code(at: prev + d - 1)
                    if c >= 0 && c % 12 == Int16(h.root) && before != c { predicted = true }
                }
                hits = predicted ? hits + 1 : 0
            }
            lastHeard = heardCode
            // The chord heard against the chart as aligned (now or up to `maxLag` beats before): two
            // beats of something else and the prediction is not trusted until changes come true again
            // (the player is elsewhere, or the chart is wrong here).
            var agrees = false
            for d in 0...Self.maxLag {
                let c = code(at: prev - d)
                if c < 0 || c % 12 == Int16(h.root) { agrees = true }
            }
            if agrees { contradicted = 0 } else {
                contradicted += 1
                if contradicted >= 2 { hits = 0; locked = false }
            }
            // Alignment: every whole-bar offset scored by how well its chart fits what was heard,
            // allowing for the lag (the chord heard may still be the chart's chord of a beat or two
            // before); in song mode, sections where the drums' part plays are likelier.
            var best = 0, second: Float = -.infinity
            for o in stride(from: 0, to: length, by: barBeats) {
                func fit(_ e: Int16) -> Float {
                    guard e >= 0 else { return 0 }
                    guard e % 12 == Int16(h.root) else { return -0.6 }
                    let q = e / 12
                    return q == 2 || (q == 1) == h.minor ? 1 : 0.6
                }
                let pos = wrap(prev + o)
                var s = fit(chart[pos])
                if s < 1 {
                    for lag in 1...Self.maxLag { s = max(s, fit(chart[wrap(prev + o - lag)])) }
                }
                if songMode && currentPart >= 0 {
                    let p = Int(sectionPart[Int(sectionOfBeat[pos])])
                    if p == currentPart { s += 0.15 } else if p >= 0 { s -= 0.1 }
                }
                score[o] = score[o] * Self.decay + s
                if score[o] > score[best] { best = o }
            }
            for o in stride(from: 0, to: length, by: barBeats) where o != best { second = max(second, score[o]) }
            margin = second.isFinite ? score[best] - second : score[best]
            // Once it is sure where the player is, it stays there unless bars of playing say otherwise
            // (a few chords that fit elsewhere too must not move it); unsure, it moves easily.
            let needed: Float = confident ? Self.stickyMargin * scale : Self.moveMargin
            if best != offset && score[best] > score[offset] + needed {
                offset = best
                hits = 0          // a new reading of the chart has to prove itself
                locked = false
            }
        } else {
            silentBeats += 1
            // The part's rules only when the pedal steers the parts; the drums' clock after a whole bar of silence
            // (a rest in the playing is no stop).
            if locked && pedalSteers {
                playPartAgainIfItEnds(at: beat)
                if silentBeats >= barBeats { followDrumsClock(at: beat) }
            }
        }
        if proven && (margin >= 1 || readingsAgree(from: beat)) { locked = true }
        // A jump (part again, or the pedal's part): its chord now, whatever the beat before was.
        if jumped {
            jumped = false
            let now = code(at: beat)
            return now >= 0 ? LiveChord(root: Int(now % 12), minor: now / 12 == 1, confidence: 0.9) : nil
        }
        guard proven || locked else { return nil }
        let now = code(at: beat), before = code(at: prev)
        guard now >= 0, now != before else { return nil }
        // Not locked: changes on its own only when every reading of the chart nearly as likely as the best
        // expects the same chord now (two identical choruses: fine if both lead into the same chord).
        if !locked {
            let best = score[offset]
            for o in stride(from: 0, to: length, by: barBeats) where score[o] >= best - 1 {
                if chart[wrap(beat + o)] != now { return nil }
            }
        }
        return LiveChord(root: Int(now % 12), minor: now / 12 == 1, confidence: 0.9)
    }
}
