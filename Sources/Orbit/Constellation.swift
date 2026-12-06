import SwiftUI
import AppKit
import QuartzCore

// MARK: - Model: lyric words (or short phrases) as stars, grouped into constellations

struct StarWord {
    let text: String
    let time: Double          // when it lands (song seconds; wall-clock seconds in beat mode)
    let group: Int
    let pos: CGPoint          // world position (group offset applied)
    let link: Int?            // optional extra connection to an older star in the same group
    let minor: Bool
    let labelSide: Int        // 0 upper-right, 1 lower-right, 2 upper-left, 3 lower-left
    let anim: Double          // how long its landing animations take (shorter on fast verses)
}

struct StarGroup {
    let first: Int
    let last: Int
    let center: CGPoint
    let size: CGSize
}

/// Builds (and caches) the constellations for the current song.
/// With timed lyrics everything is laid out ahead of time; without lyrics, stars land on the beat.
final class ConstellationModel {
    static let shared = ConstellationModel()
    private(set) var words: [StarWord] = []
    private(set) var groups: [StarGroup] = []
    private(set) var live = false
    private var key = ""

    // Beat mode
    private var vocab: [String] = []
    private var seenBeats = 0
    private var liveRng = SplitMix64(seed: 99)
    private var livePts: [CGPoint] = []

    static let maxPerGroup = 16
    static let groupSpacing: CGFloat = 1600
    static let halfW: CGFloat = 470
    static let halfH: CGFloat = 210

    func update(track: TrackInfo?, lines: [LyricLine], timed: Bool) {
        let id = track?.id ?? "none"
        let k = "\(id)|\(timed)|\(lines.count)|\(lines.first?.time ?? -1)|\(lines.last?.time ?? -1)"
        guard k != key else { return }
        key = k
        let meta = ConstellationModel.metadataWords(track)
        if timed && !lines.isEmpty {
            live = false
            build(tokens: ConstellationModel.tokens(lines: lines, meta: meta), seed: ConstellationModel.seed(id))
        } else {
            // No usable lyrics: song details first, then plain stars, one per beat.
            live = true
            words = []
            groups = []
            vocab = meta
            seenBeats = BeatDetector.shared.count
            liveRng = SplitMix64(seed: ConstellationModel.seed(id))
            livePts = []
        }
    }

    static func metadataWords(_ t: TrackInfo?) -> [String] {
        guard let t = t else { return [] }
        let title = Lyrics.titleVariants(t.name).last ?? t.name
        var out = title.split(separator: " ").map(String.init)
        out += (Lyrics.artistVariants(t.artist).first ?? t.artist).split(separator: " ").map(String.init)
        if Lyrics.normalize(t.album) != Lyrics.normalize(title) {
            out += t.album.split(separator: " ").prefix(4).map(String.init)
        }
        return Array(out.prefix(12))
    }

    static func seed(_ s: String) -> UInt64 {
        var h: UInt64 = 1469598103934665603
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return h
    }

    /// Words → tokens. On fast verses neighbouring words share a star (up to 3 per star),
    /// so nothing piles up. Returns tokens split into groups.
    private static func tokens(lines: [LyricLine], meta: [String]) -> [[(String, Double)]] {
        let ws = LyricTiming.words(for: lines)
        var toks: [(text: String, time: Double, last: Double, count: Int, line: Int)] = []
        for w in ws {
            if var cur = toks.last, cur.line == w.line, cur.count < 3, w.time - cur.last < 0.22 {
                cur.text += " " + w.text
                cur.last = w.time
                cur.count += 1
                toks[toks.count - 1] = cur
            } else {
                toks.append((w.text, w.time, w.time, 1, w.line))
            }
        }
        var groups: [[(String, Double)]] = []
        // Song details while the intro plays.
        if let first = toks.first?.time, first > 3.0, !meta.isEmpty {
            let n = min(meta.count, 10)
            let step = min(0.55, (first - 1.2) / Double(n))
            groups.append((0..<n).map { (meta[$0], 0.4 + Double($0) * step) })
        }
        var cur: [(String, Double)] = []
        var lastTime = -Double.infinity
        for t in toks {
            if !cur.isEmpty && (cur.count >= maxPerGroup || t.time - lastTime > 3.5) {
                groups.append(cur)
                cur = []
            }
            cur.append((t.text, t.time))
            lastTime = t.last
        }
        if !cur.isEmpty { groups.append(cur) }
        return groups
    }

    /// Next star position: a step from the previous one, filling a wide oval, clear of other stars.
    private static func nextPoint(after pts: [CGPoint], wordLength: Int, rng: inout SplitMix64) -> CGPoint {
        guard let prev = pts.last else {
            return CGPoint(x: -halfW * CGFloat.random(in: 0.55...0.8, using: &rng),
                           y: halfH * CGFloat.random(in: -0.5...0.5, using: &rng))
        }
        var best = prev
        var bestScore = -CGFloat.infinity
        for _ in 0..<24 {
            let ang = CGFloat.random(in: -CGFloat.pi...CGFloat.pi, using: &rng)
            let len = CGFloat.random(in: 125...195, using: &rng) * (1 + CGFloat(min(wordLength, 12)) * 0.02)
            let p = CGPoint(x: prev.x + cos(ang) * len, y: prev.y + sin(ang) * len)
            var minD = CGFloat.infinity
            for q in pts { minD = min(minD, hypot(p.x - q.x, p.y - q.y)) }
            let e = (p.x / halfW) * (p.x / halfW) + (p.y / halfH) * (p.y / halfH)
            let flow = (p.x - prev.x) * 0.12
            let score = min(minD, 230) - max(0, e - 1) * 420 + flow + CGFloat.random(in: 0...18, using: &rng)
            if score > bestScore {
                bestScore = score
                best = p
            }
        }
        return best
    }

    /// Picks the corner around a star where its small label overlaps the fewest stars and labels.
    private static func labelSide(for p: CGPoint, text: String, stars: [CGPoint], labels: [CGRect]) -> (Int, CGRect) {
        let w = CGFloat(text.count) * 11.5 + 8, h: CGFloat = 26
        let rects = [CGRect(x: p.x + 11, y: p.y - h, width: w, height: h),
                     CGRect(x: p.x + 11, y: p.y + 4, width: w, height: h),
                     CGRect(x: p.x - 11 - w, y: p.y - h, width: w, height: h),
                     CGRect(x: p.x - 11 - w, y: p.y + 4, width: w, height: h)]
        var bestSide = 0
        var bestCost = Int.max
        for (side, r) in rects.enumerated() {
            let grown = r.insetBy(dx: -6, dy: -6)
            var cost = side                                   // gentle preference for upper-right
            for s in stars where s != p && grown.contains(s) { cost += 10 }
            for l in labels where l.intersects(grown) { cost += 10 }
            if cost < bestCost { bestCost = cost; bestSide = side }
        }
        return (bestSide, rects[bestSide])
    }

    private func build(tokens timed: [[(String, Double)]], seed: UInt64) {
        var outWords: [StarWord] = []
        var outGroups: [StarGroup] = []
        // Animation length for each token follows the gap to the next one.
        let allTimes = timed.flatMap { $0.map { $0.1 } }
        var flatIndex = 0
        for (g, list) in timed.enumerated() {
            var rng = SplitMix64(seed: seed ^ (UInt64(g + 1) &* 0x9E37_79B9))
            var pts: [CGPoint] = []
            for item in list {
                pts.append(ConstellationModel.nextPoint(after: pts, wordLength: item.0.count, rng: &rng))
            }
            let minX = pts.map(\.x).min() ?? 0, maxX = pts.map(\.x).max() ?? 0
            let minY = pts.map(\.y).min() ?? 0, maxY = pts.map(\.y).max() ?? 0
            let mid = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
            let offset = CGPoint(x: CGFloat(g) * ConstellationModel.groupSpacing, y: g % 2 == 0 ? 0 : 140)
            let first = outWords.count
            var placedLabels: [CGRect] = []
            let local = pts.map { CGPoint(x: $0.x - mid.x, y: $0.y - mid.y) }
            for (k, item) in list.enumerated() {
                let p = CGPoint(x: local[k].x + offset.x, y: local[k].y + offset.y)
                var link: Int? = nil
                if k >= 3 && CGFloat.random(in: 0...1, using: &rng) < 0.3 {
                    var bestJ = -1
                    var bestD = CGFloat.infinity
                    for j in 0..<(k - 1) {
                        let d = hypot(local[j].x - local[k].x, local[j].y - local[k].y)
                        if d < bestD { bestD = d; bestJ = j }
                    }
                    if bestJ >= 0 && bestD < 260 { link = first + bestJ }
                }
                let (side, rect) = ConstellationModel.labelSide(for: local[k], text: item.0, stars: local, labels: placedLabels)
                placedLabels.append(rect)
                let gap = flatIndex + 1 < allTimes.count ? allTimes[flatIndex + 1] - item.1 : 1.0
                let anim = max(0.08, min(0.3, gap * 0.7))
                outWords.append(StarWord(text: item.0, time: item.1, group: g, pos: p, link: link,
                                         minor: Kinetic.isMinor(item.0), labelSide: side, anim: anim))
                flatIndex += 1
            }
            outGroups.append(StarGroup(first: first, last: outWords.count - 1, center: offset,
                                       size: CGSize(width: max(200, maxX - minX), height: max(120, maxY - minY))))
        }
        words = outWords
        groups = outGroups
    }

    /// Beat mode: drop a new star on each detected beat (call on the main thread, once per frame).
    func feedBeats(now t: Double) {
        guard live else { return }
        let c = BeatDetector.shared.count
        guard c != seenBeats else { return }
        seenBeats = c
        let perGroup = 12
        let g = words.count / perGroup
        let k = words.count % perGroup
        if k == 0 { livePts = [] }
        let i = words.count
        let text: String
        if i < vocab.count { text = vocab[i] }
        else if !vocab.isEmpty && i % 4 == 0 { text = vocab[(i / 4) % vocab.count] }
        else { text = "" }
        let p = ConstellationModel.nextPoint(after: livePts, wordLength: text.count, rng: &liveRng)
        livePts.append(p)
        let offset = CGPoint(x: CGFloat(g) * ConstellationModel.groupSpacing, y: g % 2 == 0 ? 0 : 140)
        let world = CGPoint(x: p.x + offset.x, y: p.y + offset.y)
        if k == 0 {
            groups.append(StarGroup(first: i, last: i, center: offset,
                                    size: CGSize(width: ConstellationModel.halfW * 2, height: ConstellationModel.halfH * 2)))
        } else if let lastG = groups.last {
            groups[groups.count - 1] = StarGroup(first: lastG.first, last: i, center: lastG.center, size: lastG.size)
        }
        words.append(StarWord(text: text, time: t, group: g, pos: world, link: nil,
                              minor: text.isEmpty || Kinetic.isMinor(text), labelSide: 0, anim: 0.25))
        // Keep memory bounded on long sessions.
        if words.count > perGroup * 40 { key = "" }
    }

    /// Index of the most recent star that has landed at `t`.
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

/// Smoothed camera + transient effects. Only ever touched on the main thread.
final class StarScene {
    var center = CGPoint.zero
    var scale: CGFloat = 1
    var lastT: Double = 0
    var initialised = false
    var beatsSeen = 0
    var lastShooting: Double = -100
    var shooting: [(start: Double, from: CGPoint, angle: CGFloat)] = []
}

/// Everything the renderer needs for one frame (plain values, safe to draw off the main thread).
struct StarFrame {
    let words: [StarWord]
    let groups: [StarGroup]
    let li: Int?
    let pos: Double
    let t: Double
    let bass: CGFloat
    let camCenter: CGPoint
    let camScale: CGFloat
    let shooting: [(start: Double, from: CGPoint, angle: CGFloat)]
}

// MARK: - The view

struct ConstellationView: View {
    @ObservedObject var player = Player.shared
    @ObservedObject var lyrics = Lyrics.shared
    @ObservedObject var settings = Settings.shared
    let size: CGSize
    @State private var scene = StarScene()

    static let gold = Color(red: 0.86, green: 0.73, blue: 0.48)

    var body: some View {
        let model = ConstellationModel.shared
        model.update(track: player.track, lines: lyrics.lines, timed: lyrics.isTimed)
        let accent = Color(nsColor: player.activePalette.glow)
        let marker = settings.useAlbumColors ? accent : Color(red: 0.95, green: 0.12, blue: 0.1)
        return TimelineView(.animation(minimumInterval: player.isPlaying ? nil : 1.0 / 20, paused: false)) { ctx in
            let frame = makeFrame(t: ctx.date.timeIntervalSinceReferenceDate, model: model)
            Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: true) { gc, sz in
                ConstellationView.draw(gc, size: sz, f: frame, marker: marker)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    /// Runs on the main thread: advances beats, camera and effects, then hands over a snapshot.
    private func makeFrame(t: Double, model: ConstellationModel) -> StarFrame {
        let bands = AudioEngine.shared.bands(time: t, playing: player.isPlaying)
        let bassF = AudioEngine.bass(bands)
        BeatDetector.shared.update(bass: bassF, t: t)
        model.feedBeats(now: t)
        let pos = model.live ? t : LyricTiming.position
        let li = model.lastIndex(at: pos)
        let S = size.width / 1440

        if let li = li, li < model.words.count {
            let group = model.groups[model.words[li].group]
            let fit = min(1.05, min(size.width * 0.74 / (group.size.width * S + 1),
                                    size.height * 0.5 / (group.size.height * S + 1)))
            let dt = scene.initialised ? min(0.1, max(0, t - scene.lastT)) : 1
            let k = CGFloat(1 - exp(-3.2 * dt))
            if !scene.initialised {
                scene.center = group.center
                scene.scale = fit
                scene.initialised = true
            } else {
                scene.center.x += (group.center.x - scene.center.x) * k
                scene.center.y += (group.center.y - scene.center.y) * k
                scene.scale += (fit - scene.scale) * k
            }
        }
        scene.lastT = t

        // A shooting star on big hits, at most every few seconds.
        let beats = BeatDetector.shared.count
        if beats != scene.beatsSeen {
            scene.beatsSeen = beats
            if BeatDetector.shared.lastStrength > 0.78 && t - scene.lastShooting > 5 && player.isPlaying {
                scene.lastShooting = t
                let fromX = CGFloat.random(in: 0.15...0.85)
                scene.shooting.append((t, CGPoint(x: fromX, y: CGFloat.random(in: 0.05...0.25)),
                                       CGFloat.random(in: 0.35...0.6) * (Bool.random() ? 1 : -1) + .pi / 2))
            }
        }
        scene.shooting.removeAll { t - $0.start > 1.2 }

        return StarFrame(words: model.words, groups: model.groups, li: li, pos: pos, t: t,
                         bass: CGFloat(bassF), camCenter: scene.center, camScale: scene.scale,
                         shooting: scene.shooting)
    }

    // MARK: Rendering (pure function of the snapshot)

    static func draw(_ gc: GraphicsContext, size: CGSize, f: StarFrame, marker: Color) {
        let S = size.width / 1440
        drawSky(gc, size: size, t: f.t)
        for s in f.shooting { drawShootingStar(gc, size: size, s: s, t: f.t, S: S) }

        guard let li = f.li, li < f.words.count else { return }
        let words = f.words
        let gi = words[li].group
        let group = f.groups[gi]
        let Z = S * f.camScale
        let origin = CGPoint(x: size.width / 2, y: size.height * 0.5)
        func screen(_ p: CGPoint) -> CGPoint {
            CGPoint(x: origin.x + (p.x - f.camCenter.x) * Z, y: origin.y + (p.y - f.camCenter.y) * Z)
        }

        // Earlier constellations linger faintly in the night sky.
        let sinceGroup = f.pos - words[group.first].time
        let skySpots = [CGPoint(x: size.width * 0.16, y: size.height * 0.2), CGPoint(x: size.width * 0.84, y: size.height * 0.8)]
        for back in 1...2 where gi - back >= 0 {
            let old = f.groups[gi - back]
            var g = gc
            g.opacity = 0.16 * (back == 1 ? min(1, sinceGroup / 1.0) : 1)
            drawFaint(g, words: words, group: old, at: skySpots[back - 1], Z: S * 0.3)
        }

        // The previous constellation fades away in place while the camera glides on.
        if gi > 0 && sinceGroup < 1.0 {
            let prev = f.groups[gi - 1]
            var g = gc
            g.opacity = Double(max(0, 1 - sinceGroup / 1.0))
            drawGroup(g, words: words, range: prev.first...prev.last, newest: -1, pos: f.pos, t: f.t,
                      bass: 0, marker: marker, Z: Z, screen: screen)
        }
        drawGroup(gc, words: words, range: group.first...li, newest: li, pos: f.pos, t: f.t,
                  bass: f.bass, marker: marker, Z: Z, screen: screen)
    }

    /// Fixed field of tiny twinkling stars.
    private static func drawSky(_ gc: GraphicsContext, size: CGSize, t: Double) {
        var rng = SplitMix64(seed: 0x5EED)
        for i in 0..<70 {
            let x = CGFloat.random(in: 0...1, using: &rng) * size.width
            let y = CGFloat.random(in: 0...1, using: &rng) * size.height
            let r = CGFloat.random(in: 0.6...1.6, using: &rng) * max(0.7, size.width / 1440)
            let tw = 0.25 + 0.25 * sin(t * Double.random(in: 0.6...1.8, using: &rng) + Double(i))
            gc.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                    with: .color(Color.white.opacity(tw * 0.5)))
        }
    }

    private static func drawShootingStar(_ gc: GraphicsContext, size: CGSize,
                                         s: (start: Double, from: CGPoint, angle: CGFloat), t: Double, S: CGFloat) {
        let age = t - s.start
        let p = CGFloat(StarShapes.ease(age / 0.9))
        let fade = max(0, 1 - age / 1.2)
        let start = CGPoint(x: s.from.x * size.width, y: s.from.y * size.height)
        let travel = size.width * 0.45 * p
        let head = CGPoint(x: start.x + cos(s.angle) * travel, y: start.y + sin(s.angle) * travel * 0.45)
        let tailLen = 160 * S
        let tail = CGPoint(x: head.x - cos(s.angle) * tailLen, y: head.y - sin(s.angle) * tailLen * 0.45)
        var line = Path()
        line.move(to: tail)
        line.addLine(to: head)
        gc.stroke(line, with: .linearGradient(Gradient(colors: [Color.white.opacity(0), Color.white.opacity(0.85 * fade)]),
                                             startPoint: tail, endPoint: head),
                  style: StrokeStyle(lineWidth: 2 * S, lineCap: .round))
        gc.fill(StarShapes.sparkle(head, 5 * S), with: .color(Color.white.opacity(fade)))
    }

    private static func drawFaint(_ gc: GraphicsContext, words: [StarWord], group: StarGroup, at spot: CGPoint, Z: CGFloat) {
        let gold = ConstellationView.gold
        func p(_ w: StarWord) -> CGPoint {
            CGPoint(x: spot.x + (w.pos.x - group.center.x) * Z, y: spot.y + (w.pos.y - group.center.y) * Z)
        }
        var path = Path()
        for i in group.first...group.last {
            if i == group.first { path.move(to: p(words[i])) } else { path.addLine(to: p(words[i])) }
        }
        gc.stroke(path, with: .color(gold), lineWidth: 1)
        for i in group.first...group.last {
            gc.fill(StarShapes.sparkle(p(words[i]), 4), with: .color(gold))
        }
    }

    private static func drawGroup(_ gc: GraphicsContext, words: [StarWord], range: ClosedRange<Int>, newest: Int,
                                  pos: Double, t: Double, bass: CGFloat, marker: Color, Z: CGFloat,
                                  screen: (CGPoint) -> CGPoint) {
        let gold = ConstellationView.gold

        // 1. Connecting lines, each drawing itself out as its star lands
        for i in range where i > range.lowerBound {
            let grow = CGFloat(StarShapes.ease((pos - words[i].time) / words[i].anim))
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
            gc.fill(StarShapes.sparkle(p, 8.5 * Z), with: .color(gold.opacity(0.9 * twinkle)))
        }

        // 3. The red marker shoots from the previous star to the newest one
        if newest >= 0 {
            let w = words[newest]
            let target = screen(w.pos)
            let travel = StarShapes.ease((pos - w.time) / w.anim)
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
            if w.text.isEmpty { continue }
            let appear = StarShapes.ease((pos - w.time) / w.anim)
            if appear <= 0 { continue }
            let shrinkDur = i + 1 < words.count ? max(0.12, min(0.45, words[i + 1].anim * 1.4)) : 0.45
            let shrink: Double = i == newest ? 0
                : (i + 1 < words.count ? StarShapes.ease((pos - words[i + 1].time) / shrinkDur) : 1)
            let phrase = w.text.contains(" ")
            let bigSize: CGFloat = (w.minor ? 48 : (phrase ? 54 : 66)) * Z
            let smallSize: CGFloat = 20 * Z
            let s = CGFloat(shrink)
            let fontSize = (bigSize + (smallSize - bigSize) * s) * CGFloat(0.85 + 0.15 * appear)
            let text = Text(w.text)
                .font(.system(size: max(4, fontSize), weight: .bold, design: .rounded))
                .foregroundColor(ConstellationView.gold)
            let resolved = gc.resolve(text)
            let m = resolved.measure(in: CGSize(width: 4000, height: 1000))
            let p = screen(w.pos)
            let bigOrigin = CGPoint(x: p.x - m.width / 2, y: p.y - 14 * Z - m.height)
            let smallOrigin: CGPoint
            switch w.labelSide {
            case 1: smallOrigin = CGPoint(x: p.x + 11 * Z, y: p.y + 4 * Z)
            case 2: smallOrigin = CGPoint(x: p.x - 11 * Z - m.width, y: p.y - m.height + 2 * Z)
            case 3: smallOrigin = CGPoint(x: p.x - 11 * Z - m.width, y: p.y + 4 * Z)
            default: smallOrigin = CGPoint(x: p.x + 11 * Z, y: p.y - m.height + 2 * Z)
            }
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
