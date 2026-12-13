import SwiftUI
import AppKit
import QuartzCore
import CoreText

// MARK: - Geometry shared by the desktop deck, full screen and widget-placement logic

/// The record sits with its centre on a screen edge so exactly half of it is visible.
struct DeckGeometry {
    let size: CGSize
    let left: Bool
    let R: CGFloat
    let center: CGPoint

    init(size: CGSize, settings: Settings = Settings.shared) {
        self.size = size
        left = settings.vinylEdge == 0
        R = min(size.height * 0.58, size.width * 0.42) * CGFloat(settings.vinylScale)
        center = CGPoint(x: left ? 0 : size.width,
                         y: size.height * (0.5 + CGFloat(settings.vinylOffsetY)))
    }

    var sx: CGFloat { left ? 1 : -1 }
    var labelRadius: CGFloat { R * 0.34 }
    var pivot: CGPoint { CGPoint(x: center.x + sx * 1.08 * R, y: center.y - 0.62 * R) }
    var lyricsWidth: CGFloat { max(0, size.width - 1.32 * R - 150) }
    var lyricsCenterX: CGFloat {
        left ? 1.32 * R + 40 + lyricsWidth / 2 : size.width - 1.32 * R - 40 - lyricsWidth / 2
    }

    /// Area the tonearm (and its shadow) can ever occupy — the arm only redraws inside this box.
    var armBox: CGRect {
        let x0 = center.x + sx * 0.2 * R, x1 = center.x + sx * 1.42 * R
        return CGRect(x: min(x0, x1), y: center.y - 1.0 * R, width: abs(x1 - x0), height: 1.9 * R)
    }
}

// MARK: - Turntable physics (platter inertia + tonearm), shared by every record on screen

struct VinylSnapshot {
    var arm: Double       // 0 = on the rest, 1 = on the record
    var groove: Double    // 0 = outer groove, 1 = run-out
}

final class VinylMotion {
    static let shared = VinylMotion()
    static let rpm33: Double = 200          // 33⅓ rpm = 200°/s = 1.8 s per turn

    private(set) var omega: Double = 0      // current platter speed, °/s
    private var arm: Double = 0
    private var groove: Double = 0
    private var timer: Timer?
    private var last: CFTimeInterval = 0
    private var users = 0
    private var lastTrackID = ""
    private var lastPos: Double = 0
    private var liftUntil: CFTimeInterval = 0

    var snapshot: VinylSnapshot { VinylSnapshot(arm: arm, groove: groove) }

    func retain() {
        users += 1
        guard timer == nil else { return }
        last = CACurrentMediaTime()
        groove = Player.shared.progress
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func release() {
        users = max(0, users - 1)
        if users == 0 {
            timer?.invalidate()
            timer = nil
        }
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(0.1, max(0, now - last))
        last = now
        guard dt > 0 else { return }
        let player = Player.shared
        let playing = player.isPlaying
        let pos = player.position
        let id = player.track?.id ?? ""
        if id != lastTrackID {
            // New record: lift the arm while it's swapped.
            if !lastTrackID.isEmpty { liftUntil = now + 1.4 }
            lastTrackID = id
        } else if pos < lastPos - 2.5 {
            // Skipped back: the record whirls backwards for a moment, like a DJ rewind.
            omega = -320
        }
        lastPos = pos

        // Motor spins up in under a second; on pause the platter coasts down on friction.
        let target = playing ? VinylMotion.rpm33 : 0
        let k = playing ? 2.6 : 0.85
        omega += (target - omega) * (1 - exp(-k * dt))
        if !playing && omega < 0.4 { omega = 0 }
        if playing && abs(omega - target) < 0.05 { omega = target }

        // The arm cues down once the platter is near speed, and lifts back to its rest on pause.
        let armTarget: Double = (playing && omega > VinylMotion.rpm33 * 0.55 && now > liftUntil) ? 1 : 0
        arm += (armTarget - arm) * (1 - exp(-2.2 * dt))
        // The stylus tracks inward through the song; on a new track it glides back out.
        groove += (min(1, max(0, player.progress)) - groove) * (1 - exp(-2.5 * dt))
    }
}

// MARK: - Record artwork: rendered once per song, then spun by Core Animation on the GPU

struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

enum VinylColor: Int, CaseIterable, Identifiable {
    case amber = 0, black = 1, album = 2, picture = 3
    var id: Int { rawValue }
    var name: String {
        switch self {
        case .amber: return "Amber gold"
        case .black: return "Classic black"
        case .album: return "Album colour"
        case .picture: return "Picture disc"
        }
    }
}

enum VinylArt {
    /// All rendering happens here, off the main thread. The disc cache is only touched on this queue.
    static let queue = DispatchQueue(label: "orbit.vinyl.render", qos: .userInitiated)
    private static var discCache: [String: CGImage] = [:]
    private static var discOrder: [String] = []

    static func colors(_ tint: Int, _ accent: NSColor) -> [CGColor] {
        switch tint {
        case VinylColor.picture.rawValue:
            // Mostly see-through so the album art printed underneath shows, with darker edges.
            return [CGColor(gray: 0, alpha: 0.18), CGColor(gray: 0, alpha: 0.12), CGColor(gray: 0, alpha: 0.38)]
        case VinylColor.black.rawValue:
            return [CGColor(red: 0.02, green: 0.02, blue: 0.025, alpha: 1),
                    CGColor(red: 0.055, green: 0.055, blue: 0.065, alpha: 1),
                    CGColor(red: 0.1, green: 0.1, blue: 0.11, alpha: 1)]
        case VinylColor.album.rawValue:
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            (accent.usingColorSpace(.sRGB) ?? accent).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            return [NSColor(hue: h, saturation: s, brightness: 0.26, alpha: 0.96).cgColor,
                    NSColor(hue: h, saturation: s * 0.95, brightness: 0.6, alpha: 0.93).cgColor,
                    NSColor(hue: h, saturation: s * 0.85, brightness: 0.86, alpha: 0.95).cgColor]
        default: // translucent amber, like the reference photo
            return [CGColor(red: 0.34, green: 0.15, blue: 0.01, alpha: 0.96),
                    CGColor(red: 0.76, green: 0.43, blue: 0.07, alpha: 0.92),
                    CGColor(red: 0.96, green: 0.63, blue: 0.18, alpha: 0.95)]
        }
    }

    private static func makeContext(_ px: Int) -> CGContext? {
        CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// Grooved record body without a label (cached).
    private static func disc(px: Int, key: String, colors cols: [CGColor]) -> CGImage? {
        if let hit = discCache[key] { return hit }
        guard let ctx = makeContext(px) else { return nil }
        let S = CGFloat(px)
        let R = S / 2
        let c = CGPoint(x: R, y: R)
        var g = SplitMix64(seed: 0x0B17_33A5)
        func ring(_ r: CGFloat) -> CGRect { CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2) }

        ctx.saveGState()
        ctx.addEllipse(in: ring(R))
        ctx.clip()
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: cols as CFArray, locations: [0, 0.62, 1]) {
            ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: R, options: [])
        }

        // Fine grooves
        let step = max(1.1, S / 1100)
        ctx.setLineWidth(step * 0.6)
        var r = R * 0.36
        while r < R * 0.965 {
            let a = CGFloat.random(in: 0.02...0.075, using: &g)
            if Bool.random(using: &g) {
                ctx.setStrokeColor(CGColor(gray: 1, alpha: a))
            } else {
                ctx.setStrokeColor(CGColor(gray: 0, alpha: a * 1.5))
            }
            ctx.strokeEllipse(in: ring(r))
            r += step
        }

        // Smooth, glossy gaps between tracks
        let gaps: [CGFloat] = [0.47, 0.56, 0.66, 0.75, 0.85]
        for f in gaps {
            ctx.setLineWidth(step * 3.5)
            ctx.setStrokeColor(cols[1].copy(alpha: 0.85) ?? cols[1])
            ctx.strokeEllipse(in: ring(R * f))
            ctx.setLineWidth(step * 0.8)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.14))
            ctx.strokeEllipse(in: ring(R * f - step))
        }

        // Lead-in band near the edge
        ctx.setLineWidth(R * 0.02)
        ctx.setStrokeColor(cols[2].copy(alpha: 0.5) ?? cols[2])
        ctx.strokeEllipse(in: ring(R * 0.977))

        // Pressing irregularities: faint arcs that make the spin visible, like the blur in a photo
        for _ in 0..<110 {
            let rr = R * CGFloat.random(in: 0.37...0.96, using: &g)
            let a0 = CGFloat.random(in: 0...(2 * CGFloat.pi), using: &g)
            let span = CGFloat.random(in: 0.08...0.9, using: &g)
            ctx.setLineWidth(step * CGFloat.random(in: 0.8...4.5, using: &g))
            let white = Bool.random(using: &g)
            ctx.setStrokeColor(CGColor(gray: white ? 1 : 0, alpha: CGFloat.random(in: 0.03...0.12, using: &g)))
            ctx.addArc(center: c, radius: rr, startAngle: a0, endAngle: a0 + span, clockwise: false)
            ctx.strokePath()
        }

        // Run-out area around the label
        ctx.setLineWidth(step)
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.25))
        ctx.strokeEllipse(in: ring(R * 0.355))
        ctx.restoreGState()

        // Polished rim
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.38))
        ctx.setLineWidth(max(1, S * 0.0025))
        ctx.strokeEllipse(in: ring(R - S * 0.0025))

        guard let img = ctx.makeImage() else { return nil }
        discCache[key] = img
        discOrder.append(key)
        if discOrder.count > 3 { discCache.removeValue(forKey: discOrder.removeFirst()) }
        return img
    }

    /// The full record: body + album-art label with the song printed on it. Call on `queue`.
    static func record(px: Int, discKey: String, colors: [CGColor], art: CGImage?,
                       title: String, artist: String, picture: Bool = false) -> CGImage? {
        guard let base = disc(px: px, key: discKey, colors: colors), let ctx = makeContext(px) else { return nil }
        let S = CGFloat(px)
        let R = S / 2
        let c = CGPoint(x: R, y: R)
        let lr = R * 0.34
        func ring(_ r: CGFloat) -> CGRect { CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2) }

        // Picture disc: the album art printed across the whole record, grooves on top.
        if picture, let art = art {
            ctx.saveGState()
            ctx.addEllipse(in: ring(R))
            ctx.clip()
            let aw = CGFloat(art.width), ah = CGFloat(art.height)
            let scale = max(S / aw, S / ah)
            ctx.interpolationQuality = .high
            ctx.draw(art, in: CGRect(x: c.x - aw * scale / 2, y: c.y - ah * scale / 2, width: aw * scale, height: ah * scale))
            ctx.restoreGState()
        }
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: S, height: S))

        ctx.saveGState()
        ctx.addEllipse(in: ring(lr))
        ctx.clip()
        if let art = art {
            let aw = CGFloat(art.width), ah = CGFloat(art.height)
            let scale = max(2 * lr / aw, 2 * lr / ah)
            ctx.interpolationQuality = .high
            ctx.draw(art, in: CGRect(x: c.x - aw * scale / 2, y: c.y - ah * scale / 2, width: aw * scale, height: ah * scale))
        } else {
            ctx.setFillColor(CGColor(red: 0.95, green: 0.9, blue: 0.82, alpha: 1))
            ctx.fill(ring(lr))
        }
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.28))
        ctx.setLineWidth(lr * 0.05)
        ctx.strokeEllipse(in: ring(lr))
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.3))
        ctx.setLineWidth(max(1, S * 0.0012))
        ctx.strokeEllipse(in: ring(lr * 0.86))

        ctx.setShadow(offset: .zero, blur: lr * 0.035, color: CGColor(gray: 0, alpha: 0.85))
        // Title printed in a curve around the top of the label, artist straight underneath the hole.
        drawArc(ctx, title.uppercased(), center: c, radius: lr * 0.74, size: lr * 0.11, alpha: 1)
        drawText(ctx, artist.uppercased(), size: lr * 0.08, weight: .semibold,
                 centerX: c.x, baselineY: c.y - lr * 0.62, maxWidth: lr * 1.0, alpha: 0.85)
        ctx.restoreGState()

        // Centre hole
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.85))
        ctx.fillEllipse(in: ring(R * 0.03))
        return ctx.makeImage()
    }

    /// Letters laid along the top arc of a circle, reading left to right.
    private static func drawArc(_ ctx: CGContext, _ s: String, center c: CGPoint, radius r: CGFloat,
                                size: CGFloat, alpha: CGFloat) {
        guard !s.isEmpty, r > 0 else { return }
        var fontSize = size
        var glyphs: [(CTLine, CGFloat)] = []
        var total: CGFloat = 0
        repeat {
            let font = NSFont.systemFont(ofSize: fontSize, weight: .heavy)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: alpha),
                NSAttributedString.Key(kCTKernAttributeName as String): fontSize * 0.08,
            ]
            glyphs = s.map { ch -> (CTLine, CGFloat) in
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(ch), attributes: attrs))
                return (line, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
            }
            total = glyphs.reduce(0) { $0 + $1.1 }
            fontSize *= 0.9
        } while total / r > CGFloat.pi * 0.85 && fontSize > size * 0.4
        let start = CGFloat.pi / 2 + total / r / 2
        var acc: CGFloat = 0
        for (line, w) in glyphs {
            let theta = start - (acc + w / 2) / r
            ctx.saveGState()
            ctx.translateBy(x: c.x + cos(theta) * r, y: c.y + sin(theta) * r)
            ctx.rotate(by: theta - CGFloat.pi / 2)
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: -w / 2, y: 0)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
            acc += w
        }
    }

    private static func drawText(_ ctx: CGContext, _ s: String, size: CGFloat, weight: NSFont.Weight,
                                 centerX: CGFloat, baselineY: CGFloat, maxWidth: CGFloat, alpha: CGFloat) {
        guard !s.isEmpty else { return }
        var fontSize = size
        var line: CTLine
        var width: CGFloat
        repeat {
            let font = NSFont.systemFont(ofSize: fontSize, weight: weight)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: alpha),
            ]
            line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
            width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            fontSize *= 0.9
        } while width > maxWidth && fontSize > size * 0.45
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: centerX - width / 2, y: baselineY)
        CTLineDraw(line, ctx)
    }
}

// MARK: - The spinning record (Core Animation: smooth even if the app is busy)

final class RecordNSView: NSView {
    static let eccentric: CGFloat = 0.0009       // records are never perfectly centred

    private let record = CALayer()
    /// Holds the record so it can slide out/in on a track change (the record itself is busy spinning).
    private let slider = CALayer()
    private var hasContent = false
    /// How far (in points) the record slides off-screen when the song changes.
    var slideDX: CGFloat = 0
    private var speedTimer: Timer?
    private var currentSpeed: Float = 0
    private var registered = false
    private var contentKey = ""
    var diameter: CGFloat = 100 {
        didSet { if diameter != oldValue { needsLayout = true } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        record.contentsGravity = .resizeAspect
        record.anchorPoint = CGPoint(x: 0.5 + RecordNSView.eccentric, y: 0.5)
        record.speed = 0
        slider.addSublayer(record)
        layer?.addSublayer(slider)
        addSpin()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func addSpin() {
        guard record.animation(forKey: "spin") == nil else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = -2 * Double.pi                 // clockwise, like a real platter
        spin.duration = 360.0 / VinylMotion.rpm33     // 1.8 s per turn at 33⅓ rpm
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        record.add(spin, forKey: "spin")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        slider.frame = bounds
        record.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        record.position = CGPoint(x: bounds.midX + RecordNSView.eccentric * diameter, y: bounds.midY)
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let w = window {
            record.contentsScale = w.backingScaleFactor
            addSpin()
            if !registered {
                registered = true
                VinylMotion.shared.retain()
            }
            if speedTimer == nil {
                let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.updateSpeed() }
                RunLoop.main.add(t, forMode: .common)
                speedTimer = t
            }
        } else {
            speedTimer?.invalidate()
            speedTimer = nil
            if registered {
                registered = false
                VinylMotion.shared.release()
            }
        }
    }

    /// Changes the rotation rate without any jump in angle (spin-up / coast-down).
    private func updateSpeed() {
        let target = Float(VinylMotion.shared.omega / VinylMotion.rpm33)
        if abs(target - currentSpeed) < 0.002 && !(target == 0 && currentSpeed != 0) { return }
        let now = CACurrentMediaTime()
        let local = record.convertTime(now, from: nil)
        record.timeOffset = local
        record.beginTime = now
        record.speed = target
        currentSpeed = target
    }

    func setContent(key: String, make: @escaping () -> CGImage?) {
        guard key != contentKey else { return }
        contentKey = key
        VinylArt.queue.async { [weak self] in
            let img = make()
            DispatchQueue.main.async {
                guard let self = self, self.contentKey == key, let img = img else { return }
                self.show(img)
            }
        }
    }
}

extension RecordNSView {
    /// New song: slide the old record off the edge, swap it, slide the new one back in.
    fileprivate func show(_ img: CGImage) {
        guard hasContent, slideDX != 0 else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            record.contents = img
            CATransaction.commit()
            hasContent = true
            return
        }
        let distance = slideDX
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self = self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.record.contents = img
            self.slider.removeAnimation(forKey: "slideOut")
            let back = CABasicAnimation(keyPath: "transform.translation.x")
            back.fromValue = distance
            back.toValue = 0
            back.duration = 0.6
            back.timingFunction = CAMediaTimingFunction(name: .easeOut)
            self.slider.add(back, forKey: "slideIn")
            CATransaction.commit()
        }
        let out = CABasicAnimation(keyPath: "transform.translation.x")
        out.fromValue = 0
        out.toValue = distance
        out.duration = 0.45
        out.timingFunction = CAMediaTimingFunction(name: .easeIn)
        out.fillMode = .forwards
        out.isRemovedOnCompletion = false
        slider.add(out, forKey: "slideOut")
        CATransaction.commit()
    }
}

struct SpinningRecord: NSViewRepresentable {
    let diameter: CGFloat
    let key: String
    var slideDX: CGFloat = 0
    let make: () -> CGImage?

    func makeNSView(context: Context) -> RecordNSView { RecordNSView(frame: .zero) }

    func updateNSView(_ view: RecordNSView, context: Context) {
        view.diameter = diameter
        view.slideDX = slideDX
        view.setContent(key: key, make: make)
    }
}

// MARK: - Static (non-rotating) layers: light, spindle, tonearm

enum VinylDraw {
    static func rect(_ c: CGPoint, _ r: CGFloat) -> CGRect {
        CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
    }

    /// Reflections stay put while the record turns underneath them — that's what sells the spin.
    static func sheen(_ gc: GraphicsContext, geo: DeckGeometry) {
        var g = gc
        let c = geo.center, R = geo.R
        g.clip(to: Path(ellipseIn: rect(c, R * 0.985)))
        g.blendMode = .screen

        var ring = Path()
        ring.addEllipse(in: rect(c, R * 0.985))
        ring.addEllipse(in: rect(c, geo.labelRadius * 1.02))
        let stops: [Gradient.Stop] = [
            .init(color: .white.opacity(0), location: 0),
            .init(color: .white.opacity(0.34), location: 0.07),
            .init(color: .white.opacity(0), location: 0.15),
            .init(color: .white.opacity(0), location: 0.47),
            .init(color: .white.opacity(0.2), location: 0.55),
            .init(color: .white.opacity(0), location: 0.63),
            .init(color: .white.opacity(0), location: 1),
        ]
        let conic = GraphicsContext.Shading.conicGradient(Gradient(stops: stops), center: c,
                                                          angle: .degrees(geo.left ? -40 : 220))
        g.fill(ring, with: conic, style: FillStyle(eoFill: true))

        // Warm lamp hotspot
        let hs = CGPoint(x: c.x + geo.sx * R * 0.5, y: c.y - R * 0.42)
        let hot = GraphicsContext.Shading.radialGradient(
            Gradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0)]),
            center: hs, startRadius: 0, endRadius: R * 0.55)
        g.fill(Path(ellipseIn: rect(hs, R * 0.55)), with: hot)
    }

    static func spindle(_ gc: GraphicsContext, geo: DeckGeometry) {
        let c = geo.center, r = geo.R * 0.024
        gc.fill(Path(ellipseIn: rect(c, r * 1.7)), with: .color(Color.black.opacity(0.35)))
        let metal = GraphicsContext.Shading.radialGradient(
            Gradient(colors: [Color(white: 0.97), Color(white: 0.55), Color(white: 0.22)]),
            center: CGPoint(x: c.x - r * 0.3, y: c.y - r * 0.3), startRadius: 0, endRadius: r * 1.2)
        gc.fill(Path(ellipseIn: rect(c, r)), with: metal)
    }

    /// Solves where the arm points so the stylus sits at `reach` from the record centre.
    private static func armDirection(geo: DeckGeometry, reach: CGFloat) -> CGPoint {
        let P = geo.pivot, c = geo.center, L = geo.R
        let dx = c.x - P.x, dy = c.y - P.y
        let d = (dx * dx + dy * dy).squareRoot()
        let alpha = atan2(dy, dx)
        let cosPsi = max(-1, min(1, (d * d + L * L - reach * reach) / (2 * d * L)))
        let u = alpha - geo.sx * acos(cosPsi)
        return CGPoint(x: cos(u), y: sin(u))
    }

    static func tonearm(_ gc: GraphicsContext, geo: DeckGeometry, arm: Double, groove: Double) {
        let R = geo.R, P = geo.pivot
        let restReach = R * 1.13
        let grooveReach = R * (0.955 - 0.5 * CGFloat(min(1, max(0, groove))))
        let reach = restReach + (grooveReach - restReach) * CGFloat(arm)
        let dir = armDirection(geo: geo, reach: reach)
        let stylus = CGPoint(x: P.x + dir.x * R, y: P.y + dir.y * R)
        let headLen = R * 0.17
        let joint = CGPoint(x: stylus.x - dir.x * headLen, y: stylus.y - dir.y * headLen)
        let lift = CGFloat(1 - arm)

        // Arm rest post
        let restDir = armDirection(geo: geo, reach: restReach)
        let post = CGPoint(x: P.x + restDir.x * R * 0.62, y: P.y + restDir.y * R * 0.62)
        gc.fill(Path(ellipseIn: rect(post, R * 0.03)), with: .color(Color(white: 0.08)))
        gc.fill(Path(ellipseIn: rect(post, R * 0.016)), with: .color(Color(white: 0.45)))

        // Shadow (falls further away while the arm is raised)
        gc.drawLayer { layer in
            layer.addFilter(.blur(radius: R * 0.01 + lift * R * 0.01))
            layer.opacity = 0.45
            layer.translateBy(x: geo.sx * R * (0.012 + 0.02 * lift), y: R * (0.035 + 0.045 * lift))
            drawArm(layer, P: P, joint: joint, dir: dir, R: R, sx: geo.sx, shadow: true)
        }
        drawArm(gc, P: P, joint: joint, dir: dir, R: R, sx: geo.sx, shadow: false)
    }

    private static func drawArm(_ gc: GraphicsContext, P: CGPoint, joint: CGPoint, dir: CGPoint,
                                R: CGFloat, sx: CGFloat, shadow: Bool) {
        let black = GraphicsContext.Shading.color(.black)

        // Plinth
        let plinth: GraphicsContext.Shading = shadow ? black : .radialGradient(
            Gradient(colors: [Color(white: 0.22), Color(white: 0.06)]), center: P, startRadius: 0, endRadius: R * 0.11)
        gc.fill(Path(ellipseIn: rect(P, R * 0.11)), with: plinth)
        if !shadow {
            gc.stroke(Path(ellipseIn: rect(P, R * 0.11)), with: .color(Color(white: 0.35)), lineWidth: R * 0.004)
            gc.stroke(Path(ellipseIn: rect(P, R * 0.075)), with: .color(Color.black.opacity(0.6)), lineWidth: R * 0.006)
        }

        // Counterweight behind the pivot
        let back = CGPoint(x: P.x - dir.x * R * 0.2, y: P.y - dir.y * R * 0.2)
        let cwStart = CGPoint(x: P.x - dir.x * R * 0.07, y: P.y - dir.y * R * 0.07)
        var cw = Path()
        cw.move(to: cwStart)
        cw.addLine(to: back)
        let normal = CGPoint(x: -dir.y, y: dir.x)
        let cwShade: GraphicsContext.Shading = shadow ? black : .linearGradient(
            Gradient(colors: [Color(white: 0.4), Color(white: 0.1)]),
            startPoint: CGPoint(x: back.x + normal.x * R * 0.04, y: back.y + normal.y * R * 0.04),
            endPoint: CGPoint(x: back.x - normal.x * R * 0.04, y: back.y - normal.y * R * 0.04))
        gc.stroke(cw, with: cwShade, style: StrokeStyle(lineWidth: R * 0.075, lineCap: .butt))

        // Tube
        let w = R * 0.022
        var tube = Path()
        tube.move(to: cwStart)
        tube.addLine(to: joint)
        gc.stroke(tube, with: shadow ? black : .color(Color(white: 0.72)), style: StrokeStyle(lineWidth: w, lineCap: .round))
        if !shadow {
            let off = CGPoint(x: normal.x * w * 0.22, y: normal.y * w * 0.22)
            var hi = Path()
            hi.move(to: CGPoint(x: P.x + off.x, y: P.y + off.y))
            hi.addLine(to: CGPoint(x: joint.x + off.x, y: joint.y + off.y))
            gc.stroke(hi, with: .color(Color.white.opacity(0.85)), style: StrokeStyle(lineWidth: w * 0.3, lineCap: .round))
            var lo = Path()
            lo.move(to: CGPoint(x: P.x - off.x, y: P.y - off.y))
            lo.addLine(to: CGPoint(x: joint.x - off.x, y: joint.y - off.y))
            gc.stroke(lo, with: .color(Color.black.opacity(0.35)), style: StrokeStyle(lineWidth: w * 0.3, lineCap: .round))
        }

        // Pivot cap
        let cap: GraphicsContext.Shading = shadow ? black : .radialGradient(
            Gradient(colors: [Color(white: 0.96), Color(white: 0.5)]),
            center: CGPoint(x: P.x - R * 0.012, y: P.y - R * 0.012), startRadius: 0, endRadius: R * 0.05)
        gc.fill(Path(ellipseIn: rect(P, R * 0.04)), with: cap)

        // Headshell + cartridge, angled like a real one
        let ang = atan2(dir.y, dir.x) - sx * 0.3
        let t = CGAffineTransform(translationX: joint.x, y: joint.y).rotated(by: ang)
        let body = Path(roundedRect: CGRect(x: -R * 0.01, y: -R * 0.032, width: R * 0.18, height: R * 0.064),
                        cornerRadius: R * 0.012).applying(t)
        gc.fill(body, with: shadow ? black : .color(Color(white: 0.09)))
        if !shadow {
            gc.stroke(body, with: .color(Color.white.opacity(0.14)), lineWidth: 1)
            let cart = Path(roundedRect: CGRect(x: R * 0.1, y: -R * 0.026, width: R * 0.075, height: R * 0.052),
                            cornerRadius: R * 0.006).applying(t)
            gc.fill(cart, with: .color(Color(white: 0.72)))
            gc.stroke(cart, with: .color(Color.black.opacity(0.4)), lineWidth: 1)
            var fingerLift = Path()
            fingerLift.move(to: CGPoint(x: R * 0.03, y: sx * R * 0.032).applying(t))
            fingerLift.addLine(to: CGPoint(x: R * 0.065, y: sx * R * 0.08).applying(t))
            gc.stroke(fingerLift, with: .color(Color(white: 0.12)), style: StrokeStyle(lineWidth: R * 0.009, lineCap: .round))
        }
    }
}

// MARK: - Animated pieces, each redrawing only what changes

/// Optional album-coloured glow under the record that breathes with the bass (GPU-composited).
struct VinylGlow: View {
    @ObservedObject var player = Player.shared
    let geo: DeckGeometry
    let color: NSColor

    var body: some View {
        let gR = geo.R * 1.28
        let c = Color(nsColor: color)
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !player.isPlaying)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let bass = CGFloat(AudioEngine.bass(AudioEngine.shared.bands(time: t, playing: player.isPlaying)))
            Circle()
                .fill(RadialGradient(colors: [c.opacity(0), c.opacity(0.32), c.opacity(0)],
                                     center: .center, startRadius: geo.R * 0.9, endRadius: gR))
                .frame(width: gR * 2, height: gR * 2)
                .scaleEffect(1 + bass * 0.06)
                .opacity(Double(0.65 + 0.35 * bass))
                .position(geo.center)
        }
    }
}

/// The tonearm redraws at full frame rate, but only inside its own box (off the main thread).
struct TonearmLayer: View {
    @ObservedObject var player = Player.shared
    let geo: DeckGeometry

    var body: some View {
        let box = geo.armBox
        TimelineView(.animation(minimumInterval: player.isPlaying ? nil : 1.0 / 30, paused: false)) { _ in
            let m = VinylMotion.shared.snapshot
            Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: true) { gc, _ in
                var g = gc
                g.translateBy(x: -box.minX, y: -box.minY)
                VinylDraw.tonearm(g, geo: geo, arm: m.arm, groove: m.groove)
            }
            .frame(width: box.width, height: box.height)
            .position(x: box.midX, y: box.midY)
        }
    }
}

// MARK: - The full deck view

struct VinylDeck: View {
    @ObservedObject var player = Player.shared
    @ObservedObject var settings = Settings.shared
    let size: CGSize
    var showLyrics = true

    var body: some View {
        let geo = DeckGeometry(size: size, settings: settings)
        let pal = player.activePalette
        ZStack {
            // Soft contact shadow (static)
            Circle()
                .fill(RadialGradient(colors: [Color.black.opacity(0.5), Color.black.opacity(0)],
                                     center: .center, startRadius: geo.R * 0.92, endRadius: geo.R * 1.07))
                .frame(width: geo.R * 2.14, height: geo.R * 2.14)
                .position(x: geo.center.x + geo.sx * geo.R * 0.02, y: geo.center.y + geo.R * 0.035)

            if settings.vinylGlow {
                VinylGlow(geo: geo, color: pal.glow)
            }

            spinningRecord(geo: geo, pal: pal)
                .frame(width: geo.R * 2, height: geo.R * 2)
                .position(geo.center)

            // Fixed light reflections + spindle: drawn once, not every frame
            Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: true) { gc, _ in
                VinylDraw.sheen(gc, geo: geo)
                VinylDraw.spindle(gc, geo: geo)
            }
            .allowsHitTesting(false)

            TonearmLayer(geo: geo)

            if showLyrics && settings.showLyrics && geo.lyricsWidth > 220 {
                KineticLyrics(fontSize: min(size.height * 0.058, 64), width: geo.lyricsWidth,
                              height: size.height * 0.55, alignment: geo.left ? .leading : .trailing)
                    .position(x: geo.lyricsCenterX, y: size.height * 0.5)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func spinningRecord(geo: DeckGeometry, pal: Palette) -> SpinningRecord {
        let px = Int(min(2800, max(256, geo.R * 4)).rounded())
        let tint = settings.vinylColor
        let colorKey = tint == VinylColor.album.rawValue ? pal.glow.hexString : ""
        let colors = VinylArt.colors(tint, pal.glow)
        let art = player.artwork?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let title = player.track?.name ?? ""
        let artist = player.track?.artist ?? ""
        let artKey = player.artwork.map { String(ObjectIdentifier($0).hashValue) } ?? "none"
        let discKey = "\(px)-\(tint)-\(colorKey)"
        let key = "\(discKey)-\(player.track?.id ?? "")-\(artKey)"
        let picture = tint == VinylColor.picture.rawValue
        // Slide toward the screen edge the record sits on (left edge → slide left).
        return SpinningRecord(diameter: geo.R * 2, key: key, slideDX: -geo.sx * geo.R * 1.25) {
            VinylArt.record(px: px, discKey: discKey, colors: colors, art: art, title: title, artist: artist,
                            picture: picture)
        }
    }
}

/// Root view of the full-screen, click-through desktop "stage" window:
/// hosts the vinyl deck or the constellation, plus the screen-edge glow.
struct DeckWidget: View {
    var body: some View {
        GeometryReader { g in
            StageView(size: g.size, topInset: DeckWidget.menuBarHeight, inFullScreen: false)
        }
        .ignoresSafeArea()
    }

    /// Keep the top edge of the glow just under the menu bar on the desktop.
    static var menuBarHeight: CGFloat { Displays.menuBarHeight }
}

struct StageView: View {
    @ObservedObject var settings = Settings.shared
    let size: CGSize
    let topInset: CGFloat
    let inFullScreen: Bool
    /// Extra screens show their own visualizer instead of the main one.
    var styleOverride: VisualizerStyle? = nil

    var body: some View {
        let style = styleOverride ?? settings.style
        let s = min(size.width / 1440, size.height / 900)
        ZStack {
            if style == .vinyl {
                VinylDeck(size: size)
            } else if style == .constellation {
                ConstellationView(size: size)
            } else if style == .messages {
                MessagesView(size: size)
            } else if style == .ascii {
                AsciiArtView(size: size, topInset: topInset)
            } else if style == .video {
                VideoAsciiView(size: size, topInset: topInset)
            } else if styleOverride != nil {
                // A ring visualizer on an extra screen: centred, with lyrics beside it.
                HStack(spacing: 50 * s) {
                    if settings.showLyrics {
                        KineticLyrics(fontSize: 66 * s, width: 640 * s, height: 580 * s)
                    }
                    HeroRing(size: 580 * s, styleOverride: style)
                }
                .frame(width: size.width, height: size.height)
            }
            if settings.edgeGlow && !style.isAsciiFamily {
                EdgeGlow(size: size, topInset: topInset)
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

/// Root view of an extra screen's desktop stage window.
struct ExtraStageView: View {
    @ObservedObject var settings = Settings.shared
    let screenID: Int

    var body: some View {
        GeometryReader { g in
            if let style = Displays.extraStyle(forScreenID: screenID) {
                StageView(size: g.size,
                          topInset: Displays.screen(withID: screenID).map { Displays.menuBarHeight(of: $0) } ?? 0,
                          inFullScreen: false, styleOverride: style)
            }
        }
        .ignoresSafeArea()
    }
}
