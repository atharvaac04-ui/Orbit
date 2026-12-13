import SwiftUI
import AppKit

// MARK: - Visualizer drawing

enum Visualizer {
    static func draw(style: VisualizerStyle, bands: [Float], bass: CGFloat, palette: Palette,
                     in gc: GraphicsContext, size: CGSize, coverRadius R: CGFloat, time t: Double) {
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let s = size.width / 400
        let glow = Color(nsColor: palette.glow)
        let bar = Color(nsColor: palette.bar)
        // Two-colour ramp around the ring: first album colour at the top, second at the bottom.
        let bar2 = palette.bar.blended(withFraction: 0.6, of: palette.glow2) ?? palette.bar
        let ramp: [Color] = (0..<8).map { k in
            Color(nsColor: palette.bar.blended(withFraction: CGFloat(k) / 7, of: bar2) ?? palette.bar)
        }
        func tint(_ i: Int, _ n: Int) -> Color {
            let half = n / 2
            let k = i <= half ? i : n - i                 // mirrored like the bars
            return ramp[min(7, k * 8 / (half + 1))]
        }

        // Album-coloured glow that breathes with the bass.
        let glowR = R * (2.0 + bass * 0.55)
        gc.fill(Path(ellipseIn: CGRect(x: c.x - glowR, y: c.y - glowR, width: glowR * 2, height: glowR * 2)),
                with: .radialGradient(Gradient(colors: [glow.opacity(0.62 + 0.3 * bass),
                                                        glow.opacity(0.22), glow.opacity(0)]),
                                      center: c, startRadius: R * 0.55, endRadius: glowR))

        let count = bands.count
        func value(_ i: Int, _ n: Int) -> CGFloat {
            // Mirror left/right so the ring is symmetric: bass at the top, treble at the bottom.
            let halfN = n / 2
            let k = i <= halfN ? i : n - i
            let b = min(count - 1, k * count / (halfN + 1))
            let jitter = 0.86 + 0.14 * sin(Double(i) * 12.9898 + t * 2.3)
            return CGFloat(bands[b]) * CGFloat(jitter)
        }
        func point(_ angle: Double, _ r: CGFloat) -> CGPoint {
            CGPoint(x: c.x + CGFloat(cos(angle)) * r, y: c.y + CGFloat(sin(angle)) * r)
        }
        let r0 = R + 9 * s

        switch style {
        case .sunburst, .vinyl, .constellation, .messages, .ascii, .video:
            let n = 150
            for i in 0..<n {
                let a = Double(i) / Double(n) * .pi * 2 - .pi / 2
                let v = value(i, n)
                let len = 5 * s + v * R * 0.95
                var p = Path()
                p.move(to: point(a, r0))
                p.addLine(to: point(a, r0 + len))
                gc.stroke(p, with: .color(tint(i, n).opacity(0.5 + 0.5 * Double(min(1, v)))),
                          style: StrokeStyle(lineWidth: 2.3 * s, lineCap: .round))
            }

        case .halo:
            let amps: [CGFloat] = [0.85, 0.6, 0.38]
            let opacities: [Double] = [0.9, 0.55, 0.35]
            for layer in 0..<3 {
                let n = 96
                let amp = R * amps[layer]
                let phase = Double(layer) * 0.9 + t * 0.15
                var pts: [CGPoint] = []
                for i in 0..<n {
                    let a = Double(i) / Double(n) * .pi * 2 - .pi / 2 + phase * 0.1
                    pts.append(point(a, r0 + 4 * s + value(i, n) * amp))
                }
                var path = Path()
                func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
                path.move(to: mid(pts[n - 1], pts[0]))
                for i in 0..<n { path.addQuadCurve(to: mid(pts[i], pts[(i + 1) % n]), control: pts[i]) }
                path.closeSubpath()
                let op = opacities[layer]
                gc.fill(path, with: .radialGradient(Gradient(colors: [bar.opacity(0), bar.opacity(0.14 * op)]),
                                                    center: c, startRadius: R, endRadius: R * 2))
                gc.stroke(path, with: .color(bar.opacity(op)), lineWidth: (layer == 0 ? CGFloat(2.2) : CGFloat(1.4)) * s)
            }

        case .dots:
            let n = 90
            for i in 0..<n {
                let a = Double(i) / Double(n) * .pi * 2 - .pi / 2
                let v = value(i, n)
                let dots = 2 + Int(v * 7)
                for d in 0..<dots {
                    let f = CGFloat(d) / CGFloat(max(1, dots - 1))
                    let r = r0 + f * (6 * s + v * R * 0.95)
                    let dr = (2.4 - 1.4 * f) * s
                    let p = point(a, r)
                    gc.fill(Path(ellipseIn: CGRect(x: p.x - dr, y: p.y - dr, width: dr * 2, height: dr * 2)),
                            with: .color(tint(i, n).opacity(Double(1 - f * 0.75))))
                }
            }

        case .blocks:
            let n = 72
            let block = 7 * s, gap = 3 * s
            for i in 0..<n {
                let a = Double(i) / Double(n) * .pi * 2 - .pi / 2
                let v = value(i, n)
                let k = 1 + Int(v * 9)
                for j in 0..<k {
                    let rr = r0 + CGFloat(j) * (block + gap)
                    var p = Path()
                    p.move(to: point(a, rr))
                    p.addLine(to: point(a, rr + block))
                    let top = j == k - 1
                    gc.stroke(p, with: .color((top ? glow : tint(i, n)).opacity(top ? 1 : 0.85 - Double(j) * 0.05)),
                              style: StrokeStyle(lineWidth: 4.2 * s, lineCap: .butt))
                }
            }
        }
    }
}

// MARK: - Cover + ring

struct CoverDisc: View {
    let image: NSImage?
    let diameter: CGFloat
    var body: some View {
        ZStack {
            if let img = image {
                Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(colors: [Color(white: 0.18), Color(white: 0.06)], startPoint: .top, endPoint: .bottom)
                Image(systemName: "music.note").font(.system(size: diameter * 0.3, weight: .light))
                    .foregroundColor(.white.opacity(0.5))
            }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: max(1, diameter * 0.006)))
    }
}

struct HeroRing: View {
    @ObservedObject var player = Player.shared
    @ObservedObject var settings = Settings.shared
    let size: CGFloat
    /// Draw this style instead of the main one (used on extra screens).
    var styleOverride: VisualizerStyle? = nil

    var body: some View {
        TimelineView(.animation(minimumInterval: player.isPlaying ? nil : 1.0 / 24, paused: false)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let raw = AudioEngine.shared.bands(time: t, playing: player.isPlaying)
            let bass = CGFloat(AudioEngine.bass(raw))
            let _ = BeatDetector.shared.update(bass: Float(bass), t: t)
            // Kicks punch the cover; when paused the ring breathes slowly instead of going flat.
            let punch = CGFloat(exp(-BeatDetector.shared.sinceBeat(t) * 7)) * (player.isPlaying ? 1 : 0)
            let bands: [Float] = player.isPlaying ? raw : raw.enumerated().map { i, v in
                max(v, Float(0.07 + 0.05 * sin(t * 1.4 + Double(i) * 0.25)))
            }
            let coverD = size * 0.44
            let pal = player.activePalette
            let style = styleOverride ?? settings.style
            let spin = settings.spinCover ? Angle.degrees(player.position * 20) : .zero
            ZStack {
                Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: true) { gc, sz in
                    Visualizer.draw(style: style, bands: bands, bass: bass + punch * 0.25, palette: pal,
                                    in: gc, size: sz, coverRadius: coverD / 2, time: t)
                }
                CoverDisc(image: player.artwork, diameter: coverD)
                    .rotationEffect(spin)
                    .scaleEffect(1 + bass * 0.035 + punch * 0.045)
                    .shadow(color: Color(nsColor: pal.glow).opacity(0.55), radius: size * 0.06)
            }
            .frame(width: size, height: size)
        }
    }
}

// MARK: - Kinetic lyrics

/// Wraps words like text, aligned to a horizontal edge, sharing a baseline per row.
struct FlowLayout: Layout {
    var alignment: HorizontalAlignment = .trailing
    var spacing: CGFloat = 10
    var lineSpacing: CGFloat = 0

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var ascent: CGFloat = 0; var descent: CGFloat = 0 }

    private func rows(_ maxWidth: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for (i, sv) in subviews.enumerated() {
            let d = sv.dimensions(in: .unspecified)
            let w = d.width
            let base = d[VerticalAlignment.lastTextBaseline]
            var row = rows[rows.count - 1]
            let needed = row.indices.isEmpty ? w : row.width + spacing + w
            if needed > maxWidth && !row.indices.isEmpty {
                rows.append(Row())
                row = Row()
            }
            row.width = row.indices.isEmpty ? w : row.width + spacing + w
            row.indices.append(i)
            row.ascent = max(row.ascent, base)
            row.descent = max(row.descent, d.height - base)
            rows[rows.count - 1] = row
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        let rs = rows(maxW, subviews)
        let w = rs.map(\.width).max() ?? 0
        let h = rs.reduce(0) { $0 + $1.ascent + $1.descent } + CGFloat(max(0, rs.count - 1)) * lineSpacing
        return CGSize(width: proposal.width ?? w, height: max(0, h))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rs = rows(bounds.width, subviews)
        var y = bounds.minY
        for row in rs {
            var x: CGFloat = bounds.maxX - row.width
            if alignment == .leading { x = bounds.minX }
            else if alignment == .center { x = bounds.midX - row.width / 2 }
            for i in row.indices {
                let d = subviews[i].dimensions(in: .unspecified)
                let base = d[VerticalAlignment.lastTextBaseline]
                subviews[i].place(at: CGPoint(x: x, y: y + row.ascent - base), anchor: .topLeading,
                                  proposal: ProposedViewSize(width: d.width, height: d.height))
                x += d.width + spacing
            }
            y += row.ascent + row.descent + lineSpacing
        }
    }
}

enum Kinetic {
    static let minorWords: Set<String> = [
        "a", "an", "the", "i", "i'm", "im", "i've", "i'll", "i'd", "to", "of", "in", "on", "it", "it's", "its",
        "is", "and", "or", "for", "my", "me", "you", "you're", "we", "be", "so", "at", "by", "oh", "but", "as",
        "if", "your", "do", "no", "up", "that", "with", "just", "this", "was", "are", "am", "he", "she", "they",
        "from", "can", "all", "got", "get", "yeah", "ooh", "ah", "into", "our", "his", "her", "what", "when",
    ]

    static func isMinor(_ word: String) -> Bool {
        let w = word.lowercased().trimmingCharacters(in: .punctuationCharacters)
            .replacingOccurrences(of: "’", with: "'")
        return minorWords.contains(w) || w.count <= 1
    }

    static func ease(_ x: Double) -> Double {
        let c = max(0, min(1, x))
        return 1 - pow(1 - c, 3)
    }
}

struct KineticLine: View {
    let text: String
    let since: Double        // seconds since the line started
    let duration: Double     // how long the line stays
    let exit: Double         // 0…1 fade-out progress
    let fontSize: CGFloat
    let alignment: HorizontalAlignment
    var instant = false
    /// When each word is sung (seconds from the line start). Falls back to an even reveal.
    var wordTimes: [Double]? = nil
    /// Karaoke: tint the word being sung right now.
    var highlight: Color? = nil

    var body: some View {
        let words = text.split(separator: " ").map(String.init)
        let reveal = min(duration * 0.55, Double(words.count) * 0.3)
        let times: [Double] = (wordTimes?.count == words.count) ? (wordTimes ?? [])
            : words.indices.map { words.count <= 1 ? 0 : reveal * Double($0) / Double(words.count) }
        // Faster words get quicker entrances so rap never lags behind.
        let gaps: [Double] = times.indices.map { i in i + 1 < times.count ? times[i + 1] - times[i] : 0.4 }
        var current = -1
        for (i, st) in times.enumerated() where since >= st { current = i }
        return FlowLayout(alignment: alignment, spacing: fontSize * 0.2, lineSpacing: -fontSize * 0.08) {
            ForEach(Array(words.enumerated()), id: \.offset) { idx, word in
                let dur = max(0.1, min(0.32, gaps[idx] * 0.9))
                let e: CGFloat = instant ? 1 : CGFloat(Kinetic.ease((since - times[idx]) / dur))
                let x: CGFloat = CGFloat(exit)
                let minor = Kinetic.isMinor(word)
                let size: CGFloat = minor ? fontSize * 0.5 : fontSize
                let lit = highlight != nil && idx == current && !instant
                Text(word.uppercased())
                    .font(.system(size: size, weight: .black).width(.condensed))
                    .foregroundColor(lit ? (highlight ?? .white) : .white.opacity(minor ? 0.86 : 1))
                    .fixedSize()
                    .scaleEffect(1.38 - 0.38 * e + x * 0.08, anchor: .bottom)
                    .blur(radius: (1 - e) * 9 + x * 10)
                    .offset(y: (1 - e) * fontSize * 0.22 - x * fontSize * 0.35)
                    .opacity(Double(e * (1 - x)))
            }
        }
        .shadow(color: .black.opacity(0.45), radius: fontSize * 0.25, y: 2)
    }
}

/// Lyric lines cut into readable chunks (long rap lines become several short ones), with word times.
final class KineticChunks {
    struct Chunk {
        let time: Double
        let words: [String]
        let times: [Double]      // relative to `time`
    }
    static let shared = KineticChunks()
    private var key = ""
    private(set) var chunks: [Chunk] = []

    func update(_ lines: [LyricLine]) {
        let k = "\(lines.count)|\(lines.first?.time ?? -1)|\(lines.last?.time ?? -1)"
        guard k != key else { return }
        key = k
        let timed = LyricTiming.words(for: lines)
        var out: [Chunk] = []
        var i = 0
        for (li, line) in lines.enumerated() {
            if line.text.trimmingCharacters(in: .whitespaces).isEmpty {
                out.append(Chunk(time: line.time, words: [], times: []))
                continue
            }
            var ws: [TimedWord] = []
            while i < timed.count && timed[i].line < li { i += 1 }
            while i < timed.count && timed[i].line == li { ws.append(timed[i]); i += 1 }
            guard !ws.isEmpty else { continue }
            let parts = ws.count <= 9 ? 1 : Int((Double(ws.count) / 7).rounded(.up))
            let per = Int((Double(ws.count) / Double(parts)).rounded(.up))
            var start = 0
            while start < ws.count {
                let slice = Array(ws[start..<min(ws.count, start + per)])
                let t0 = slice[0].time
                out.append(Chunk(time: t0, words: slice.map(\.text), times: slice.map { $0.time - t0 }))
                start += per
            }
        }
        chunks = out
    }

    func index(at pos: Double) -> Int? {
        var lo = 0, hi = chunks.count - 1, ans: Int? = nil
        while lo <= hi {
            let mid = (lo + hi) / 2
            if chunks[mid].time <= pos { ans = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return ans
    }
}

struct KineticLyrics: View {
    @ObservedObject var lyrics = Lyrics.shared
    @ObservedObject var player = Player.shared
    @ObservedObject var settings = Settings.shared
    let fontSize: CGFloat
    let width: CGFloat
    let height: CGFloat
    var alignment: HorizontalAlignment = .trailing

    var body: some View {
        KineticChunks.shared.update(lyrics.lines)
        return TimelineView(.animation(minimumInterval: 1.0 / 40, paused: !player.isPlaying && lyrics.isTimed)) { _ in
            content(LyricTiming.position)
                .frame(width: width, height: height, alignment: Alignment(horizontal: alignment, vertical: .center))
        }
    }

    @ViewBuilder
    private func content(_ pos: Double) -> some View {
        let frameAlign = Alignment(horizontal: alignment, vertical: .center)
        let chunks = KineticChunks.shared.chunks
        let hl: Color? = settings.karaoke ? Color(nsColor: player.activePalette.accent) : nil
        if lyrics.isTimed, let i = KineticChunks.shared.index(at: pos), i < chunks.count {
            let chunk = chunks[i]
            let next = i + 1 < chunks.count ? chunks[i + 1].time : chunk.time + 6
            let dur = min(max(next - chunk.time, 0.6), 9)
            let since = pos - chunk.time
            let exit = since > dur ? min(1, (since - dur) / 0.45) : 0
            ZStack(alignment: frameAlign) {
                if i > 0, since < 0.35, !chunks[i - 1].words.isEmpty {
                    KineticLine(text: chunks[i - 1].words.joined(separator: " "), since: 99, duration: 4,
                                exit: min(1, since / 0.35), fontSize: fontSize, alignment: alignment)
                }
                if !chunk.words.isEmpty {
                    KineticLine(text: chunk.words.joined(separator: " "), since: since, duration: dur, exit: exit,
                                fontSize: fontSize, alignment: alignment, wordTimes: chunk.times, highlight: hl)
                } else {
                    Text("♪").font(.system(size: fontSize * 0.6, weight: .bold))
                        .foregroundColor(.white.opacity(0.5 * (1 - exit)))
                }
            }
            .id(i)
        } else if let t = player.track {
            // Before the first line / no lyrics: show the title in the same style.
            VStack(alignment: alignment, spacing: fontSize * 0.15) {
                KineticLine(text: t.name, since: 99, duration: 4, exit: 0, fontSize: fontSize * 0.9,
                            alignment: alignment, instant: true)
                Text(subtitle(t))
                    .font(.system(size: fontSize * 0.26, weight: .semibold))
                    .tracking(fontSize * 0.04)
                    .foregroundColor(.white.opacity(0.6))
            }
        } else {
            Color.clear.frame(height: fontSize)
        }
    }

    private func subtitle(_ t: TrackInfo) -> String {
        var s = t.artist.uppercased()
        switch lyrics.status {
        case .loading: s += "  ·  FINDING LYRICS"
        case .instrumental: s += "  ·  INSTRUMENTAL"
        case .notFound, .unsynced: s += "  ·  NO SYNCED LYRICS"
        default: break
        }
        return s
    }
}

// MARK: - The main desktop widget

struct HeroWidget: View {
    @ObservedObject var settings = Settings.shared
    var body: some View {
        let s = CGFloat(settings.heroScale)
        HStack(spacing: 24 * s) {
            if settings.showLyrics {
                KineticLyrics(fontSize: 46 * s, width: 500 * s, height: 400 * s)
            }
            HeroRing(size: 400 * s)
        }
        .padding(10 * s)
    }
}
