import SwiftUI
import AppKit
import QuartzCore

// MARK: - Model: every lyric word as a star, grouped into constellations

struct StarWord {
    let text: String
    let time: Double          // when the word lands (song seconds)
    let group: Int
    let pos: CGPoint          // world position (group offset already applied)
    let link: Int?            // optional extra connection to an older star in the same group
    let minor: Bool
}

struct StarGroup {
    let first: Int            // index of first word
    let last: Int             // index of last word
    let center: CGPoint       // world centre of its bounding box
    let size: CGSize          // world size of its bounding box
}

/// Builds (and caches) the constellation layout for the current song's lyrics.
final class ConstellationModel {
    static let shared = ConstellationModel()
    private(set) var words: [StarWord] = []
    private(set) var groups: [StarGroup] = []
    private var key = ""

    static let maxWordsPerGroup = 15
    static let groupSpacing: CGFloat = 1600

    func update(trackID: String, title: String, artist: String, lines: [LyricLine], synced: Bool) {
        let k = "\(trackID)|\(synced)|\(lines.count)|\(lines.first?.time ?? -1)|\(lines.last?.time ?? -1)"
        guard k != key else { return }
        key = k
        var timed: [[(String, Double)]] = []
        if synced && !lines.isEmpty {
            timed = ConstellationModel.timeWords(lines)
        } else {
            // No synced lyrics: spell out the title and artist as one constellation.
            let ws = (title + " " + artist).split(separator: " ").map(String.init)
            timed = [ws.enumerated().map { ($0.element, 0.6 + Double($0.offset) * 0.55) }]
        }
        layout(timed, seed: ConstellationModel.seed(trackID))
    }

    private static func seed(_ s: String) -> UInt64 {
        var h: UInt64 = 1469598103934665603
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return h
    }

    /// Spreads each line's words over the time it is sung (weighted by word length).
    private static func timeWords(_ lines: [LyricLine]) -> [[(String, Double)]] {
        var groups: [[(String, Double)]] = []
        var cur: [(String, Double)] = []
        var lastEnd = -Double.infinity
        for (i, line) in lines.enumerated() {
            let ws = line.text.split(separator: " ").map(String.init).filter { !$0.isEmpty }
            if ws.isEmpty {                                   // instrumental break: close the constellation
                if !cur.isEmpty { groups.append(cur); cur = [] }
                continue
            }
            let next = i + 1 < lines.count ? lines[i + 1].time : line.time + 5
            let span = max(0.4, min(next, line.time + 7) - line.time)
            let chars = ws.reduce(0) { $0 + max(1, $1.count) }
            let window = min(span * 0.88, max(0.5, Double(chars) * 0.085))
            if !cur.isEmpty && (cur.count + ws.count > maxWordsPerGroup || line.time - lastEnd > 3.5) {
                groups.append(cur)
                cur = []
            }
            var before = 0
            for w in ws {
                cur.append((w, line.time + window * Double(before) / Double(chars)))
                before += max(1, w.count)
            }
            lastEnd = line.time + window
        }
        if !cur.isEmpty { groups.append(cur) }
        return groups
    }

    private func layout(_ timed: [[(String, Double)]], seed: UInt64) {
        var outWords: [StarWord] = []
        var outGroups: [StarGroup] = []
        for (g, list) in timed.enumerated() {
            var rng = SplitMix64(seed: seed ^ (UInt64(g + 1) &* 0x9E37_79B9))
            // Each star is a step away from the previous one, placed to fill a wide oval
            // (like a star map) while staying clear of the stars already there.
            let halfW: CGFloat = 470, halfH: CGFloat = 210
            var pts: [CGPoint] = []
            for (k, item) in list.enumerated() {
                if k == 0 {
                    pts.append(CGPoint(x: -halfW * CGFloat.random(in: 0.55...0.8, using: &rng),
                                       y: halfH * CGFloat.random(in: -0.5...0.5, using: &rng)))
                    continue
                }
                let prev = pts[k - 1]
                var best = prev
                var bestScore = -CGFloat.infinity
                for _ in 0..<24 {
                    let ang = CGFloat.random(in: -CGFloat.pi...CGFloat.pi, using: &rng)
                    let len = CGFloat.random(in: 125...195, using: &rng) * (1 + CGFloat(min(item.0.count, 10)) * 0.02)
                    let p = CGPoint(x: prev.x + cos(ang) * len, y: prev.y + sin(ang) * len)
                    var minD = CGFloat.infinity
                    for q in pts { minD = min(minD, hypot(p.x - q.x, p.y - q.y)) }
                    let e = (p.x / halfW) * (p.x / halfW) + (p.y / halfH) * (p.y / halfH)
                    // Drift gently left-to-right through the song so it reads like a sentence.
                    let flow = (p.x - prev.x) * 0.12
                    let score = min(minD, 230) - max(0, e - 1) * 420 + flow + CGFloat.random(in: 0...18, using: &rng)
                    if score > bestScore {
                        bestScore = score
                        best = p
                    }
                }
                pts.append(best)
            }
            // Centre the group and give it its own spot in the world (the camera pans between groups).
            let minX = pts.map(\.x).min() ?? 0, maxX = pts.map(\.x).max() ?? 0
            let minY = pts.map(\.y).min() ?? 0, maxY = pts.map(\.y).max() ?? 0
            let mid = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
            let offset = CGPoint(x: CGFloat(g) * ConstellationModel.groupSpacing, y: g % 2 == 0 ? 0 : 140)
            let first = outWords.count
            for (k, item) in list.enumerated() {
                let p = CGPoint(x: pts[k].x - mid.x + offset.x, y: pts[k].y - mid.y + offset.y)
                var link: Int? = nil
                if k >= 3 && CGFloat.random(in: 0...1, using: &rng) < 0.3 {
                    var bestJ = -1
                    var bestD = CGFloat.infinity
                    for j in 0..<(k - 1) {
                        let d = hypot(pts[j].x - pts[k].x, pts[j].y - pts[k].y)
                        if d < bestD { bestD = d; bestJ = j }
                    }
                    if bestJ >= 0 && bestD < 260 { link = first + bestJ }
                }
                outWords.append(StarWord(text: item.0, time: item.1, group: g, pos: p, link: link,
                                         minor: Kinetic.isMinor(item.0)))
            }
            outGroups.append(StarGroup(first: first, last: outWords.count - 1, center: offset,
                                       size: CGSize(width: max(200, maxX - minX), height: max(120, maxY - minY))))
        }
        words = outWords
        groups = outGroups
    }

    /// Index of the most recent word that has landed at `t`.
    func lastIndex(at t: Double) -> Int? {
        var lo = 0, hi = words.count - 1, ans: Int? = nil
        while lo <= hi {
            let mid = (lo + hi) / 2
            if words[mid].time <= t { ans = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return ans
    }
}

// MARK: - Drawing helpers

enum StarShapes {
    /// A four-point sparkle ✦ with concave sides.
    static func sparkle(_ c: CGPoint, _ r: CGFloat) -> Path {
        let k = r * 0.2
        var p = Path()
        p.move(to: CGPoint(x: c.x, y: c.y - r))
        p.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: CGPoint(x: c.x + k, y: c.y - k))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: CGPoint(x: c.x + k, y: c.y + k))
        p.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: CGPoint(x: c.x - k, y: c.y + k))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: CGPoint(x: c.x - k, y: c.y - k))
        p.closeSubpath()
        return p
    }

    static func ease(_ x: Double) -> Double {
        let c = max(0, min(1, x))
        return 1 - pow(1 - c, 3)
    }
}

/// Smoothed camera, so switching constellations glides instead of jumping.
final class StarCamera {
    var center = CGPoint.zero
    var scale: CGFloat = 1
    var lastT: Double = 0
    var initialised = false
}

// MARK: - The view

struct ConstellationView: View {
    @ObservedObject var player = Player.shared
    @ObservedObject var lyrics = Lyrics.shared
    @ObservedObject var settings = Settings.shared
    let size: CGSize
    @State private var cam = StarCamera()

    static let gold = Color(red: 0.86, green: 0.73, blue: 0.48)

    var body: some View {
        let model = ConstellationModel.shared
        model.update(trackID: player.track?.id ?? "none",
                     title: player.track?.name ?? "",
                     artist: player.track?.artist ?? "",
                     lines: lyrics.lines,
                     synced: lyrics.status == .synced)
        let accent = Color(nsColor: player.activePalette.glow)
        let markerColor = settings.useAlbumColors ? accent : Color(red: 0.95, green: 0.12, blue: 0.1)
        return TimelineView(.animation(minimumInterval: player.isPlaying ? nil : 1.0 / 20, paused: false)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let pos = player.position + settings.lyricsOffset
            let bands = AudioEngine.shared.bands(time: t, playing: player.isPlaying)
            let bass = CGFloat(AudioEngine.bass(bands))
            Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: true) { gc, sz in
                ConstellationView.draw(gc, size: sz, model: model, cam: cam, pos: pos, t: t,
                                       bass: bass, marker: markerColor)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    static func draw(_ gc: GraphicsContext, size: CGSize, model: ConstellationModel, cam: StarCamera,
                     pos: Double, t: Double, bass: CGFloat, marker: Color) {
        let words = model.words
        guard let li = model.lastIndex(at: pos) else { return }
        let S = size.width / 1440                        // design units → points
        let group = model.groups[words[li].group]

        // Camera: frame the whole constellation of the current group; glide between groups.
        let fitScale = min(1.05, min(size.width * 0.74 / (group.size.width * S + 1),
                                     size.height * 0.5 / (group.size.height * S + 1)))
        let dt = cam.initialised ? min(0.1, max(0, t - cam.lastT)) : 1
        cam.lastT = t
        let k = CGFloat(1 - exp(-3.2 * dt))
        if !cam.initialised {
            cam.center = group.center
            cam.scale = fitScale
            cam.initialised = true
        } else {
            cam.center.x += (group.center.x - cam.center.x) * k
            cam.center.y += (group.center.y - cam.center.y) * k
            cam.scale += (fitScale - cam.scale) * k
        }
        let Z = S * cam.scale
        let origin = CGPoint(x: size.width / 2, y: size.height * 0.5)
        func screen(_ p: CGPoint) -> CGPoint {
            CGPoint(x: origin.x + (p.x - cam.center.x) * Z, y: origin.y + (p.y - cam.center.y) * Z)
        }

        // Previous constellation fades away while the camera moves on.
        let groupStartTime = words[group.first].time
        let sinceGroup = pos - groupStartTime
        if words[li].group > 0 && sinceGroup < 1.0 {
            let prev = model.groups[words[li].group - 1]
            var g = gc
            g.opacity = Double(max(0, 1 - sinceGroup / 1.0))
            drawGroup(g, words: words, range: prev.first...prev.last, newest: -1, pos: pos, t: t,
                      bass: 0, marker: marker, Z: Z, screen: screen)
        }
        drawGroup(gc, words: words, range: group.first...li, newest: li, pos: pos, t: t,
                  bass: bass, marker: marker, Z: Z, screen: screen)
    }

    private static func drawGroup(_ gc: GraphicsContext, words: [StarWord], range: ClosedRange<Int>, newest: Int,
                                  pos: Double, t: Double, bass: CGFloat, marker: Color, Z: CGFloat,
                                  screen: (CGPoint) -> CGPoint) {
        let gold = ConstellationView.gold

        // 1. Connecting lines (each one draws itself out as its word lands)
        for i in range where i > range.lowerBound {
            let grow = CGFloat(StarShapes.ease((pos - words[i].time) / 0.3))
            let a = screen(words[i - 1].pos), b = screen(words[i].pos)
            var line = Path()
            line.move(to: a)
            line.addLine(to: CGPoint(x: a.x + (b.x - a.x) * grow, y: a.y + (b.y - a.y) * grow))
            gc.stroke(line, with: .color(gold.opacity(0.38)), lineWidth: max(0.7, 1.1 * Z))
            if let l = words[i].link, range.contains(l) {
                let c = screen(words[l].pos)
                var extra = Path()
                extra.move(to: b)
                extra.addLine(to: CGPoint(x: b.x + (c.x - b.x) * grow, y: b.y + (c.y - b.y) * grow))
                gc.stroke(extra, with: .color(gold.opacity(0.22)), lineWidth: max(0.6, 0.9 * Z))
            }
        }

        // 2. Stars
        for i in range where i != newest {
            let p = screen(words[i].pos)
            let twinkle = 0.7 + 0.3 * sin(t * 2.1 + Double(i) * 1.7)
            let r = 8.5 * Z
            gc.fill(StarShapes.sparkle(p, r), with: .color(gold.opacity(0.9 * twinkle)))
        }

        // 3. The red marker shoots from the previous star to the newest one
        if newest >= 0 {
            let w = words[newest]
            let target = screen(w.pos)
            let travel = StarShapes.ease((pos - w.time) / 0.28)
            var head = target
            if newest > range.lowerBound && travel < 1 {
                let from = screen(words[newest - 1].pos)
                head = CGPoint(x: from.x + (target.x - from.x) * CGFloat(travel),
                               y: from.y + (target.y - from.y) * CGFloat(travel))
                var tail = Path()
                tail.move(to: from)
                tail.addLine(to: head)
                gc.stroke(tail, with: .linearGradient(Gradient(colors: [marker.opacity(0), marker.opacity(0.9)]),
                                                     startPoint: from, endPoint: head),
                          style: StrokeStyle(lineWidth: 2.2 * Z, lineCap: .round))
            }
            let pulse = 1 + bass * 0.45
            let glowR = 26 * Z * pulse
            gc.fill(Path(ellipseIn: CGRect(x: head.x - glowR, y: head.y - glowR, width: glowR * 2, height: glowR * 2)),
                    with: .radialGradient(Gradient(colors: [marker.opacity(0.55), marker.opacity(0)]),
                                          center: head, startRadius: 0, endRadius: glowR))
            gc.fill(StarShapes.sparkle(head, 12 * Z * pulse), with: .color(marker))
            gc.fill(StarShapes.sparkle(head, 4 * Z), with: .color(Color.white.opacity(0.8)))
        }

        // 4. Words: the newest is big and bold, older ones shrink into small labels
        for i in range {
            let w = words[i]
            let appear = StarShapes.ease((pos - w.time) / 0.3)
            if appear <= 0 { continue }
            // A word stays big until the next one lands, then shrinks into a label.
            let shrink: Double = i == newest ? 0
                : (i + 1 < words.count ? StarShapes.ease((pos - words[i + 1].time) / 0.45) : 1)
            let bigSize: CGFloat = (w.minor ? 48 : 66) * Z
            let smallSize: CGFloat = 20 * Z
            let s = CGFloat(shrink)
            let fontSize = (bigSize + (smallSize - bigSize) * s) * CGFloat(0.85 + 0.15 * appear)
            let text = Text(w.text)
                .font(.system(size: max(4, fontSize), weight: .bold, design: .rounded))
                .foregroundColor(ConstellationView.gold)
            let resolved = gc.resolve(text)
            let m = resolved.measure(in: CGSize(width: 4000, height: 1000))
            let p = screen(w.pos)
            // Big: centred above its star. Small: tucked to the upper right of the star.
            let bigOrigin = CGPoint(x: p.x - m.width / 2, y: p.y - 14 * Z - m.height)
            let smallOrigin = CGPoint(x: p.x + 11 * Z, y: p.y - m.height + 2 * Z)
            let o = CGPoint(x: bigOrigin.x + (smallOrigin.x - bigOrigin.x) * s,
                            y: bigOrigin.y + (smallOrigin.y - bigOrigin.y) * s)
            var g = gc
            g.opacity = appear * (0.78 + 0.22 * (1 - shrink))
            if i == newest {
                g.drawLayer { layer in
                    layer.addFilter(.shadow(color: ConstellationView.gold.opacity(0.55), radius: 14 * Z))
                    layer.draw(text, at: o, anchor: .topLeading)
                }
            } else {
                g.draw(resolved, at: o, anchor: .topLeading)
            }
        }
    }
}

// MARK: - Glow that travels around the screen edges

final class GlowPhase {
    var phase: Double = 0
    var lastT: Double = 0
}

struct EdgeGlow: View {
    @ObservedObject var player = Player.shared
    @ObservedObject var settings = Settings.shared
    let size: CGSize
    let topInset: CGFloat
    @State private var state = GlowPhase()

    var body: some View {
        let color = settings.useAlbumColors ? Color(nsColor: player.activePalette.glow)
                                            : Color(nsColor: settings.customColor)
        return TimelineView(.animation(minimumInterval: player.isPlaying ? nil : 1.0 / 15, paused: false)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let bands = AudioEngine.shared.bands(time: t, playing: player.isPlaying)
            let bass = CGFloat(AudioEngine.bass(bands))
            Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: true) { gc, sz in
                EdgeGlow.draw(gc, size: sz, topInset: topInset, state: state, t: t, bass: bass,
                              playing: player.isPlaying, color: color)
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }

    /// A trimmed piece of the border, wrapping across the start of the path.
    private static func segment(_ path: Path, _ a: Double, _ b: Double) -> Path {
        var from = a.truncatingRemainder(dividingBy: 1)
        if from < 0 { from += 1 }
        var to = b.truncatingRemainder(dividingBy: 1)
        if to < 0 { to += 1 }
        if from <= to { return path.trimmedPath(from: CGFloat(from), to: CGFloat(to)) }
        var p = path.trimmedPath(from: CGFloat(from), to: 1)
        p.addPath(path.trimmedPath(from: 0, to: CGFloat(to)))
        return p
    }

    static func draw(_ gc: GraphicsContext, size: CGSize, topInset: CGFloat, state: GlowPhase,
                     t: Double, bass: CGFloat, playing: Bool, color: Color) {
        let dt = state.lastT == 0 ? 0 : min(0.1, max(0, t - state.lastT))
        state.lastT = t
        // One lap every ~9 s, pushed faster by the bass.
        let speed = (playing ? 0.11 : 0.03) + Double(bass) * 0.22
        state.phase = (state.phase + speed * dt).truncatingRemainder(dividingBy: 1)

        let S = max(0.6, size.width / 1440)
        let rect = CGRect(x: 0, y: topInset, width: size.width, height: size.height - topInset)
        let border = Path(rect)
        let energy = Double(0.75 + 0.25 * bass) * (playing ? 1 : 0.55)

        // Faint glow along the whole edge
        gc.stroke(border, with: .color(color.opacity(0.10 * energy)), lineWidth: 40 * S)
        gc.stroke(border, with: .color(color.opacity(0.22 * energy)), lineWidth: 8 * S)

        // Two bright streaks on opposite sides, each with a long tapering tail
        let tail = 0.2
        let pieces = 12
        let layers: [(CGFloat, Double)] = [(70, 0.07), (30, 0.2), (12, 0.55), (4, 1.0)]
        for head in [state.phase, state.phase + 0.5] {
            for n in 0..<pieces {
                let a = head - tail * Double(n + 1) / Double(pieces)
                let b = head - tail * Double(n) / Double(pieces)
                let fade = pow(1 - Double(n) / Double(pieces), 1.7)
                let seg = segment(border, a, b + 0.002)
                for (w, o) in layers {
                    gc.stroke(seg, with: .color(color.opacity(o * fade * energy)),
                              style: StrokeStyle(lineWidth: w * S, lineCap: .round))
                }
            }
            // Hot white-ish core at the head
            let core = segment(border, head - 0.012, head)
            gc.stroke(core, with: .color(Color.white.opacity(0.55 * energy)),
                      style: StrokeStyle(lineWidth: 2.5 * S, lineCap: .round))
        }
    }
}
