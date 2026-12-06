import SwiftUI
import AppKit

/// Phase of the travelling streaks + beat flash. Main-thread only.
final class GlowPhase {
    var phase: Double = 0
    var lastT: Double = 0
    var flash: Double = 0
    var beatsSeen = 0
}

/// Two-colour light streaks that chase each other around the screen edges.
struct EdgeGlow: View {
    @ObservedObject var player = Player.shared
    @ObservedObject var settings = Settings.shared
    let size: CGSize
    let topInset: CGFloat
    var cornerRadius: CGFloat = 12
    @State private var state = GlowPhase()

    var body: some View {
        let pal = player.activePalette
        let c1 = pal.glow
        let c2 = pal.glow2
        // Precompute the colour ramp head → tail (blending is cheap here, not per frame).
        let ramp: [Color] = (0..<12).map { i in
            Color(nsColor: c1.blended(withFraction: CGFloat(i) / 11, of: c2) ?? c1)
        }
        let base = Color(nsColor: c1.blended(withFraction: 0.5, of: c2) ?? c1)
        return TimelineView(.animation(minimumInterval: player.isPlaying ? nil : 1.0 / 15, paused: false)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let snapshot = advance(t: t)
            Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: true) { gc, sz in
                EdgeGlow.draw(gc, size: sz, topInset: topInset, radius: cornerRadius, phase: snapshot.phase,
                              energy: snapshot.energy, ramp: ramp, base: base)
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }

    /// Main thread: move the streaks (faster with the bass) and flash on big beats.
    private func advance(t: Double) -> (phase: Double, energy: Double) {
        let bands = AudioEngine.shared.bands(time: t, playing: player.isPlaying)
        let bass = AudioEngine.bass(bands)
        BeatDetector.shared.update(bass: bass, t: t)
        let dt = state.lastT == 0 ? 0 : min(0.1, max(0, t - state.lastT))
        state.lastT = t
        let speed = (player.isPlaying ? 0.11 : 0.03) + Double(bass) * 0.22
        state.phase = (state.phase + speed * dt).truncatingRemainder(dividingBy: 1)
        let beats = BeatDetector.shared.count
        if beats != state.beatsSeen {
            state.beatsSeen = beats
            if BeatDetector.shared.lastStrength > 0.6 { state.flash = 1 }
        }
        state.flash *= exp(-dt * 5)
        let energy = (0.75 + 0.25 * Double(bass) + 0.35 * state.flash) * (player.isPlaying ? 1 : 0.55)
        return (state.phase, energy)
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

    static func draw(_ gc: GraphicsContext, size: CGSize, topInset: CGFloat, radius: CGFloat,
                     phase: Double, energy: Double, ramp: [Color], base: Color) {
        let S = max(0.6, size.width / 1440)
        let rect = CGRect(x: 0, y: topInset, width: size.width, height: size.height - topInset)
        let border = Path(roundedRect: rect, cornerRadius: radius * S, style: .continuous)

        // Faint glow along the whole edge
        gc.stroke(border, with: .color(base.opacity(0.10 * energy)), lineWidth: 40 * S)
        gc.stroke(border, with: .color(base.opacity(0.22 * energy)), lineWidth: 8 * S)

        // Two bright streaks on opposite sides, colour fading from the first album colour to the second
        let tail = 0.2
        let pieces = ramp.count
        let layers: [(CGFloat, Double)] = [(70, 0.07), (30, 0.2), (12, 0.55), (4, 1.0)]
        for head in [phase, phase + 0.5] {
            for n in 0..<pieces {
                let a = head - tail * Double(n + 1) / Double(pieces)
                let b = head - tail * Double(n) / Double(pieces)
                let fade = pow(1 - Double(n) / Double(pieces), 1.7)
                let seg = segment(border, a, b + 0.002)
                for (w, o) in layers {
                    gc.stroke(seg, with: .color(ramp[n].opacity(min(1, o * fade * energy))),
                              style: StrokeStyle(lineWidth: w * S, lineCap: .round))
                }
            }
            let core = segment(border, head - 0.012, head)
            gc.stroke(core, with: .color(Color.white.opacity(min(1, 0.55 * energy))),
                      style: StrokeStyle(lineWidth: 2.5 * S, lineCap: .round))
        }
    }
}
