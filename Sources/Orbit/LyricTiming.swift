import Foundation
import QuartzCore

/// A single word with the moment it is sung.
struct TimedWord {
    let text: String
    let time: Double
    let line: Int           // index of the lyric line it came from
}

/// Shared word timing used by Constellation, Messages and the big kinetic lyrics.
enum LyricTiming {
    /// Rough syllable count: vowel groups per word (good enough to pace rap vs. ballads).
    static func syllables(in text: String) -> Int {
        var total = 0
        for word in text.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" }) {
            var count = 0
            var prevVowel = false
            for ch in word {
                let v = "aeiouyáéíóúàèìòùäëïöüâêîôû".contains(ch)
                if v && !prevVowel { count += 1 }
                prevVowel = v
            }
            if word.hasSuffix("e") && count > 1 && !word.hasSuffix("le") { count -= 1 }
            total += max(1, count)
        }
        return max(1, total)
    }

    /// Spreads each line's words over the time it is sung, weighted by syllables.
    /// Fast lines finish early (singers rarely stretch to the next line), slow lines breathe.
    static func words(for lines: [LyricLine]) -> [TimedWord] {
        var out: [TimedWord] = []
        for (i, line) in lines.enumerated() {
            let ws = line.text.split(separator: " ").map(String.init).filter { !$0.isEmpty }
            guard !ws.isEmpty else { continue }
            let next = i + 1 < lines.count ? lines[i + 1].time : line.time + 6
            let span = max(0.3, min(next, line.time + 8) - line.time)
            let syl = ws.map { syllables(in: $0) }
            let total = syl.reduce(0, +)
            // ~0.2 s per syllable when sung, never more than 92% of the gap to the next line.
            let window = min(span * 0.92, max(0.35, Double(total) * 0.21))
            var before = 0
            for (k, w) in ws.enumerated() {
                out.append(TimedWord(text: w, time: line.time + window * Double(before) / Double(total), line: i))
                before += syl[k]
            }
        }
        return out
    }

    /// The song position the lyrics should follow, including the global and per-song offsets.
    static var position: Double {
        Player.shared.position + Settings.shared.lyricsOffset + Lyrics.shared.songOffset
    }
}

/// Detects kick/bass hits from the analysed audio. Shared so every view sees the same beats.
final class BeatDetector {
    static let shared = BeatDetector()
    private var average: Float = 0.2
    private var lastBeat: Double = 0
    private var lastT: Double = 0
    private(set) var lastStrength: Float = 0
    /// Number of beats so far — views compare it to know when a new beat landed.
    private(set) var count = 0
    /// Seconds since the most recent beat.
    func sinceBeat(_ t: Double) -> Double { t - lastBeat }

    /// Feed once per frame (safe to call from several views in the same frame).
    func update(bass: Float, t: Double) {
        guard t - lastT > 0.004 else { return }
        lastT = t
        average = average * 0.96 + bass * 0.04
        if bass > average * 1.35 + 0.08 && t - lastBeat > 0.26 {
            lastBeat = t
            lastStrength = bass
            count += 1
        }
    }
}
