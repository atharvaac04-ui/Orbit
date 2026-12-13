import AppKit
import SwiftUI
import Metal
import MetalKit
import Vision
import CoreVideo
import CoreText

// ASCII Art visualizer: the album cover redrawn as live, full-screen text art.
//
// How it works
// 1. Once per song (background queue) the cover is analysed into a grid of cells:
//    colour, brightness, edge direction (→ - | / \ strokes), the brightest spot (the "light"),
//    and which areas are background (via Apple Vision saliency) so they can flow and ripple.
// 2. Every frame (main thread, ~1 ms) the engine picks a glyph + colour for each cell:
//    beat light ring, kick pump, bass wiggle, ripples, shimmer, scramble/decode on song change.
// 3. Metal draws all cells in one pass from a glyph atlas, so a whole Retina screen of
//    coloured characters costs almost nothing.

// MARK: - Glyphs

enum AsciiGlyphs {
    /// Index 0 is "empty". Order matters: the analysis stores indices into this list.
    static let chars: [String] = [" ", ".", "-", "|", "/", "\\", "=", "%", "#", "@", "0", "&", "8", "1", "+", "*", ":",
                                  ",", ";", "_", "(", ")", "<", ">", "^", "v", "~"]
    static let space: UInt8 = 0
    static let dot: UInt8 = 1
    static let dash: UInt8 = 2
    static let bar: UInt8 = 3
    static let slash: UInt8 = 4
    static let backslash: UInt8 = 5
    static let equals: UInt8 = 6
    static let underscore: UInt8 = 19
    static let leftParen: UInt8 = 20
    static let rightParen: UInt8 = 21
    static let less: UInt8 = 22
    static let greater: UInt8 = 23
    static let caret: UInt8 = 24
    static let vee: UInt8 = 25
    static let tilde: UInt8 = 26
    /// Brightness ramp for flat areas, light → dense:  : ; - = + * # % @
    static let ramp: [UInt8] = [16, 18, 2, 6, 14, 15, 8, 7, 9]
    /// Every edge stroke (corners are picked from these).
    static let strokes: Set<UInt8> = [2, 3, 4, 5, 19, 20, 21, 26]
    /// Dense characters used for the brightest parts of the cover.
    static let bright: [UInt8] = [7, 8, 9, 10, 11, 12]
    /// Characters used for shimmer and the scramble transition: 0 1 % + * = #
    static let scramble: [UInt8] = [10, 13, 7, 14, 15, 6, 8]
}

/// Tiny fast random generator (the frame loop asks for thousands of numbers).
struct FastRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
    /// 0 ..< 1
    mutating func unit() -> Float { Float(next() >> 40) / 16_777_216.0 }
    mutating func pick(_ list: [UInt8]) -> UInt8 { list[Int(next() % UInt64(list.count))] }
}

// MARK: - Cover analysis

final class AsciiCover {
    /// Cells are 1 wide × 1.8 tall (like a terminal character).
    static let cellAspect: Float = 1.8

    let gc: Int          // grid columns (covers the whole cover)
    let gr: Int          // grid rows
    let r: [Float], g: [Float], b: [Float]   // display colour per cell (already brightened)
    let lum: [Float]     // 0…1 brightness per cell
    let glyph: [UInt8]   // base glyph per cell
    let flow: [Float]    // 0…1 how much this cell wiggles/ripples (background, flat areas)
    let lightX: Float, lightY: Float          // brightest spot, in grid cells
    let rowPhase: [Float]

    private init(gc: Int, gr: Int, r: [Float], g: [Float], b: [Float], lum: [Float], glyph: [UInt8],
                 flow: [Float], lightX: Float, lightY: Float, rowPhase: [Float]) {
        self.gc = gc; self.gr = gr; self.r = r; self.g = g; self.b = b; self.lum = lum
        self.glyph = glyph; self.flow = flow; self.lightX = lightX; self.lightY = lightY; self.rowPhase = rowPhase
    }

    /// Grid that covers the cover exactly and fills a `cols × rows` screen (cropping the rest, which the camera pans over).
    static func gridSize(cols: Int, rows: Int, imageAspect a: Float) -> (Int, Int) {
        let fillRows = Int((Float(cols) * a / cellAspect).rounded())
        if fillRows >= rows { return (cols, fillRows) }
        let fillCols = Int((Float(rows) * cellAspect / max(0.05, a)).rounded())
        return (max(cols, fillCols), rows)
    }

    static func analyze(_ image: CGImage, cols: Int, rows: Int) -> AsciiCover? {
        let aspect = Float(image.height) / Float(max(1, image.width))
        let (gc, gr) = gridSize(cols: cols, rows: rows, imageAspect: aspect)
        guard gc > 2, gr > 2 else { return nil }
        let n = gc * gr

        // Draw the cover at 2×2 samples per cell (row 0 = top).
        let w = gc * 2, h = gr * 2
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let drawn: Bool = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: cs,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        var R = [Float](repeating: 0, count: n), G = R, B = R, L = R
        for y in 0..<gr {
            for x in 0..<gc {
                var rs: Float = 0, gs: Float = 0, bs: Float = 0
                for j in 0..<2 {
                    for i in 0..<2 {
                        let o = ((y * 2 + j) * w + x * 2 + i) * 4
                        rs += Float(px[o]); gs += Float(px[o + 1]); bs += Float(px[o + 2])
                    }
                }
                let k = y * gc + x
                R[k] = rs / 4; G[k] = gs / 4; B[k] = bs / 4
                L[k] = (0.2126 * R[k] + 0.7152 * G[k] + 0.0722 * B[k]) / 255
            }
        }

        let Lb = blur(L, gc, gr, passes: 1)    // edges
        let Ls = blur(L, gc, gr, passes: 6)    // broad structure, for strokes in flat areas
        let Ll = blur(L, gc, gr, passes: 4)    // to find the light

        var best: Float = -1, lx = 0, ly = 0
        for k in 0..<n where Ll[k] > best { best = Ll[k]; lx = k % gc; ly = k / gc }

        let sal = blur(saliency(image, gc: gc, gr: gr), gc, gr, passes: 2)

        // Edge direction → stroke. Screen y points down, so 45° (right & down) is "\".
        // Edge direction → one of 8 strokes:  - _ ~ \ ) | ( /
        func stroke(_ gx: Float, _ gy: Float) -> UInt8 {
            var a = atan2f(gy, gx) * 180 / .pi + 90
            a = a.truncatingRemainder(dividingBy: 180)
            if a < 0 { a += 180 }
            if a < 15 || a >= 165 {
                return (gy < 0 && (gx * gx + gy * gy).squareRoot() * 60 > 0.9) ? AsciiGlyphs.underscore : AsciiGlyphs.dash
            }
            if a < 30 || a >= 150 { return AsciiGlyphs.tilde }
            if a < 62 { return AsciiGlyphs.backslash }
            if a < 80 { return AsciiGlyphs.rightParen }
            if a < 100 { return AsciiGlyphs.bar }
            if a < 118 { return AsciiGlyphs.leftParen }
            return AsciiGlyphs.slash
        }
        func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
            let t = max(0, min(1, (x - e0) / (e1 - e0)))
            return t * t * (3 - 2 * t)
        }

        var glyph = [UInt8](repeating: 0, count: n)
        var flow = [Float](repeating: 0, count: n)
        let cw: Float = 5, ch: Float = 5 * cellAspect
        for y in 0..<gr {
            let yu = max(0, y - 1), yd = min(gr - 1, y + 1)
            let yN = Float(y) / Float(max(1, gr - 1))
            for x in 0..<gc {
                let k = y * gc + x
                let xl = max(0, x - 1), xr = min(gc - 1, x + 1)
                let gx = (Lb[y * gc + xr] - Lb[y * gc + xl]) / (2 * cw)
                let gy = (Lb[yd * gc + x] - Lb[yu * gc + x]) / (2 * ch)
                let m = (gx * gx + gy * gy).squareRoot() * 60
                let sgx = (Ls[y * gc + xr] - Ls[y * gc + xl]) / (2 * cw)
                let sgy = (Ls[yd * gc + x] - Ls[yu * gc + x]) / (2 * ch)
                let sm = (sgx * sgx + sgy * sgy).squareRoot() * 60
                let flat = max(0, 1 - m / 1.2)
                let s = sal[k]
                let background = 1 - smoothstep(0.25, 0.6, s)
                flow[k] = flat * background * (0.35 + 0.65 * smoothstep(0.3, 0.7, yN))

                let l = L[k]
                if l < 0.015 {
                    glyph[k] = AsciiGlyphs.space
                } else if l < 0.05 {
                    glyph[k] = (x + y) % 2 == 1 ? AsciiGlyphs.dot : AsciiGlyphs.space
                } else if l > 0.8 {
                    glyph[k] = AsciiGlyphs.bright[(x * 7 + y * 13) % AsciiGlyphs.bright.count]
                } else if m > 0.35 {
                    glyph[k] = stroke(gx, gy)
                } else if sm > 0.08 {
                    glyph[k] = stroke(sgx, sgy)
                } else {
                    // Flat area: shade with the brightness ramp (lightly dithered so steps don't band).
                    let r = AsciiGlyphs.ramp
                    let dither = Float((x * 3 + y * 5) % 4) / 4 - 0.375
                    let pos = (l.squareRoot() - 0.22) / 0.68 * Float(r.count) + dither
                    glyph[k] = r[max(0, min(r.count - 1, Int(pos)))]
                }
            }
        }

        // Corners: where neighbouring strokes meet at an angle, draw < > ^ v.
        var cornered = glyph
        if gr > 2 && gc > 2 {
            for y in 1..<(gr - 1) {
                for x in 1..<(gc - 1) {
                    let k = y * gc + x
                    guard AsciiGlyphs.strokes.contains(glyph[k]) else { continue }
                    let up = glyph[k - gc], dn = glyph[k + gc], lf = glyph[k - 1], rt = glyph[k + 1]
                    if up == AsciiGlyphs.slash && dn == AsciiGlyphs.backslash { cornered[k] = AsciiGlyphs.less }
                    else if up == AsciiGlyphs.backslash && dn == AsciiGlyphs.slash { cornered[k] = AsciiGlyphs.greater }
                    else if lf == AsciiGlyphs.slash && rt == AsciiGlyphs.backslash { cornered[k] = AsciiGlyphs.caret }
                    else if lf == AsciiGlyphs.backslash && rt == AsciiGlyphs.slash { cornered[k] = AsciiGlyphs.vee }
                }
            }
        }
        glyph = cornered

        // Brighten while keeping each colour's hue, so dark covers still read on a black screen.
        for k in 0..<n {
            let mx = max(R[k], G[k], B[k], 1)
            let target = 255 * (0.42 + 0.58 * L[k].squareRoot())
            let sc = min(4, target / mx)
            R[k] *= sc; G[k] *= sc; B[k] *= sc
        }

        var rng = FastRandom(seed: UInt64(truncatingIfNeeded: n &* 2654435761 &+ lx &* 97 &+ ly))
        let phases = (0..<gr).map { _ in rng.unit() * 6.283 }
        return AsciiCover(gc: gc, gr: gr, r: R, g: G, b: B, lum: L, glyph: glyph, flow: flow,
                          lightX: Float(lx), lightY: Float(ly), rowPhase: phases)
    }

    /// 3×3 box blur, repeated.
    private static func blur(_ src: [Float], _ gc: Int, _ gr: Int, passes: Int) -> [Float] {
        var a = src
        var b = [Float](repeating: 0, count: src.count)
        for _ in 0..<passes {
            for y in 0..<gr {
                let y0 = max(0, y - 1), y1 = min(gr - 1, y + 1)
                for x in 0..<gc {
                    let x0 = max(0, x - 1), x1 = min(gc - 1, x + 1)
                    var s: Float = 0
                    var c: Float = 0
                    for yy in y0...y1 {
                        for xx in x0...x1 { s += a[yy * gc + xx]; c += 1 }
                    }
                    b[y * gc + x] = s / c
                }
            }
            swap(&a, &b)
        }
        return a
    }

    /// Where the eye goes (the subject), 0…1 per cell. Runs fully on-device with Apple Vision.
    private static func saliency(_ image: CGImage, gc: Int, gr: Int) -> [Float] {
        var out = [Float](repeating: 0.2, count: gc * gr)
        let request = VNGenerateAttentionBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([request]) } catch { return out }
        guard let obs = request.results?.first as? VNSaliencyImageObservation else { return out }
        let pb = obs.pixelBuffer
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_OneComponent32Float else { return out }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return out }
        let pw = CVPixelBufferGetWidth(pb), ph = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        guard pw > 0, ph > 0 else { return out }
        var heat = [Float](repeating: 0, count: pw * ph)
        var mx: Float = 0.0001
        for y in 0..<ph {
            let row = base.advanced(by: y * bpr).assumingMemoryBound(to: Float.self)
            for x in 0..<pw {
                let v = row[x]
                heat[y * pw + x] = v
                if v > mx { mx = v }
            }
        }
        for y in 0..<gr {
            let sy = min(ph - 1, y * ph / gr)
            for x in 0..<gc {
                let sx = min(pw - 1, x * pw / gc)
                out[y * gc + x] = heat[sy * pw + sx] / mx
            }
        }
        return out
    }
}

// MARK: - Engine (per-frame glyphs + colours)

final class AsciiEngine {
    static let shared = AsciiEngine()

    struct HUD: Equatable {
        var bpm = 0
        var bar = 1
        var beat = 1
    }
    private(set) var hud = HUD()

    // Covers
    private var cur: AsciiCover?
    private var pending: AsciiCover?
    private var artID: ObjectIdentifier?
    private var generation = 0
    private let queue = DispatchQueue(label: "orbit.ascii.analysis", qos: .userInitiated)

    // Transition: 0…0.75 s old cover scrambles out, 0.75…1.9 s new cover decodes in.
    private static let scrambleEnd: Double = 0.75
    private static let decodeEnd: Double = 1.9
    private var trStart: Double = -1
    private var awaitingSwap = false
    private var p1: [Float] = []
    private var p2: [Float] = []

    // Grid
    private var gridCols = 0
    private var gridRows = 0

    // Time and beats
    private var rng = FastRandom(seed: UInt64(Date().timeIntervalSince1970 * 1000))
    private var lastT: Double = 0
    private var animT: Double = 0
    private var speed: Double = 1
    private(set) var bassNow: Float = 0
    private var beatsSeen = 0
    private var beatTimes: [Double] = []
    private(set) var period: Double = 0.55
    private var beatIndex = 0

    /// Clock, audio and beats. Safe to call from several renderers in the same frame.
    /// The music-video visualizer calls this too, so tempo and the HUD work there.
    func tick(t: Double) {
        guard t - lastT > 0.004 else { return }
        let playing = Player.shared.isPlaying
        let dt = lastT == 0 ? 0 : min(0.1, t - lastT)
        lastT = t
        speed += ((playing ? 1 : 0.18) - speed) * min(1, dt * 3)
        animT += dt * speed
        let bands = AudioEngine.shared.bands(time: t, playing: playing)
        bassNow = AudioEngine.bass(bands)
        BeatDetector.shared.update(bass: bassNow, t: t)
        trackBeats(t: t, playing: playing)
    }

    /// Fills `out` (RGBA, glyph index in A) for a `(cols+1) × (rows+1)` grid.
    /// Returns the sub-cell camera offset (0…1) for smooth panning in the shader.
    func fill(_ out: inout [UInt8], cols: Int, rows: Int, t: Double) -> SIMD2<Float> {
        let player = Player.shared
        let playing = player.isPlaying
        let w = cols + 1, h = rows + 1
        if out.count != w * h * 4 { out = [UInt8](repeating: 0, count: w * h * 4) }

        tick(t: t)

        // Screen size changed → re-analyse at the new size.
        if cols != gridCols || rows != gridRows {
            gridCols = cols; gridRows = rows
            cur = nil; pending = nil; artID = nil
            makeNoise(cols: w, rows: h)
        }

        // New cover → scramble out the old one while the new one is analysed.
        let art = player.artwork
        if let art = art, ObjectIdentifier(art) != artID {
            artID = ObjectIdentifier(art)
            generation += 1
            let gen = generation
            if let cg = art.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                makeNoise(cols: w, rows: h)
                trStart = cur == nil ? t - AsciiEngine.scrambleEnd : t
                awaitingSwap = true
                pending = nil
                beatIndex = 0
                beatTimes.removeAll()
                hud = HUD()
                queue.async { [weak self] in
                    let cover = AsciiCover.analyze(cg, cols: cols, rows: rows)
                    DispatchQueue.main.async {
                        guard let self = self, gen == self.generation else { return }
                        self.pending = cover
                    }
                }
            }
        }

        // Transition clock.
        var e: Double = 99
        if trStart >= 0 {
            e = t - trStart
            if e >= AsciiEngine.scrambleEnd && awaitingSwap {
                if let p = pending {
                    cur = p
                    pending = nil
                    awaitingSwap = false
                }
                trStart = t - AsciiEngine.scrambleEnd     // hold fully scrambled until the new cover is ready
                e = AsciiEngine.scrambleEnd
            }
            if e > AsciiEngine.decodeEnd { trStart = -1; e = 99 }
        }
        let scrambling = e < AsciiEngine.scrambleEnd
        let decoding = !scrambling && e < AsciiEngine.decodeEnd
        let ef = Float(e)

        guard let c = cur else {
            fillNoise(&out, w: w, h: h, waiting: artID != nil)
            return .zero
        }

        // Slow camera drift over the parts of the cover that don't fit on screen.
        let rangeX = Float(max(0, c.gc - cols))
        let rangeY = Float(max(0, c.gr - rows))
        let panX = rangeX * Float(0.5 + 0.5 * sin(animT * 2 * .pi / 97))
        let panY = rangeY * Float(0.5 + 0.5 * sin(animT * 2 * .pi / 71 + 1))
        let ix = Int(panX), iy = Int(panY)
        let frac = SIMD2<Float>(panX - Float(ix), panY - Float(iy))

        // Beat-driven values.
        let bd = BeatDetector.shared
        let since = bd.sinceBeat(t)
        let kick: Float = 0            // beat brightness pulse removed (by request)
        let ph = Float(min(1, since / period))
        let ringOn: Float = 0          // beat light ring removed (by request)
        let ringGain = min(1.2, 0.6 + bd.lastStrength)
        let maxR = (Float(c.gc * c.gc) + Float(c.gr * c.gr) * 3.24).squareRoot()
        let ringR = ph * maxR * 0.9
        let bassMix = playing ? min(1, 0.5 * kick + 0.7 * bassNow) : 0.1
        let wigAmp = 1.2 + 2.2 * bassMix
        let aT = Float(animT)
        let shimmer: Float = playing ? 0.004 : 0.0015

        out.withUnsafeMutableBufferPointer { o in
            for y in 0..<h {
                let cy = min(c.gr - 1, y + iy)
                let wig = sinf(aT * 1.7 + Float(cy) * 0.5 + c.rowPhase[cy]) * wigAmp
                for x in 0..<w {
                    let cx = min(c.gc - 1, x + ix)
                    let k = cy * c.gc + cx
                    let fw = c.flow[k]
                    var sx = cx
                    if fw > 0.02 {
                        sx = min(c.gc - 1, max(0, cx + Int((wig * fw).rounded())))
                    }
                    let s = cy * c.gc + sx
                    var ch = c.glyph[s]

                    let dx = Float(cx) - c.lightX
                    let dy = (Float(cy) - c.lightY) * AsciiCover.cellAspect
                    let dd = (dx * dx + dy * dy).squareRoot()
                    var ring: Float = 0
                    if ringOn > 0 {
                        let q = (dd - ringR) / 3.2
                        if abs(q) < 4 { ring = expf(-q * q) * (1 - ph) * ringGain }
                    }
                    var br: Float = 0.85 + 0.15 * kick + ring * 0.9
                    if fw > 0.02 { br *= 1 + 0.28 * fw * sinf(dd * 0.32 - aT * 3.2) }

                    let o4 = (y * w + x) * 4
                    if ch == AsciiGlyphs.space {
                        if ring > 0.35 && c.lum[s] > 0.02 {
                            ch = AsciiGlyphs.dot
                        } else {
                            o[o4] = 0; o[o4 + 1] = 0; o[o4 + 2] = 0; o[o4 + 3] = 0
                            continue
                        }
                    }
                    if ring > 0.5 && c.lum[s] < 0.8 && ch != AsciiGlyphs.dot { ch = AsciiGlyphs.equals }
                    if rng.unit() < shimmer { ch = rng.pick(AsciiGlyphs.scramble) }

                    let pi = y * w + x
                    if scrambling && pi < p1.count {
                        if ef > p1[pi] {
                            ch = rng.pick(AsciiGlyphs.scramble)
                            br *= max(0.15, 1 - (ef - p1[pi]) * 2.2)
                        }
                    } else if decoding && pi < p2.count && ef < p2[pi] {
                        ch = rng.pick(AsciiGlyphs.scramble)
                        br *= 0.35 + 0.65 * max(0, 1 - (p2[pi] - ef) * 2)
                    }

                    o[o4] = UInt8(min(255, c.r[s] * br))
                    o[o4 + 1] = UInt8(min(255, c.g[s] * br))
                    o[o4 + 2] = UInt8(min(255, c.b[s] * br))
                    o[o4 + 3] = ch
                }
            }
        }
        return frac
    }

    /// Random reveal times: left-to-right sweep with jitter, like the mockup.
    private func makeNoise(cols w: Int, rows h: Int) {
        let n = w * h
        p1 = [Float](repeating: 0, count: n)
        p2 = [Float](repeating: 0, count: n)
        for k in 0..<n {
            let fx = Float(k % w) / Float(max(1, w))
            p1[k] = rng.unit() * 0.3 + fx * 0.35
            p2[k] = 0.8 + rng.unit() * 0.5 + fx * 0.45
        }
    }

    /// Nothing to show yet: a faint field of drifting characters.
    private func fillNoise(_ out: inout [UInt8], w: Int, h: Int, waiting: Bool) {
        let density: Float = waiting ? 0.22 : 0.025
        out.withUnsafeMutableBufferPointer { o in
            for k in 0..<(w * h) {
                let o4 = k * 4
                if rng.unit() < density {
                    let v = UInt8(40 + rng.unit() * 50)
                    o[o4] = v; o[o4 + 1] = v; o[o4 + 2] = v
                    o[o4 + 3] = rng.pick(AsciiGlyphs.scramble)
                } else {
                    o[o4] = 0; o[o4 + 1] = 0; o[o4 + 2] = 0; o[o4 + 3] = 0
                }
            }
        }
    }

    /// Counts beats for the HUD and estimates the tempo from the gaps between them.
    private func trackBeats(t: Double, playing: Bool) {
        let count = BeatDetector.shared.count
        guard count != beatsSeen else { return }
        beatsSeen = count
        guard playing else { return }
        beatTimes.append(t)
        if beatTimes.count > 24 { beatTimes.removeFirst(beatTimes.count - 24) }
        beatIndex += 1

        var gaps: [Double] = []
        if beatTimes.count > 1 {
            for i in 1..<beatTimes.count {
                var d = beatTimes[i] - beatTimes[i - 1]
                guard d > 0.25 && d < 1.6 else { continue }
                while d < 0.4 { d *= 2 }       // fold into 75…150 bpm
                while d > 0.8 { d /= 2 }
                gaps.append(d)
            }
        }
        var bpm = 0
        if gaps.count >= 4 {
            gaps.sort()
            period = gaps[gaps.count / 2]
            bpm = Int((60 / period).rounded())
        }
        let nIdx = beatIndex - 1
        hud = HUD(bpm: bpm, bar: nIdx / 4 + 1, beat: nIdx % 4 + 1)
    }
}

// MARK: - Metal renderer

private struct AsciiUniforms {
    var cell: SIMD2<Float>
    var pan: SIMD2<Float>
}

final class AsciiRenderer: NSObject, MTKViewDelegate {
    /// About this many characters across the screen — fine enough to read as the cover.
    /// Character width in points. 6.7 pt is what looked right on the MacBook (≈220 columns);
    /// bigger screens get *more* characters instead of bigger ones, so they keep the same detail.
    static let cellPoints: Double = 6.7
    /// Upper limit so very large screens stay smooth.
    static let maxColumns: Double = 420

    /// Cell width in pixels for a drawable `W` pixels wide on a screen with this backing scale.
    static func cellPixels(drawableWidth W: Int, scale: CGFloat) -> Int {
        let byDensity = Int((cellPoints * Double(scale)).rounded())
        let byCap = Int((Double(W) / maxColumns).rounded(.up))
        return max(6, byDensity, byCap)
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var atlas: MTLTexture?
    private var atlasW = 0, atlasH = 0
    private var dataTextures: [MTLTexture] = []
    private var frameIndex = 0
    private var buffer: [UInt8] = []
    private var cols = 0, rows = 0

    init?(view: MTKView) {
        guard let dev = view.device ?? MTLCreateSystemDefaultDevice(),
              let q = dev.makeCommandQueue() else { return nil }
        do {
            let lib = try dev.makeLibrary(source: AsciiRenderer.shaderSource, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = lib.makeFunction(name: "ascii_vertex")
            desc.fragmentFunction = lib.makeFunction(name: "ascii_fragment")
            desc.colorAttachments[0].pixelFormat = view.colorPixelFormat
            pipeline = try dev.makeRenderPipelineState(descriptor: desc)
        } catch {
            NSLog("Orbit ASCII: Metal setup failed: \(error)")
            return nil
        }
        device = dev
        queue = q
        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        // Don't spend anything while the window is hidden or covered.
        if let win = view.window, !win.occlusionState.contains(.visible) { return }
        let W = Int(view.drawableSize.width), H = Int(view.drawableSize.height)
        guard W > 16, H > 16 else { return }

        let cw = AsciiRenderer.cellPixels(drawableWidth: W, scale: view.window?.backingScaleFactor ?? 2)
        let chh = Int((Double(cw) * Double(AsciiCover.cellAspect)).rounded())
        if atlas == nil || atlasW != cw || atlasH != chh {
            atlas = makeAtlas(cellW: cw, cellH: chh)
            atlasW = cw; atlasH = chh
        }
        let c = (W + cw - 1) / cw, r = (H + chh - 1) / chh
        if c != cols || r != rows || dataTextures.isEmpty {
            cols = c; rows = r
            dataTextures = (0..<2).compactMap { _ in makeDataTexture(width: c + 1, height: r + 1) }
        }

        let t = Date().timeIntervalSinceReferenceDate
        let pan = AsciiEngine.shared.fill(&buffer, cols: cols, rows: rows, t: t)

        guard dataTextures.count == 2, let atlas = atlas,
              buffer.count == (cols + 1) * (rows + 1) * 4,
              let rpd = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let cb = queue.makeCommandBuffer(),
              let enc = cb.makeRenderCommandEncoder(descriptor: rpd) else { return }

        frameIndex = (frameIndex + 1) % 2
        let data = dataTextures[frameIndex]
        let rowBytes = (cols + 1) * 4
        let w = cols + 1, h = rows + 1
        buffer.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                data.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: base, bytesPerRow: rowBytes)
            }
        }
        var u = AsciiUniforms(cell: SIMD2<Float>(Float(cw), Float(chh)), pan: pan)
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentTexture(data, index: 0)
        enc.setFragmentTexture(atlas, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<AsciiUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cb.present(drawable)
        cb.commit()
    }

    private func makeDataTexture(width: Int, height: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        d.usage = .shaderRead
        return device.makeTexture(descriptor: d)
    }

    /// One row of glyph cells, drawn at exactly the on-screen cell size in pixels (crisp, no scaling).
    private func makeAtlas(cellW: Int, cellH: Int) -> MTLTexture? {
        let glyphs = AsciiGlyphs.chars
        let w = cellW * glyphs.count, h = cellH
        var px = [UInt8](repeating: 0, count: w * h)
        let size = min(CGFloat(cellW) / 0.62, CGFloat(cellH) * 0.78)
        let font = CTFontCreateWithName("Menlo-Regular" as CFString, size, nil)
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setShouldSmoothFonts(false)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ]
            for (i, s) in glyphs.enumerated() where i > 0 {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
                let lw = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                ctx.textPosition = CGPoint(x: CGFloat(i * cellW) + (CGFloat(cellW) - lw) / 2,
                                           y: (CGFloat(h) - (ascent + descent)) / 2 + descent)
                CTLineDraw(line, ctx)
            }
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
        d.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        px.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: base, bytesPerRow: w)
            }
        }
        return tex
    }

    /// Compiled at launch by macOS itself (no Xcode needed).
    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VOut { float4 pos [[position]]; };
    struct Uniforms { float2 cell; float2 pan; };

    vertex VOut ascii_vertex(uint vid [[vertex_id]]) {
        float2 p[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
        VOut o;
        o.pos = float4(p[vid], 0.0, 1.0);
        return o;
    }

    fragment float4 ascii_fragment(VOut in [[stage_in]],
                                   texture2d<float, access::read> data [[texture(0)]],
                                   texture2d<float, access::read> atlas [[texture(1)]],
                                   constant Uniforms& u [[buffer(0)]]) {
        float2 p = in.pos.xy + u.pan * u.cell;
        uint2 c = uint2(p / u.cell);
        if (c.x >= data.get_width() || c.y >= data.get_height()) { return float4(0.0, 0.0, 0.0, 1.0); }
        float4 d = data.read(c);
        uint g = uint(d.a * 255.0 + 0.5);
        if (g == 0) { return float4(0.0, 0.0, 0.0, 1.0); }
        uint2 l = uint2(fmod(p, u.cell));
        uint2 ap = uint2(g * uint(u.cell.x) + l.x, l.y);
        if (ap.x >= atlas.get_width() || ap.y >= atlas.get_height()) { return float4(0.0, 0.0, 0.0, 1.0); }
        float a = atlas.read(ap).r;
        return float4(d.rgb * a, 1.0);
    }
    """
}

// MARK: - SwiftUI

/// MTKView that re-matches the screen's pixel density whenever it moves between displays
/// (Retina MacBook ↔ non-Retina external monitor), so text is never drawn at the wrong
/// resolution and then stretched.
final class OrbitMetalView: MTKView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        matchBacking()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        matchBacking()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        matchBacking()
    }

    private func matchBacking() {
        guard let s = window?.backingScaleFactor, s > 0 else { return }
        layer?.contentsScale = s
        let want = CGSize(width: (bounds.width * s).rounded(), height: (bounds.height * s).rounded())
        if want.width > 0, want.height > 0, drawableSize != want { drawableSize = want }
    }
}

struct AsciiMetalView: NSViewRepresentable {
    final class Holder { var renderer: AsciiRenderer? }

    func makeCoordinator() -> Holder { Holder() }

    func makeNSView(context: Context) -> MTKView {
        let v = OrbitMetalView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        v.colorPixelFormat = .bgra8Unorm
        v.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        v.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        v.framebufferOnly = true
        v.preferredFramesPerSecond = 60
        v.enableSetNeedsDisplay = false
        v.isPaused = false
        v.layer?.isOpaque = true
        let r = AsciiRenderer(view: v)
        context.coordinator.renderer = r
        v.delegate = r
        return v
    }

    func updateNSView(_ nsView: MTKView, context: Context) {}
}

struct AsciiArtView: View {
    let size: CGSize
    let topInset: CGFloat

    var body: some View {
        ZStack {
            Color.black
            AsciiMetalView()
                .allowsHitTesting(false)
            AsciiHUD(size: size, topInset: topInset)
                .allowsHitTesting(false)
        }
        .frame(width: size.width, height: size.height)
    }
}

/// Small terminal-style corner labels: tempo / bar / beat, the song, and the artist.
struct AsciiHUD: View {
    @ObservedObject var player = Player.shared
    let size: CGSize
    let topInset: CGFloat

    var body: some View {
        let s = max(0.85, min(1.6, size.width / 1440))
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let h = AsciiEngine.shared.hud
            VStack(alignment: .leading) {
                HStack(alignment: .top) {
                    Text("\(h.bpm > 0 ? String(h.bpm) : "--") bpm    bar \(h.bar)    beat \(h.beat)")
                    Spacer()
                    Text((player.track?.name ?? "nothing playing").uppercased())
                        .lineLimit(1)
                }
                Spacer()
                if let tr = player.track {
                    Text(tr.album.isEmpty ? tr.artist : "\(tr.artist)    \(tr.album)")
                        .lineLimit(1)
                }
            }
            .font(.system(size: 12 * s, weight: .regular, design: .monospaced))
            .foregroundColor(.white.opacity(0.85))
            .shadow(color: .black, radius: 3)
            .padding(.horizontal, 22 * s)
            .padding(.top, topInset + 16 * s)
            .padding(.bottom, 18 * s)
        }
        .frame(width: size.width, height: size.height)
    }
}
