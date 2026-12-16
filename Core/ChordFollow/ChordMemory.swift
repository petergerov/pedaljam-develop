import Foundation

/// Bass Follow learns the song as it is played: the chords heard, in order, each with the song beat it began on.
/// When the chords just played repeat an earlier passage (the second verse, or the second round of the first
/// verse's progression), the chord that followed there is expected next, at the beat it came there.
///
/// Used where the song brings no chord chart of its own (PedalBeat's beats, own songs without chords): the expected
/// chord is favoured by the detector and taken the moment it is heard (Instant). The guesses that came true in a row
/// make its trust; a wrong one ends the run. A chord that did not last a beat (a slip of the detector, a keyboard
/// chord's notes one by one) takes no place in the progression.
///
/// Audio thread: fixed storage, no allocation. Codes: root + 12 for minor (the player's key, as heard).
final class ChordMemory: @unchecked Sendable {
    static let capacity = 512
    /// Chords of context compared at most (the current one included).
    static let maxContext = 16
    /// A duration may differ by this many beats and still count as the same.
    static let beatSlack: Int32 = 1

    private let codes = UnsafeMutablePointer<Int16>.allocate(capacity: ChordMemory.capacity)
    private let starts = UnsafeMutablePointer<Int32>.allocate(capacity: ChordMemory.capacity)
    private(set) var count = 0
    /// Guesses that came true in a row (a wrong one: 0).
    private(set) var hits = 0
    /// The last guess made with context (to score it when the next chord comes).
    private var guessedCode = -1
    private var guessedBeat = 0
    /// The guess the last chord was scored on, and the run before (a chord replaced within its beat is scored again).
    private var scoredCode = -1
    private var scoredBeat = 0
    private var hitsBefore = 0

    deinit {
        codes.deallocate()
        starts.deallocate()
    }

    func reset() {
        count = 0
        hits = 0
        hitsBefore = 0
        guessedCode = -1
        scoredCode = -1
    }

    /// The chord heard from song beat `beat` on (a repeat of the chord playing is no news).
    func heard(code: Int, at beat: Int) {
        if count > 0 && Int(codes[count - 1]) == code { return }
        if count > 0 && Int32(beat) <= starts[count - 1] {
            // The chord before did not last a beat (a slip of the detector, a keyboard chord's notes coming one by
            // one): no part of the progression. The new one takes its place; the guess it was scored on counts again.
            count -= 1
            hits = hitsBefore
            guessedCode = scoredCode
            guessedBeat = scoredBeat
            if count > 0 && Int(codes[count - 1]) == code { return }    // back to the chord before it
        }
        hitsBefore = hits
        scoredCode = guessedCode
        scoredBeat = guessedBeat
        if guessedCode >= 0 {
            hits = code == guessedCode && abs(beat - guessedBeat) <= Int(Self.beatSlack) ? min(hits + 1, 16) : 0
            guessedCode = -1
        }
        if count == Self.capacity {
            // Full: keep the newer half.
            let half = Self.capacity / 2
            codes.update(from: codes + half, count: half)
            starts.update(from: starts + half, count: half)
            count = half
        }
        // Never before the chord before it (the guitar's chords come with a lag, MIDI's without): just after it.
        let b = count > 0 ? max(Int32(beat), starts[count - 1] + 1) : Int32(beat)
        codes[count] = Int16(code)
        starts[count] = b
        count += 1
    }

    /// What should come next after the chord playing now: the chord that followed the longest earlier passage
    /// matching the latest chords (same chords, same lengths within a beat), the beat it should come on, how many
    /// chords matched (1: only the chord itself, so a weak guess), and whether every earlier passage matching that
    /// well went on the same way (a verse that once led to the chorus and once to the next verse: not unanimous).
    struct Guess { var now: Int; var next: Int; var beat: Int; var matched: Int; var unanimous: Bool }

    func guess() -> Guess? {
        guard count >= 2 else { return nil }
        let n = count - 1
        var best = -1, bestLen = 0
        var unanimous = true
        var j = n - 1
        while j >= 0 {
            if codes[j] == codes[n] {
                var k = 1
                while k <= j && k < Self.maxContext {
                    let a = j - k, b = n - k
                    guard codes[a] == codes[b],
                          abs((starts[a + 1] - starts[a]) - (starts[b + 1] - starts[b])) <= Self.beatSlack else { break }
                    k += 1
                }
                if k > bestLen {
                    bestLen = k; best = j; unanimous = true        // the most recent one wins a tie
                } else if k == bestLen, best >= 0, codes[j + 1] != codes[best + 1]
                            || abs((starts[j + 1] - starts[j]) - (starts[best + 1] - starts[best])) > Self.beatSlack {
                    unanimous = false
                }
            }
            j -= 1
        }
        guard best >= 0 else { return nil }
        let beat = Int(starts[n] + (starts[best + 1] - starts[best]))
        return Guess(now: Int(codes[n]), next: Int(codes[best + 1]), beat: beat, matched: bestLen, unanimous: unanimous)
    }

    /// The chords played so far, by their share of the beats (index root + 12 for minor, into `profile`), the one
    /// playing now counted up to `beat`. False until it has heard enough: two chords over two bars.
    func shares(into profile: UnsafeMutablePointer<Float>, at beat: Int) -> Bool {
        for i in 0..<24 { profile[i] = 0 }
        guard count >= 2 else { return false }
        var total: Float = 0
        for i in 0..<count {
            let end = i + 1 < count ? Int(starts[i + 1]) : max(beat, Int(starts[i]) + 1)
            let beats = Float(max(end - Int(starts[i]), 0))
            profile[Int(codes[i])] += beats
            total += beats
        }
        guard total >= 8 else { return false }
        for i in 0..<24 { profile[i] /= total }
        return true
    }

    /// The guess made now (with context) is scored when the next chord is heard.
    func noteGuess(_ g: Guess) {
        guard g.matched >= 2 else { return }
        guessedCode = g.next
        guessedBeat = g.beat
    }
}
