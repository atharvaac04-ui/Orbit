import AppKit
import SwiftUI
import Combine
import QuartzCore

struct TrackInfo: Equatable {
    var id: String
    var name: String
    var artist: String
    var album: String
    var duration: Double      // seconds
    var artworkURL: String
}

/// Colours pulled from the current album cover.
struct Palette: Equatable {
    var glow: NSColor        // saturated, used for the halo behind the cover
    var bar: NSColor         // light tint, used for visualizer bars
    var accent: NSColor
    /// A second colour from the cover (different hue when there is one) for gradients.
    var glow2: NSColor = NSColor(srgbRed: 0.55, green: 0.25, blue: 0.85, alpha: 1)

    static let fallback = Palette(
        glow: NSColor(srgbRed: 0.85, green: 0.35, blue: 0.15, alpha: 1),
        bar: NSColor(srgbRed: 0.96, green: 0.91, blue: 0.80, alpha: 1),
        accent: NSColor(srgbRed: 0.95, green: 0.55, blue: 0.3, alpha: 1),
        glow2: NSColor(srgbRed: 0.75, green: 0.2, blue: 0.45, alpha: 1))

    static func == (a: Palette, b: Palette) -> Bool {
        a.glow.hexString == b.glow.hexString && a.bar.hexString == b.bar.hexString
            && a.glow2.hexString == b.glow2.hexString
    }

    static func extract(from image: NSImage) -> Palette {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return .fallback }
        let w = 32, h = 32
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return .fallback }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let raw = ctx.data else { return .fallback }
        let px = raw.assumingMemoryBound(to: UInt8.self)
        let bpr = ctx.bytesPerRow

        let bins = 12
        var score = [CGFloat](repeating: 0, count: bins)
        var sumR = [CGFloat](repeating: 0, count: bins)
        var sumG = [CGFloat](repeating: 0, count: bins)
        var sumB = [CGFloat](repeating: 0, count: bins)
        var avgR: CGFloat = 0, avgG: CGFloat = 0, avgB: CGFloat = 0

        for y in 0..<h {
            for x in 0..<w {
                let o = y * bpr + x * 4
                let r = CGFloat(px[o]) / 255, g = CGFloat(px[o + 1]) / 255, b = CGFloat(px[o + 2]) / 255
                avgR += r; avgG += g; avgB += b
                let c = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
                var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, a: CGFloat = 0
                c.getHue(&hue, saturation: &sat, brightness: &bri, alpha: &a)
                let s = sat * bri * (bri > 0.22 ? 1 : 0.15)
                let i = min(bins - 1, Int(hue * CGFloat(bins)))
                score[i] += s
                sumR[i] += r * s; sumG[i] += g * s; sumB[i] += b * s
            }
        }
        let n = CGFloat(w * h)
        avgR /= n; avgG /= n; avgB /= n

        var best = 0
        for i in 1..<bins where score[i] > score[best] { best = i }

        var dominant: NSColor
        if score[best] > n * 0.02 {
            dominant = NSColor(srgbRed: sumR[best] / score[best], green: sumG[best] / score[best],
                               blue: sumB[best] / score[best], alpha: 1)
        } else {
            dominant = NSColor(srgbRed: avgR, green: avgG, blue: avgB, alpha: 1)
        }
        // Make the glow vivid enough to read against a dark wallpaper.
        var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, a: CGFloat = 0
        dominant.getHue(&hue, saturation: &sat, brightness: &bri, alpha: &a)
        let glow = NSColor(hue: hue, saturation: min(1, sat * 1.15), brightness: max(0.7, bri), alpha: 1)
        let bar = NSColor(hue: hue, saturation: min(0.28, sat * 0.35), brightness: 0.97, alpha: 1)
        let accent = NSColor(hue: hue, saturation: min(0.85, sat), brightness: max(0.85, bri), alpha: 1)

        // Second colour: the strongest hue at least two bins (60°) away from the first.
        var second = -1
        for i in 0..<bins {
            let dist = min(abs(i - best), bins - abs(i - best))
            if dist >= 2 && score[i] > score[best] * 0.12 && (second < 0 || score[i] > score[second]) { second = i }
        }
        var glow2: NSColor
        if second >= 0 {
            let c2 = NSColor(srgbRed: sumR[second] / score[second], green: sumG[second] / score[second],
                             blue: sumB[second] / score[second], alpha: 1)
            var h2: CGFloat = 0, s2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
            c2.getHue(&h2, saturation: &s2, brightness: &b2, alpha: &a2)
            glow2 = NSColor(hue: h2, saturation: min(1, max(0.45, s2 * 1.15)), brightness: max(0.7, b2), alpha: 1)
        } else {
            // One-colour cover: drift the hue a little for a gentle two-tone gradient.
            var h2 = hue + 0.09
            if h2 > 1 { h2 -= 1 }
            glow2 = NSColor(hue: h2, saturation: min(1, sat * 1.1 + 0.1), brightness: max(0.6, bri * 0.85), alpha: 1)
        }
        return Palette(glow: glow, bar: bar, accent: accent, glow2: glow2)
    }
}

/// Reads Spotify's state straight from the Spotify desktop app (AppleScript) – no login needed.
final class Player: ObservableObject {
    static let shared = Player()
    static let spotifyBundleID = "com.spotify.client"

    @Published private(set) var track: TrackInfo?
    @Published private(set) var isPlaying = false
    @Published private(set) var artwork: NSImage?
    @Published private(set) var palette: Palette = .fallback
    @Published private(set) var spotifyRunning = false
    @Published private(set) var spotifyInstalled = true
    @Published private(set) var lastError: String?

    private var basePosition: Double = 0
    private var baseTime: CFTimeInterval = CACurrentMediaTime()
    private var timer: Timer?
    private var stateScript: NSAppleScript?          // only touched on scriptQueue
    private let scriptQueue = DispatchQueue(label: "orbit.applescript", qos: .userInitiated)
    private var pollInFlight = false
    private var artworkTask: URLSessionDataTask?
    private var cancellables = Set<AnyCancellable>()
    private var spotifyObserver: NSObjectProtocol?

    /// Smoothly interpolated playback position in seconds.
    var position: Double {
        let p = isPlaying ? basePosition + (CACurrentMediaTime() - baseTime) : basePosition
        if let d = track?.duration, d > 0 { return min(p, d) }
        return p
    }

    var progress: Double {
        guard let d = track?.duration, d > 0 else { return 0 }
        return max(0, min(1, position / d))
    }

    /// The colours actually used for drawing (album or custom).
    var activePalette: Palette {
        if Settings.shared.useAlbumColors { return palette }
        let c = Settings.shared.customColor
        let c2 = c.blended(withFraction: 0.4, of: .black) ?? c
        return Palette(glow: c, bar: c.blended(withFraction: 0.35, of: .white) ?? c, accent: c, glow2: c2)
    }

    private init() {}

    func start() {
        spotifyInstalled = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Player.spotifyBundleID) != nil
        let src = """
        with timeout of 3 seconds
            tell application id "com.spotify.client"
                set s to player state as string
                if s is "stopped" then return "stopped"
                set t to current track
                set sep to "|~|"
                return s & sep & (id of t) & sep & (name of t) & sep & (artist of t) & sep & (album of t) & sep & ((duration of t) as string) & sep & ((player position) as string) & sep & (artwork url of t)
            end tell
        end timeout
        """
        if spotifyInstalled {
            // Compile and run AppleScript on its own queue so talking to Spotify never stalls animations.
            scriptQueue.async { [weak self] in
                let script = NSAppleScript(source: src)
                var err: NSDictionary?
                _ = script?.compileAndReturnError(&err)
                self?.stateScript = script
            }
        }

        // Instant updates when Spotify changes track / play state.
        spotifyObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.spotify.client.PlaybackStateChanged"), object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self?.poll() }
        }

        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.poll() }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)   // keep polling while menus are open
        timer = t
        poll()
    }

    private func isSpotifyRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Player.spotifyBundleID).isEmpty
    }

    func poll() {
        let running = isSpotifyRunning()
        if running != spotifyRunning { spotifyRunning = running }
        guard running, spotifyInstalled else {
            if isPlaying { isPlaying = false }
            return
        }
        guard !pollInFlight else { return }
        pollInFlight = true
        let started = CACurrentMediaTime()
        scriptQueue.async { [weak self] in
            guard let self = self else { return }
            var out: String?
            var errMsg: String?
            if let script = self.stateScript {
                var err: NSDictionary?
                let result = script.executeAndReturnError(&err)
                if let err = err {
                    errMsg = (err[NSAppleScript.errorMessage] as? String) ?? "AppleScript error"
                } else {
                    out = result.stringValue
                }
            }
            let reply = out
            let failure = errMsg
            DispatchQueue.main.async {
                self.pollInFlight = false
                // Spotify answered somewhere mid-request: credit half the round trip to the position.
                let latency = (CACurrentMediaTime() - started) / 2
                self.apply(out: reply, errorMessage: failure, latency: latency)
            }
        }
    }

    private func apply(out: String?, errorMessage: String?, latency: Double) {
        if let msg = errorMessage {
            if lastError != msg { lastError = msg }
            return
        }
        guard let out = out else { return }
        if lastError != nil { lastError = nil }
        if out == "stopped" {
            if isPlaying { isPlaying = false }
            return
        }
        let parts = out.components(separatedBy: "|~|")
        guard parts.count >= 8 else { return }

        let playing = parts[0] == "playing"
        let durationMs = Double(parts[5].replacingOccurrences(of: ",", with: ".")) ?? 0
        var pos = Double(parts[6].replacingOccurrences(of: ",", with: ".")) ?? 0
        if playing { pos += latency }
        let info = TrackInfo(id: parts[1], name: parts[2], artist: parts[3], album: parts[4],
                             duration: durationMs / 1000.0, artworkURL: parts[7])

        let trackChanged = info.id != track?.id
        if trackChanged {
            track = info
            loadArtwork(info.artworkURL)
            Lyrics.shared.load(for: info)
            SpotifyWeb.shared.refreshQueueSoon()
        }

        // Keep the interpolated clock honest without jittering.
        let predicted = position
        if trackChanged || playing != isPlaying || abs(predicted - pos) > 0.35 {
            basePosition = pos
            baseTime = CACurrentMediaTime()
        }
        if playing != isPlaying {
            isPlaying = playing
        }
    }

    private func loadArtwork(_ urlString: String) {
        artworkTask?.cancel()
        guard let url = URL(string: urlString), urlString.hasPrefix("http") else {
            artwork = nil
            palette = .fallback
            return
        }
        artworkTask = URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let data = data, let img = NSImage(data: data) else { return }
            let pal = Palette.extract(from: img)
            DispatchQueue.main.async {
                self?.artwork = img
                self?.palette = pal
            }
        }
        artworkTask?.resume()
    }

    // MARK: - Controls

    private func run(_ command: String) {
        guard spotifyInstalled else { return }
        scriptQueue.async { [weak self] in
            let s = NSAppleScript(source: "tell application id \"com.spotify.client\" to \(command)")
            var err: NSDictionary?
            _ = s?.executeAndReturnError(&err)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self?.poll() }
        }
    }

    func playPause() {
        // Optimistic UI update so the visuals react instantly.
        basePosition = position
        baseTime = CACurrentMediaTime()
        isPlaying.toggle()
        run("playpause")
    }
    func next() { run("next track") }
    func previous() { run("previous track") }
    func seek(to seconds: Double) {
        basePosition = seconds
        baseTime = CACurrentMediaTime()
        run("set player position to \(String(format: "%.2f", seconds))")
    }
    func openSpotify() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Player.spotifyBundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
