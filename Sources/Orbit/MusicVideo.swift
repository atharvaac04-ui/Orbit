import AppKit
import SwiftUI
import WebKit
import ScreenCaptureKit
import CoreMedia
import CoreVideo
import Metal
import MetalKit
import CoreText
import Combine
import ImageIO

// Music Video (ASCII) — experimental visualizer.
//
// 1. Find:     YouTube Data API search for the song's official music video (scored, cached per song).
// 2. Play:     YouTube's own embedded player, muted, in a small window tucked *under* the wallpaper,
//              kept in sync with Spotify's position (play/pause/seek/skip).
// 3. Capture:  ScreenCaptureKit grabs that window's frames (30 fps) — the same permission Orbit
//              already uses for audio. Nothing is downloaded.
// 4. Draw:     a Metal compute shader turns each frame into coloured glyphs on the graphics chip
//              (edges → strokes, motion glow, flicker-free, scramble on scene cuts).
// Falls back to the cover-art ASCII Art whenever there's no video (not found, ad, video ended).

// MARK: - YouTube search

struct YTItem {
    let id: String
    let title: String
    let channel: String
    let score: Int
}

struct YTError: Error {
    let message: String
}

enum YouTubeFinder {
    private static let cacheKey = "ytVideoCache3"
    /// What the last search returned, with scores (shown in Settings to explain choices).
    static var lastSeen: [String] = []

    static func key(for track: TrackInfo) -> String {
        track.id.isEmpty ? normalize(track.artist + " " + track.name) : track.id
    }

    static func cached(_ key: String) -> [YTItem]? {
        guard let all = UserDefaults.standard.dictionary(forKey: cacheKey) as? [String: [[String]]],
              let rows = all[key], !rows.isEmpty else { return nil }
        let items = rows.compactMap { r -> YTItem? in
            r.count >= 2 ? YTItem(id: r[0], title: r[1], channel: r.count > 2 ? r[2] : "", score: 0) : nil
        }
        return items.isEmpty ? nil : items
    }

    static func store(_ key: String, _ items: [YTItem]) {
        var all = (UserDefaults.standard.dictionary(forKey: cacheKey) as? [String: [[String]]]) ?? [:]
        all[key] = items.map { [$0.id, $0.title, $0.channel] }
        if all.count > 800 { all = Dictionary(uniqueKeysWithValues: all.suffix(600).map { ($0.key, $0.value) }) }
        UserDefaults.standard.set(all, forKey: cacheKey)
    }

    static func search(track: TrackInfo, apiKey: String, done: @escaping (Result<[YTItem], YTError>) -> Void) {
        let title = cleanTitle(track.name)
        let artists = allArtists(track.artist)
        let movie = movieName(track.name)
        // Film songs are "video songs" on label channels; everything else is an "official music video".
        let q = movie.map { "\(title) \($0) full video song \(artists.first ?? "")" }
            ?? "\(artists.first ?? track.artist) \(title) official music video"
        guard var comps = URLComponents(string: "https://www.googleapis.com/youtube/v3/search") else {
            done(.failure(YTError(message: "Couldn't build the search"))); return
        }
        comps.queryItems = [
            URLQueryItem(name: "part", value: "snippet"),
            URLQueryItem(name: "type", value: "video"),
            URLQueryItem(name: "maxResults", value: "15"),
            URLQueryItem(name: "videoEmbeddable", value: "true"),
            URLQueryItem(name: "q", value: q),
            URLQueryItem(name: "key", value: apiKey),
        ]
        guard let url = comps.url else { done(.failure(YTError(message: "Couldn't build the search"))); return }
        URLSession.shared.dataTask(with: url) { data, _, err in
            if let err = err { done(.failure(YTError(message: err.localizedDescription))); return }
            guard let data = data,
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                done(.failure(YTError(message: "YouTube sent an unexpected reply"))); return
            }
            if let e = obj["error"] as? [String: Any] { done(.failure(apiError(e))); return }
            var raw: [(id: String, title: String, channel: String)] = []
            for it in (obj["items"] as? [[String: Any]]) ?? [] {
                guard let idObj = it["id"] as? [String: Any], let vid = idObj["videoId"] as? String,
                      let sn = it["snippet"] as? [String: Any] else { continue }
                raw.append((vid, decodeEntities(sn["title"] as? String ?? ""), decodeEntities(sn["channelTitle"] as? String ?? "")))
            }
            guard !raw.isEmpty else { done(.success([])); return }
            // Second, cheap lookup: each video's length and view count, to rule out clips and re-uploads.
            details(ids: raw.map { $0.id }, apiKey: apiKey) { info in
                var out: [YTItem] = []
                for r in raw {
                    let d = info[r.id]
                    let sc = score(title: r.title, channel: r.channel, track: title, artists: artists, movie: movie,
                                   trackDuration: track.duration, videoDuration: d?.duration ?? 0, views: d?.views ?? 0)
                    out.append(YTItem(id: r.id, title: r.title, channel: r.channel, score: sc))
                }
                let ranked = out.sorted { $0.score > $1.score }
                let seen = ranked.prefix(5).map { "\($0.score >= 0 ? "+" : "")\($0.score)  \($0.title) · \($0.channel)" }
                DispatchQueue.main.async { YouTubeFinder.lastSeen = Array(seen) }
                done(.success(Array(ranked.filter { $0.score >= 8 }.prefix(6))))
            }
        }.resume()
    }

    private static func apiError(_ e: [String: Any]) -> YTError {
        let reason = ((e["errors"] as? [[String: Any]])?.first?["reason"] as? String) ?? ""
        if reason == "quotaExceeded" || reason == "dailyLimitExceeded" {
            return YTError(message: "Today's free YouTube searches are used up (resets at midnight Pacific time)")
        }
        if reason.lowercased().contains("key") || reason == "badRequest" || reason == "forbidden" {
            return YTError(message: "YouTube didn't accept the API key. Check it in Settings")
        }
        return YTError(message: (e["message"] as? String) ?? "YouTube error")
    }

    /// Length (seconds) and view count for up to 50 videos in one request (costs 1 unit).
    private static func details(ids: [String], apiKey: String,
                                done: @escaping ([String: (duration: Double, views: Double)]) -> Void) {
        guard var comps = URLComponents(string: "https://www.googleapis.com/youtube/v3/videos") else { done([:]); return }
        comps.queryItems = [
            URLQueryItem(name: "part", value: "contentDetails,statistics"),
            URLQueryItem(name: "id", value: ids.joined(separator: ",")),
            URLQueryItem(name: "key", value: apiKey),
        ]
        guard let url = comps.url else { done([:]); return }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            var out: [String: (duration: Double, views: Double)] = [:]
            if let data = data, let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                for it in (obj["items"] as? [[String: Any]]) ?? [] {
                    guard let id = it["id"] as? String else { continue }
                    let iso = ((it["contentDetails"] as? [String: Any])?["duration"] as? String) ?? ""
                    let views = Double(((it["statistics"] as? [String: Any])?["viewCount"] as? String) ?? "") ?? 0
                    out[id] = (parseISODuration(iso), views)
                }
            }
            done(out)
        }.resume()
    }

    /// "PT1H2M3S" → 3723
    static func parseISODuration(_ s: String) -> Double {
        var total = 0.0, num = ""
        for ch in s {
            if ch.isNumber || ch == "." { num.append(ch); continue }
            let v = Double(num) ?? 0
            switch ch {
            case "H": total += v * 3600
            case "M": total += v * 60
            case "S": total += v
            default: break
            }
            num = ""
        }
        return total
    }

    /// Big Indian label channels that post film "video songs" (artist names are in the title there).
    private static let labels = ["tseries", "sonymusicindia", "zeemusiccompany", "tipsofficial", "tipsmusic",
                                 "saregamamusic", "saregama", "yrf", "timesmusic", "speedrecords", "vyrloriginals",
                                 "desimelodies", "universalmusicindia", "warnermusicindia", "whitehillmusic",
                                 "sonymusicsouth", "adityamusic", "laharimusic", "thinkmusicindia", "junglee",
                                 "erosnow", "venus", "shemaroo", "pennmovies", "excelmovies", "dharmaproductions",
                                 "jiostudios", "zeestudios", "panoramamusic", "geetmp3", "sagamusic"]

    /// Higher = more likely to be the song's real official video. Under 8 = not used.
    static func score(title: String, channel: String, track: String, artists: [String], movie: String?,
                      trackDuration: Double, videoDuration: Double, views: Double) -> Int {
        let t = " " + normalize(title) + " "
        let c = normalize(channel)
        let cJoined = c.replacingOccurrences(of: " ", with: "")
        let tr = normalize(track)
        var s = 0

        // 1. It must be this song: the song's words in the title.
        let words = tr.split(separator: " ").map(String.init).filter { $0.count > 1 || tr.count <= 2 }
        let hits = words.filter { t.contains(" " + $0 + " ") }.count
        if !words.isEmpty {
            if hits == words.count { s += 4 } else if Double(hits) >= Double(words.count) * 0.6 { s += 1 } else { s -= 8 }
        }

        // 2. …and by these artists (or this film): their channel, their name in the title, or the film's name.
        var artistInChannel = false, artistInTitle = false
        for a in artists.map(normalize) where !a.isEmpty {
            if cJoined.contains(a.replacingOccurrences(of: " ", with: "")) { artistInChannel = true }
            if t.contains(" " + a + " ") { artistInTitle = true }
        }
        let movieInTitle = movie.map { t.contains(" " + normalize($0) + " ") } ?? false
        let labelChannel = labels.contains { cJoined.contains($0) }
        if artistInChannel { s += 4 }
        if artistInTitle { s += 2 }
        if movieInTitle { s += 3 }
        if labelChannel && (artistInTitle || movieInTitle) { s += 3 }
        if c.contains("vevo") && artistInChannel { s += 2 }
        if !artistInChannel && !artistInTitle && !movieInTitle { s -= 20 }
        if c.hasSuffix(" topic") { s -= 15 }

        // 3. The official video, not a lyric video, audio upload, remix, cover, clip…
        if t.contains(" official music video ") || t.contains(" official video ") { s += 4 }
        else if t.contains(" video song ") || t.contains(" full video ") || t.contains(" full song ") { s += 3 }
        else if t.contains(" music video ") || t.contains(" official ") || t.contains(" mv ") { s += 1 }
        let bad = ["lyric", "lyrics", "lyrical", "audio", "jukebox", "8d", "slowed", "reverb", "sped up", "nightcore",
                   "remix", "cover", "reaction", "karaoke", "instrumental", "bass boosted", "lofi", "lo fi", "mashup",
                   "dance cover", "choreography", "live", "concert", "making", "behind the scenes", "bts", "teaser",
                   "trailer", "promo", "shorts", "status", "ringtone", "fan made", "fanmade", "edit", "visualizer",
                   "visualiser", "tutorial", "piano", "acoustic", "unplugged", "loop", "1 hour", "extended", "reels"]
        let trackPadded = " " + tr + " "
        for w in bad where t.contains(" " + w + " ") && !trackPadded.contains(" " + w + " ") { s -= 8 }
        if t.contains(" 8k ") || t.contains(" 4k ") { s -= 2 }          // usually re-uploads

        // 4. Length: a real video is about as long as the song (intros/outros allowed), never a short clip.
        if videoDuration > 0 {
            if videoDuration < 60 { s -= 15 }
            else if trackDuration > 0 {
                let d = videoDuration - trackDuration
                if abs(d) <= 15 { s += 4 } else if d >= -30 && d <= 150 { s += 2 } else if d < -30 { s -= 6 } else { s -= 4 }
            }
        }
        // 5. Popularity: the official upload usually has far more views than copies.
        if views > 0 { s += Int(min(4, max(0, log10(views) - 4))) }
        return s
    }

    /// `Song (From "Film")` → "Film"
    static func movieName(_ s: String) -> String? {
        guard let r = s.range(of: #"[Ff]rom\s+["“]([^"”]+)["”]"#, options: .regularExpression) else { return nil }
        let inner = s[r].drop { $0 != "\"" && $0 != "“" }.dropFirst().prefix { $0 != "\"" && $0 != "”" }
        let name = String(inner).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    static func normalize(_ s: String) -> String {
        let folded = s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        let kept = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// "Song - Remastered 2011" / "Song (feat. X)" → "Song"
    static func cleanTitle(_ s: String) -> String {
        var t = s
        if let r = t.range(of: " - ") { t = String(t[..<r.lowerBound]) }
        for open in ["(feat", "(ft.", "(with ", "[feat", "(Remaster", "(remaster", "(From "] {
            if let r = t.range(of: open) { t = String(t[..<r.lowerBound]) }
        }
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// "A, B & C feat. D" → ["A", "B", "C", "D"]
    static func allArtists(_ s: String) -> [String] {
        var parts = [s]
        for sep in [", ", " & ", " feat. ", " ft. ", " x ", " X "] {
            parts = parts.flatMap { $0.components(separatedBy: sep) }
        }
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func firstArtist(_ s: String) -> String {
        let a = s.components(separatedBy: ", ").first ?? s
        return a.components(separatedBy: " & ").first ?? a
    }

    static func decodeEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }
}

// MARK: - Frame capture (ScreenCaptureKit)

final class WindowFrameCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "orbit.video.capture", qos: .userInteractive)
    private let lock = NSLock()
    private var latest: CVPixelBuffer?
    private var seq = 0
    private(set) var running = false
    var frameCount: Int { lock.lock(); defer { lock.unlock() }; return seq }
    /// The captured window's real size in points (from macOS, not from the page).
    private(set) var windowSize: CGSize = .zero

    /// Output size for a picture of this many points: its real pixels, capped, so it always fills the
    /// frame instead of shrinking or getting cropped when the window changes size.
    static func outputSize(points: NSSize, scale: CGFloat) -> (Int, Int) {
        var w = max(160, points.width * scale), h = max(90, points.height * scale)
        let cap: CGFloat = 1280
        if w > cap { h = h * cap / w; w = cap }
        return (Int(w.rounded()) & ~1, Int(h.rounded()) & ~1)
    }

    private func configuration(size: (Int, Int), sourceRect: CGRect?) -> SCStreamConfiguration {
        let cfg = SCStreamConfiguration()
        cfg.width = size.0
        cfg.height = size.1
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        cfg.queueDepth = 4
        cfg.showsCursor = false
        if let r = sourceRect { cfg.sourceRect = r }
        if #available(macOS 14.0, *) { cfg.scalesToFit = true }
        return cfg
    }

    /// Call when the captured window or the area inside it changes.
    func update(size: (Int, Int), sourceRect: CGRect?) {
        guard let s = stream else { return }
        let cfg = configuration(size: size, sourceRect: sourceRect)
        Task { try? await s.updateConfiguration(cfg) }
    }

    /// Captures the first window `match` accepts (it may belong to another app, e.g. Brave).
    func start(match: @escaping (SCWindow) -> Bool, size: (Int, Int), sourceRect: CGRect?,
               completion: @escaping (String?) -> Void) {
        guard CGPreflightScreenCaptureAccess() else {
            completion("Screen Recording is off for Orbit: System Settings → Privacy & Security → Screen & System Audio Recording → remove Orbit with −, add it again with +, then reopen Orbit")
            return
        }
        running = true
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                // Biggest matching window (step by step: keeps the compiler fast).
                var best: SCWindow?
                var bestArea: CGFloat = 0
                for w in content.windows where match(w) {
                    let area: CGFloat = w.frame.width * w.frame.height
                    if area > bestArea { bestArea = area; best = w }
                }
                guard let win = best else { throw YTError(message: "Couldn't find the video window yet") }
                let realWindowSize = win.frame.size
                DispatchQueue.main.async { self.windowSize = realWindowSize }
                let filter = SCContentFilter(desktopIndependentWindow: win)
                let cfg = self.configuration(size: size, sourceRect: sourceRect)
                let s = SCStream(filter: filter, configuration: cfg, delegate: self)
                try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.queue)
                try await s.startCapture()
                self.stream = s
                DispatchQueue.main.async { completion(nil) }
            } catch {
                self.running = false
                let msg = (error as? YTError)?.message ?? "Capture failed: \(error.localizedDescription)"
                DispatchQueue.main.async { completion(msg) }
            }
        }
    }

    /// Frames that don't come from screen capture (Brave sends its own).
    func push(_ pb: CVPixelBuffer) {
        lock.lock(); latest = pb; seq += 1; lock.unlock()
    }

    func stop() {
        let s = stream
        stream = nil
        running = false
        windowSize = .zero
        clearFrame()
        if let s = s { Task { try? await s.stopCapture() } }
    }

    func clearFrame() {
        lock.lock(); latest = nil; lock.unlock()
    }

    var hasFrame: Bool {
        lock.lock(); defer { lock.unlock() }
        return latest != nil
    }

    func frame() -> (CVPixelBuffer, Int)? {
        lock.lock(); defer { lock.unlock() }
        guard let pb = latest else { return nil }
        return (pb, seq)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferIsValid(sb) else { return }
        if let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let raw = atts.first?[SCStreamFrameInfo.status] as? Int,
           let st = SCFrameStatus(rawValue: raw), st != .complete && st != .started { return }
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        lock.lock(); latest = pb; seq += 1; lock.unlock()
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.running = false
            self?.stream = nil
        }
    }
}

// MARK: - Video sources

/// What a video source reports twice a second.
struct VideoPlayerState {
    var ready = false
    var playing = false
    var buffering = false
    var ended = false
    var time: Double = 0
    var duration: Double = 0
    /// true/false when the source can see YouTube's own ad marker; nil when it can't tell.
    var ad: Bool?
    /// The video actually on screen (Brave can drift to another one via YouTube autoplay).
    var videoID: String?
}

/// Where the video plays: Orbit's built-in (Safari engine) player, or a private Brave window.
protocol VideoBackend: AnyObject {
    var name: String { get }
    var isReady: Bool { get }
    func start(owner: YouTubeVideo)
    func shutdown()
    func load(id: String, at: Double, play: Bool)
    func play()
    func pause()
    func seek(_ t: Double)
    func poll(_ done: @escaping (VideoPlayerState?) -> Void)
    func setVisible(_ show: Bool)
    /// How to find the window to capture, once it exists.
    var windowMatcher: ((SCWindow) -> Bool)? { get }
    /// Capture size and the area of the window that holds the picture (nil = whole window).
    var captureGeometry: (size: (Int, Int), sourceRect: CGRect?)? { get }
    /// Where the picture sits inside each captured frame (0…1, top-left origin). Orbit crops to it
    /// itself, so browser tabs and toolbars never reach the ASCII.
    var pictureArea: CGRect { get }
}

// Shared by both sources: see YouTube's ad marker, press Skip, fast-forward the rest.
private let adSkipperJS = """
(function(){
  var p = document.querySelector('#movie_player') || document.querySelector('.html5-video-player');
  var v = (p && p.querySelector('video')) || document.querySelector('video');
  var ad = !!(p && (p.classList.contains('ad-showing') || p.classList.contains('ad-interrupting')));
  if (ad) {
    var b = document.querySelector('.ytp-skip-ad-button, .ytp-ad-skip-button, .ytp-ad-skip-button-modern, .ytp-ad-skip-button-slot button');
    if (b) { try { b.click(); } catch(e) {} }
    if (v && isFinite(v.duration) && v.duration > 0 && v.currentTime < v.duration - 0.3) {
      v.muted = true; v.playbackRate = 16; v.currentTime = Math.max(v.currentTime, v.duration - 0.2);
    }
  } else if (v && v.playbackRate !== 1) { v.playbackRate = 1; }
  return ad;
})()
"""

/// Sits over the built-in player: clicks can't pause the video, and dragging moves the preview window.
final class ClickBlockerView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
}

/// The built-in player's window. Never jumps around on its own, never takes keyboard focus.
final class OffscreenPlayerWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: Built-in player (Safari engine inside Orbit)

final class BuiltInBackend: NSObject, VideoBackend, WKScriptMessageHandler, WKNavigationDelegate {
    let name = "Built-in player"
    private weak var owner: YouTubeVideo?
    private var window: NSWindow?
    private var web: WKWebView?
    private var pageLoaded = false
    private var pendingJS: [String] = []
    private var adFlag: Bool?
    private var resizeObserver: NSObjectProtocol?

    var isReady: Bool { pageLoaded }
    var pictureArea: CGRect { CGRect(x: 0, y: 0, width: 1, height: 1) }

    var windowMatcher: ((SCWindow) -> Bool)? {
        guard let w = window, pageLoaded else { return nil }
        let id = CGWindowID(w.windowNumber)
        return { $0.windowID == id }
    }

    var captureGeometry: (size: (Int, Int), sourceRect: CGRect?)? {
        guard let w = window else { return nil }
        return (WindowFrameCapture.outputSize(points: w.frame.size, scale: w.backingScaleFactor), nil)
    }

    func start(owner: YouTubeVideo) {
        self.owner = owner
        let frame = Displays.target.frame
        let rect = NSRect(x: frame.minX, y: frame.minY, width: 1280, height: 720)
        let w = OffscreenPlayerWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        w.isReleasedWhenClosed = false
        w.backgroundColor = .black
        w.isExcludedFromWindowsMenu = true

        let cfg = WKWebViewConfiguration()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.userContentController.add(self, name: "orbit")
        // Runs inside YouTube's player frame too: watches for ads, skips and fast-forwards them.
        let watcher = """
        (function(){
          if (window.__orbitAds || location.hostname.indexOf('youtube') < 0) return;
          window.__orbitAds = true; var last = null;
          setInterval(function(){
            try {
              var ad = \(adSkipperJS);
              if (ad !== last) { last = ad; window.webkit.messageHandlers.orbit.postMessage({ad: ad}); }
            } catch(e) {}
          }, 250);
        })();
        """
        cfg.userContentController.addUserScript(WKUserScript(source: watcher, injectionTime: .atDocumentEnd,
                                                             forMainFrameOnly: false))
        let wv = WKWebView(frame: NSRect(origin: .zero, size: rect.size), configuration: cfg)
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"
        wv.navigationDelegate = self
        let sel = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")   // keep drawing while covered
        if wv.responds(to: sel) { wv.perform(sel, with: nil) }
        let container = NSView(frame: NSRect(origin: .zero, size: rect.size))
        wv.frame = container.bounds
        wv.autoresizingMask = [.width, .height]
        let blocker = ClickBlockerView(frame: container.bounds)
        blocker.autoresizingMask = [.width, .height]
        container.addSubview(wv)
        container.addSubview(blocker)
        w.contentView = container
        w.isMovableByWindowBackground = true
        w.contentAspectRatio = NSSize(width: 16, height: 9)
        BuiltInBackend.withAdBlocker { [weak wv] list in
            guard let wv = wv else { return }
            if let list = list { wv.configuration.userContentController.add(list) }
            wv.loadHTMLString(BuiltInBackend.page, baseURL: URL(string: BuiltInBackend.pageOrigin + "/Orbit/"))
        }
        window = w
        web = wv
        resizeObserver = NotificationCenter.default.addObserver(forName: NSWindow.didEndLiveResizeNotification,
                                                                object: w, queue: .main) { [weak self] _ in
            self?.owner?.captureGeometryChanged()
        }
        setVisible(false)
    }

    func shutdown() {
        if let o = resizeObserver { NotificationCenter.default.removeObserver(o); resizeObserver = nil }
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "orbit")
        web?.stopLoading()
        window?.orderOut(nil)
        window?.contentView = nil
        window?.close()
        window = nil
        web = nil
        pageLoaded = false
    }

    /// Hidden: tucked under the wallpaper. Shown: a small floating window (drag to move, edges to resize).
    func setVisible(_ show: Bool) {
        guard let w = window else { return }
        if show {
            let scr = Displays.target.visibleFrame
            let size = NSSize(width: 480, height: 270)
            w.styleMask = [.borderless, .resizable]
            w.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
            w.ignoresMouseEvents = false
            w.hasShadow = true
            w.setFrame(NSRect(x: scr.maxX - size.width - 20, y: scr.minY + 20, width: size.width, height: size.height),
                       display: true)
        } else {
            let f = Displays.target.frame
            w.styleMask = [.borderless]
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            w.ignoresMouseEvents = true
            w.hasShadow = false
            w.setFrame(NSRect(x: f.minX, y: f.minY, width: 1280, height: 720), display: true)
        }
        w.orderFrontRegardless()
        owner?.captureGeometryChanged()
    }

    func load(id: String, at: Double, play: Bool) {
        adFlag = nil
        js(String(format: "loadVideo('%@', %.2f, %@)", id, at, play ? "true" : "false"))
    }
    func play() { js("playVideo()") }
    func pause() { js("pauseVideo()") }
    func seek(_ t: Double) { js(String(format: "seekVideo(%.2f)", t)) }

    func poll(_ done: @escaping (VideoPlayerState?) -> Void) {
        guard pageLoaded, let web = web else { done(nil); return }
        web.evaluateJavaScript("status()") { [weak self] result, _ in
            guard let str = result as? String, let data = str.data(using: .utf8),
                  let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  (o["ready"] as? Bool) == true else { done(nil); return }
            let state = o["state"] as? Int ?? -1    // -1 unstarted, 0 ended, 1 playing, 2 paused, 3 buffering, 5 cued
            var s = VideoPlayerState()
            s.ready = true
            s.playing = state == 1
            s.buffering = state == 3
            s.ended = state == 0
            s.time = o["time"] as? Double ?? 0
            s.duration = o["dur"] as? Double ?? 0
            s.ad = self?.adFlag
            done(s)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageLoaded = true
        let queued = pendingJS
        pendingJS = []
        queued.forEach { js($0) }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        if let ad = body["ad"] as? Bool { adFlag = ad }
        if let code = body["error"] as? Int { owner?.playerError(code) }
    }

    private func js(_ s: String) {
        guard let web = web else { return }
        if !pageLoaded { pendingJS.append(s); return }
        web.evaluateJavaScript(s, completionHandler: nil)
    }

    /// Ad and tracking hosts blocked inside the built-in player (compiled once, then reused).
    private static var adBlocker: WKContentRuleList?
    private static func withAdBlocker(_ done: @escaping (WKContentRuleList?) -> Void) {
        if let list = adBlocker { done(list); return }
        // WebKit's rule regexes are simple: no groups or alternation.
        let patterns = [
            "^https?://[^/]*doubleclick\\.net",
            "^https?://[^/]*googlesyndication\\.com",
            "^https?://[^/]*googleadservices\\.com",
            "^https?://[^/]*googletagservices\\.com",
            "^https?://imasdk\\.googleapis\\.com",
            "^https?://[^/]*youtube\\.com/pagead/",
            "^https?://[^/]*youtube\\.com/api/stats/ads",
            "^https?://[^/]*youtube\\.com/ptracking",
            "^https?://[^/]*youtube\\.com/get_midroll_",
            "^https?://[^/]*youtube-nocookie\\.com/pagead/",
        ]
        let rules = patterns.map { p -> String in
            let escaped = p.replacingOccurrences(of: "\\", with: "\\\\")    // doubled again inside the JSON
            return "{\"trigger\":{\"url-filter\":\"\(escaped)\"},\"action\":{\"type\":\"block\"}}"
        }
        let json = "[" + rules.joined(separator: ",") + "]"
        guard let store = WKContentRuleListStore.default() else { done(nil); return }
        store.compileContentRuleList(forIdentifier: "OrbitAdBlock1", encodedContentRuleList: json) { list, error in
            if let error = error { NSLog("Orbit video: ad blocker not used: \(error)") }
            DispatchQueue.main.async {
                adBlocker = list
                done(list)
            }
        }
    }

    /// The page pretends to live on Orbit's GitHub Pages site so YouTube sees a normal web referrer.
    private static let pageOrigin = "https://atharvaac04-ui.github.io"

    /// YouTube's official IFrame player, muted, no controls.
    private static let page = """
    <!doctype html><html><head><meta name="viewport" content="width=device-width">
    <style>html,body{margin:0;padding:0;background:#000;overflow:hidden;width:100%;height:100%}#p{width:100vw;height:100vh}</style>
    </head><body><div id="p"></div>
    <script>
    var player = null, ready = false, pending = null;
    function post(m){ try { window.webkit.messageHandlers.orbit.postMessage(m); } catch(e) {} }
    function onYouTubeIframeAPIReady(){
      player = new YT.Player('p', { width: '100%', height: '100%',
        playerVars: { autoplay: 1, controls: 0, disablekb: 1, fs: 0, iv_load_policy: 3, modestbranding: 1,
                      playsinline: 1, rel: 0, mute: 1, enablejsapi: 1,
                      origin: '\(BuiltInBackend.pageOrigin)', widget_referrer: '\(BuiltInBackend.pageOrigin)/Orbit/' },
        events: {
          onReady: function(){ ready = true; player.mute(); post({ready: 1});
                               if (pending) { loadVideo(pending.id, pending.t, pending.play); pending = null; } },
          onError: function(e){ post({error: e.data}); }
        } });
    }
    function loadVideo(id, t, play){
      if (!ready) { pending = {id: id, t: t, play: play}; return; }
      player.mute();
      if (play) { player.loadVideoById({videoId: id, startSeconds: t}); }
      else { player.cueVideoById({videoId: id, startSeconds: t}); }
    }
    function status(){
      if (!ready || !player.getPlayerState) return JSON.stringify({ready: false});
      return JSON.stringify({ready: true, state: player.getPlayerState(), time: player.getCurrentTime() || 0,
                             dur: player.getDuration() || 0});
    }
    function seekVideo(t){ if (ready) player.seekTo(t, true); }
    function playVideo(){ if (ready) { player.mute(); player.playVideo(); } }
    function pauseVideo(){ if (ready) player.pauseVideo(); }
    function stopVideo(){ if (ready) player.stopVideo(); }
    </script>
    <script src="https://www.youtube.com/iframe_api"></script>
    </body></html>
    """
}

// MARK: Brave (a private Brave window, controlled over Chrome's DevTools protocol)

/// Minimal Chrome DevTools Protocol client over a WebSocket (localhost only).
final class CDPClient {
    private var task: URLSessionWebSocketTask?
    private var nextID = 1
    private var pending: [Int: ([String: Any]?) -> Void] = [:]
    private(set) var isOpen = false
    var onClose: (() -> Void)?
    /// Events Brave sends on its own (e.g. each new video frame).
    var onEvent: ((String, [String: Any]) -> Void)?

    init(url: URL) {
        let t = URLSession.shared.webSocketTask(with: url)
        t.maximumMessageSize = 8 * 1024 * 1024
        task = t
        isOpen = true
        t.resume()
        receive()
    }

    func send(_ method: String, _ params: [String: Any] = [:], _ done: (([String: Any]?) -> Void)? = nil) {
        guard let task = task, isOpen else { done?(nil); return }
        let id = nextID
        nextID += 1
        if let done = done { pending[id] = done }
        let msg: [String: Any] = ["id": id, "method": method, "params": params]
        guard let data = try? JSONSerialization.data(withJSONObject: msg),
              let text = String(data: data, encoding: .utf8) else { pending[id] = nil; done?(nil); return }
        task.send(.string(text)) { [weak self] err in
            guard err != nil else { return }
            DispatchQueue.main.async { self?.close() }
        }
    }

    /// Runs JavaScript in the page and returns its (JSON-compatible) value.
    func eval(_ js: String, _ done: ((Any?) -> Void)? = nil) {
        send("Runtime.evaluate", ["expression": js, "returnByValue": true]) { res in
            done?((res?["result"] as? [String: Any])?["value"])
        }
    }

    private func receive() {
        task?.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .failure:
                    self.close()
                case .success(let message):
                    var text: String?
                    switch message {
                    case .string(let s): text = s
                    case .data(let d): text = String(data: d, encoding: .utf8)
                    @unknown default: text = nil
                    }
                    if let text = text, let d = text.data(using: .utf8),
                       let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                        if let id = obj["id"] as? Int, let cb = self.pending.removeValue(forKey: id) {
                            cb(obj["result"] as? [String: Any])
                        } else if let method = obj["method"] as? String {
                            self.onEvent?(method, obj["params"] as? [String: Any] ?? [:])
                        }
                    }
                    if self.isOpen { self.receive() }
                }
            }
        }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        let waiting = pending
        pending = [:]
        waiting.values.forEach { $0(nil) }
        let cb = onClose
        onClose = nil
        cb?()
    }
}

final class BraveBackend: VideoBackend {
    static let bundleID = "com.brave.Browser"
    static var isInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil }
    /// The page sets this as its title so Orbit can tell its window apart from your own Brave windows.
    static let windowTitle = "Orbit Video Source"

    let name = "Brave"
    private let port = 9335
    private weak var owner: YouTubeVideo?
    private var process: Process?
    private var page: CDPClient?
    private var browser: CDPClient?
    private var attempts = 0
    private var stopped = false
    private var pendingLoad: (String, Double, Bool)?
    private var viewport = NSSize(width: 800, height: 450)
    private var chromeTop: CGFloat = 80          // tab strip + toolbar height above the page
    private var dpr: CGFloat = 2
    private(set) var lastError: String?
    /// Plain-English progress for the diagnostics.
    private(set) var stage = "starting"

    var isReady: Bool { page?.isOpen == true }

    var windowMatcher: ((SCWindow) -> Bool)? {
        guard isReady else { return nil }
        let pid = process?.processIdentifier
        return { w in
            if let pid = pid, w.owningApplication?.processID == pid, w.frame.width > 200 { return true }
            return w.owningApplication?.bundleIdentifier == BraveBackend.bundleID && (w.title ?? "") == BraveBackend.windowTitle
        }
    }

    /// The whole Brave window at its real size; Orbit then cuts away the tabs and toolbar itself.
    /// Changes only if *you* resize the window.
    var captureGeometry: (size: (Int, Int), sourceRect: CGRect?)? {
        guard isReady else { return nil }
        let real = owner?.capture.windowSize ?? .zero
        let whole = real.width > 0 ? real : NSSize(width: viewport.width, height: viewport.height + chromeTop)
        return (WindowFrameCapture.outputSize(points: whole, scale: dpr), nil)
    }

    /// The video picture's box inside the captured window: below Brave's tabs/toolbar (window height
    /// minus page height, both measured), and inside the page where the video actually is.
    var pictureArea: CGRect {
        let win = owner?.capture.windowSize ?? .zero
        guard win.width > 0, win.height > 0, viewport.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let top = max(0, win.height - viewport.height)          // toolbar sits above the page
        let left = max(0, (win.width - viewport.width) / 2)
        let r = CGRect(x: (left + videoBox.minX) / win.width, y: (top + videoBox.minY) / win.height,
                       width: videoBox.width / win.width, height: videoBox.height / win.height)
        let clipped = r.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return (clipped.isNull || clipped.width < 0.1 || clipped.height < 0.1) ? CGRect(x: 0, y: 0, width: 1, height: 1) : clipped
    }
    /// Where the video picture is inside the page (CSS points).
    private var videoBox = CGRect(x: 0, y: 0, width: 800, height: 450)

    /// Orbit never moves or resizes the Brave window (that's what made the ASCII jump); the H preview
    /// is drawn by Orbit instead.
    func setVisible(_ show: Bool) {}

    func start(owner: YouTubeVideo) {
        self.owner = owner
        stopped = false
        // Always start a fresh copy so the current settings (window spot, media keys…) apply:
        // close one left over from before, then launch.
        probe { [weak self] alive in
            guard let self = self, !self.stopped else { return }
            let go = { [weak self] in
                guard let self = self, !self.stopped else { return }
                self.launch()
                self.attempts = 0
                self.connect()
            }
            if alive { self.closeLeftover { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: go) } } else { go() }
        }
    }

    private func closeLeftover(_ then: @escaping () -> Void) {
        guard let url = URL(string: "http://127.0.0.1:\(port)/json/version") else { then(); return }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            DispatchQueue.main.async {
                if let data = data,
                   let v = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                   let ws = (v["webSocketDebuggerUrl"] as? String).flatMap({ URL(string: $0) }) {
                    let c = CDPClient(url: ws)
                    c.send("Browser.close") { _ in c.close() }
                }
                then()
            }
        }.resume()
    }

    private var profileDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Orbit/BraveWindow", isDirectory: true)
    }

    private func launch() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: BraveBackend.bundleID) else {
            lastError = "Brave isn't installed"; return
        }
        try? FileManager.default.createDirectory(at: profileDir, withIntermediateDirectories: true)
        // Bottom-left corner of the screen Orbit is on, placed once at launch.
        let f = Displays.target.visibleFrame
        let primaryH = NSScreen.screens.first?.frame.height ?? f.height
        let w = 800, h = 540
        let left = Int(f.minX) + 16
        let top = Int(primaryH - f.minY) - h - 16
        let p = Process()
        p.executableURL = app.appendingPathComponent("Contents/MacOS/Brave Browser")
        p.arguments = [
            "--user-data-dir=\(profileDir.path)",            // separate from your own Brave
            "--remote-debugging-port=\(port)",                // Orbit's control line (this Mac only)
            "--remote-allow-origins=*",
            "--no-first-run", "--no-default-browser-check",
            "--disable-backgrounding-occluded-windows",       // keep playing while covered
            "--disable-renderer-backgrounding",
            "--disable-background-timer-throttling",
            "--autoplay-policy=no-user-gesture-required",
            "--mute-audio",                                   // the sound comes from Spotify
            // Don't register as macOS "Now Playing": the play/pause key must keep going to Spotify.
            "--disable-features=HardwareMediaKeyHandling,MediaSessionService,GlobalMediaControls",
            "--window-size=\(w),\(h)",
            "--window-position=\(left),\(top)",
            "--app=about:blank",
        ]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        stage = "opening Brave"
        do { try p.run(); process = p } catch { lastError = "Couldn't open Brave: \(error.localizedDescription)" }
    }

    private func probe(_ done: @escaping (Bool) -> Void) {
        guard let url = URL(string: "http://127.0.0.1:\(port)/json/version") else { done(false); return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 0.8
        URLSession.shared.dataTask(with: req) { data, _, _ in
            DispatchQueue.main.async { done(data != nil) }
        }.resume()
    }

    private func connect() {
        guard !stopped else { return }
        attempts += 1
        guard attempts < 60 else { lastError = lastError ?? "Brave didn't open its control connection"; return }
        let retry = { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.connect() }
        }
        guard let listURL = URL(string: "http://127.0.0.1:\(port)/json/list"),
              let versionURL = URL(string: "http://127.0.0.1:\(port)/json/version") else { return }
        URLSession.shared.dataTask(with: versionURL) { vdata, _, verr in
            URLSession.shared.dataTask(with: listURL) { ldata, _, _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, !self.stopped else { return }
                    guard let vdata = vdata, let ldata = ldata,
                          let version = (try? JSONSerialization.jsonObject(with: vdata)) as? [String: Any],
                          let list = (try? JSONSerialization.jsonObject(with: ldata)) as? [[String: Any]],
                          let bws = (version["webSocketDebuggerUrl"] as? String).flatMap({ URL(string: $0) }),
                          let target = BraveBackend.pickPage(list),
                          let pws = (target["webSocketDebuggerUrl"] as? String).flatMap({ URL(string: $0) }) else {
                        self.stage = "waiting for Brave (try \(self.attempts))" + (verr.map { ": \($0.localizedDescription)" } ?? "")
                        retry(); return
                    }
                    self.browser = CDPClient(url: bws)
                    let pageClient = CDPClient(url: pws)
                    pageClient.onClose = { [weak self] in self?.connectionLost() }
                    self.page = pageClient
                    self.lastError = nil
                    self.stage = "connected"
                    if let l = self.pendingLoad { self.pendingLoad = nil; self.load(id: l.0, at: l.1, play: l.2) }
                }
            }.resume()
        }.resume()
    }

    /// Prefer the page already showing YouTube, else the blank page Orbit opened.
    static func pickPage(_ list: [[String: Any]]) -> [String: Any]? {
        let pages = list.filter { ($0["type"] as? String) == "page" }
        return pages.first { (($0["url"] as? String) ?? "").contains("youtube.com") }
            ?? pages.first { ($0["url"] as? String) == "about:blank" }
            ?? pages.first
    }

    private func connectionLost() {
        guard !stopped else { return }
        page = nil
        browser?.close()
        browser = nil
        process = nil
        owner?.captureGeometryChanged()
        stage = "Brave was closed: reopening"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self = self, !self.stopped else { return }
            self.start(owner: self.owner ?? YouTubeVideo.shared)
        }
    }

    func shutdown() {
        stopped = true
        browser?.send("Browser.close")
        let p = process
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if p?.isRunning == true { p?.terminate() } }
        page?.onClose = nil
        page?.close()
        page = nil
        browser = nil
        process = nil
    }

    func load(id: String, at: Double, play: Bool) {
        guard isReady else { pendingLoad = (id, at, play); return }
        let url = "https://www.youtube.com/watch?v=\(id)&t=\(max(0, Int(at)))s"
        page?.send("Page.navigate", ["url": url])
        if !play { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.pause() } }
    }

    private static let videoJS = "(document.querySelector('#movie_player video')||document.querySelector('video'))"
    func play() { page?.eval("(function(){var v=\(BraveBackend.videoJS); if(v){v.play();}})()") }
    func pause() { page?.eval("(function(){var v=\(BraveBackend.videoJS); if(v){v.pause();}})()") }
    func seek(_ t: Double) {
        page?.eval(String(format: "(function(){var v=%@; if(v){v.currentTime=%.2f;}})()", BraveBackend.videoJS, t))
    }

    func poll(_ done: @escaping (VideoPlayerState?) -> Void) {
        guard let page = page, page.isOpen else { done(nil); return }
        page.eval(BraveBackend.statusJS) { [weak self] value in
            guard let str = value as? String, let data = str.data(using: .utf8),
                  let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  (o["ready"] as? Bool) == true else { done(nil); return }
            if let self = self {
                self.stage = "playing in Brave"
                let iw = CGFloat(o["iw"] as? Double ?? 800), ih = CGFloat(o["ih"] as? Double ?? 450)
                let oh = CGFloat(o["oh"] as? Double ?? Double(ih + 80))
                let newDPR = CGFloat(o["dpr"] as? Double ?? 2)
                let newTop = max(0, oh - ih)
                let box = CGRect(x: CGFloat(o["bx"] as? Double ?? 0), y: CGFloat(o["by"] as? Double ?? 0),
                                 width: CGFloat(o["bw"] as? Double ?? Double(iw)), height: CGFloat(o["bh"] as? Double ?? Double(ih)))
                if abs(box.minX - self.videoBox.minX) > 1 || abs(box.minY - self.videoBox.minY) > 1
                    || abs(box.width - self.videoBox.width) > 1 || abs(box.height - self.videoBox.height) > 1 {
                    self.videoBox = box
                }
                // Re-aim the capture only for a real change (you resized the window, or a new screen).
                if abs(iw - self.viewport.width) > 2 || abs(ih - self.viewport.height) > 2
                    || abs(newTop - self.chromeTop) > 2 || newDPR != self.dpr {
                    self.viewport = NSSize(width: iw, height: ih)
                    self.chromeTop = newTop
                    self.dpr = newDPR
                    self.owner?.captureGeometryChanged()
                }
            }
            var s = VideoPlayerState()
            s.ready = (o["rs"] as? Int ?? 0) >= 2
            let paused = o["paused"] as? Bool ?? true
            s.ended = o["ended"] as? Bool ?? false
            s.playing = !paused && !s.ended
            s.buffering = (o["rs"] as? Int ?? 0) < 3 && !paused
            s.time = o["t"] as? Double ?? 0
            s.duration = o["d"] as? Double ?? 0
            s.ad = o["ad"] as? Bool
            s.videoID = o["id"] as? String
            done(s)
        }
    }

    /// Names the window, shows only the video (captions, titles, recommendations, overlays hidden), then reports.
    private static let statusJS = """
    (function(){
      try {
        if (document.title !== '\(BraveBackend.windowTitle)') document.title = '\(BraveBackend.windowTitle)';
        if (!document.getElementById('orbit-style-2') && document.documentElement) {
          var st = document.createElement('style'); st.id = 'orbit-style-2';
          st.textContent = 'html,body{overflow:hidden!important;background:#000!important}' +
            'body *{visibility:hidden!important}' +
            'ytd-app,ytd-page-manager,ytd-watch-flexy,ytd-watch-grid,#columns,#primary,#primary-inner,#player,#player-container-outer,#player-container-inner,#player-container,#full-bleed-container,ytd-player,#container.ytd-player,#movie_player,.html5-video-player,.html5-video-container{contain:none!important;transform:none!important;filter:none!important}' +
            '#movie_player,.html5-video-player{position:fixed!important;left:0!important;top:0!important;width:100vw!important;height:100vh!important;z-index:2147483646!important;background:#000!important}' +
            '#movie_player video,video.html5-main-video{visibility:visible!important;position:fixed!important;left:0!important;top:0!important;width:100vw!important;height:100vh!important;max-width:none!important;max-height:none!important;object-fit:contain!important;transform:none!important;z-index:2147483647!important}';
          document.documentElement.appendChild(st);
        }
        var mp = document.querySelector('#movie_player');
        if (mp && mp.unloadModule) { try { mp.unloadModule('captions'); mp.unloadModule('cc'); } catch(e) {} }
        var ad = \(adSkipperJS);
        var v = \(BraveBackend.videoJS);
        if (!v) return JSON.stringify({ready:false});
        var W = innerWidth, H = innerHeight, bx = 0, by = 0, bw = W, bh = H;
        if (v.videoWidth > 0 && v.videoHeight > 0) {               // the picture inside "contain" fit
          var k = Math.min(W / v.videoWidth, H / v.videoHeight);
          bw = v.videoWidth * k; bh = v.videoHeight * k; bx = (W - bw) / 2; by = (H - bh) / 2;
        }
        return JSON.stringify({ready:true, ad:ad, t:v.currentTime||0, d:(isFinite(v.duration)?v.duration:0),
          paused:v.paused, ended:v.ended, rs:v.readyState, id:(new URLSearchParams(location.search).get('v')||''),
          iw:W, ih:H, oh:outerHeight, dpr:devicePixelRatio, bx:bx, by:by, bw:bw, bh:bh});
      } catch(e) { return JSON.stringify({ready:false}); }
    })()
    """
}

// MARK: - Controller (finding, loading and syncing the video)

final class YouTubeVideo: NSObject, ObservableObject {
    static let shared = YouTubeVideo()

    enum Status: Equatable {
        case idle, noKey, searching, notFound, loading, live, ad, waiting, ended
        case blocked(Int)
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var videoID: String?
    @Published private(set) var videoTitle = ""
    @Published private(set) var isLive = false
    @Published private(set) var offset: Double = 0
    @Published private(set) var sourceName = ""
    /// When the current video went live (drives the decode-in effect).
    private(set) var liveSince: Double = 0

    /// Where the picture is inside each captured frame (x0, y0, x1, y1).
    var pictureArea: SIMD4<Float> {
        let r = backend?.pictureArea ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        return SIMD4<Float>(Float(r.minX), Float(r.minY), Float(r.maxX), Float(r.maxY))
    }

    let capture = WindowFrameCapture()

    private var backend: VideoBackend?
    private var previewSub: AnyCancellable?
    private var sourceSub: AnyCancellable?
    private var users = 0
    private var timer: Timer?
    private var trackKey = ""
    private var candidates: [YTItem] = []
    private var candidateIndex = 0
    private var lastSeek: Double = 0
    private var lastVideoTime: Double = -1
    private var stuckSince: Double?
    private var captureError: String?
    private var captureFailedAt: Double = 0
    private var geometryDirty = false
    private var playerErrors: [String] = []
    private var adsSkipped = 0
    private var wasAd = false

    private static let offsetsKey = "ytOffsets"

    override init() {
        super.init()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { [weak self] _ in self?.backend?.shutdown() }
    }

    /// Plain-English diagnostics for Settings.
    var debugLines: [String] {
        var out: [String] = []
        if users > 0 {
            var src = "Source: " + sourceName
            if let b = backend as? BraveBackend {
                src += " · " + b.stage
                if let e = b.lastError { src += " · " + e }
            }
            out.append(src)
        }
        if !YouTubeFinder.lastSeen.isEmpty { out.append("Last search saw (score, title):"); out += YouTubeFinder.lastSeen }
        if !candidates.isEmpty { out.append("Trying video \(candidateIndex + 1) of \(candidates.count)") }
        if !playerErrors.isEmpty { out.append("Player errors: " + playerErrors.joined(separator: ", ")) }
        if adsSkipped > 0 { out.append("Ads skipped or fast-forwarded: \(adsSkipped)") }
        if users > 0 {
            out.append("Capture: " + (capture.running ? "on" : "off") + ", frames received \(capture.frameCount)"
                       + (captureError.map { " · \($0)" } ?? ""))
        }
        return out
    }

    // Several views (desktop stage + full screen) can show this style; keep one player alive.
    func acquire() {
        users += 1
        if users == 1 { activate() }
    }

    func relinquish() {
        users = max(0, users - 1)
        if users == 0 { deactivate() }
    }

    // MARK: Public controls

    func nudge(_ delta: Double) {
        offset = max(-120, min(120, ((offset + delta) * 10).rounded() / 10))
        saveOffset()
        lastSeek = 0
    }

    func resetOffset() {
        offset = 0
        saveOffset()
        lastSeek = 0
    }

    func tryNext() {
        guard !candidates.isEmpty else { return }
        load((candidateIndex + 1) % candidates.count)
    }

    func openOnYouTube() {
        guard let id = videoID, let url = URL(string: "https://www.youtube.com/watch?v=\(id)") else { return }
        NSWorkspace.shared.open(url)
    }

    var note: String? {
        switch status {
        case .idle, .live: return nil
        case .noKey: return "music video · add a free YouTube API key in Orbit Settings → Music Video"
        case .searching: return "finding the music video…"
        case .notFound: return "no official music video found on YouTube · showing the cover"
        case .blocked(let code): return "YouTube won't play this video here (error \(code)) · showing the cover"
        case .loading: return "loading the video…"
        case .ad: return "skipping a YouTube ad…"
        case .waiting: return "video starts in a moment"
        case .ended: return "the video has ended · showing the cover"
        case .failed(let m): return m
        }
    }

    var statusText: String {
        if users == 0 { return "Off (runs while this style is showing)" }
        switch status {
        case .live: return isLive ? "Playing" : "Starting…"
        default: return note ?? "Waiting for Spotify"
        }
    }

    // MARK: Lifecycle

    private func makeBackend() -> VideoBackend {
        if Settings.shared.videoSource == 0 && BraveBackend.isInstalled { return BraveBackend() }
        return BuiltInBackend()
    }

    private var activatedAt: Double = 0

    private func activate() {
        activatedAt = Date().timeIntervalSinceReferenceDate
        let b = makeBackend()
        backend = b
        sourceName = b.name + ((Settings.shared.videoSource == 0 && !(b is BraveBackend)) ? " (Brave not found)" : "")
        b.start(owner: self)
        trackKey = ""
        captureError = nil
        adsSkipped = 0
        sourceSub = Settings.shared.$videoSource.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.restart() }
        }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func deactivate() {
        previewSub = nil
        sourceSub = nil
        timer?.invalidate()
        timer = nil
        capture.stop()
        backend?.shutdown()
        backend = nil
        isLive = false
        videoID = nil
        videoTitle = ""
        status = .idle
    }

    /// Switch video source (Brave ↔ built-in) without leaving the style.
    private func restart() {
        guard users > 0 else { return }
        deactivate()
        activate()
    }

    /// The source window moved, resized or appeared: point the capture at the right area again.
    func captureGeometryChanged() {
        geometryDirty = true
    }

    func playerError(_ code: Int) {
        // 2 bad id, 5 can't play, 100 removed, 101/150 embedding blocked → next candidate
        NSLog("Orbit video: player error \(code)")
        playerErrors.append("\(code)")
        if candidateIndex + 1 < candidates.count {
            load(candidateIndex + 1)
        } else {
            status = .blocked(code)
            isLive = false
        }
    }

    // MARK: Loop

    private func tick() {
        guard users > 0, var backend = backend else { return }
        // Brave didn't come up within 20 s: carry on with the built-in player instead.
        if let brave = backend as? BraveBackend, !brave.isReady,
           Date().timeIntervalSinceReferenceDate - activatedAt > 20 {
            let reason = brave.lastError ?? brave.stage
            brave.shutdown()
            let builtIn = BuiltInBackend()
            self.backend = builtIn
            backend = builtIn
            sourceName = "Built-in player (Brave didn't start: \(reason))"
            builtIn.start(owner: self)
            trackKey = ""
            return
        }
        guard let track = Player.shared.track else {
            if status != .idle { status = .idle }
            updateLive()
            return
        }
        let key = YouTubeFinder.key(for: track)
        let hasKey = !Settings.shared.youtubeKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if key != trackKey || (status == .noKey && hasKey) {
            trackKey = key
            newTrack(track)
            return
        }
        // Capture: start once the source window exists; re-aim when it moves or resizes.
        if captureError != nil && Date().timeIntervalSinceReferenceDate - captureFailedAt > 5 { captureError = nil }
        if !capture.running && captureError == nil, let match = backend.windowMatcher, let geo = backend.captureGeometry {
            geometryDirty = false
            capture.start(match: match, size: geo.size, sourceRect: geo.sourceRect) { [weak self] err in
                self?.captureError = err
                self?.captureFailedAt = Date().timeIntervalSinceReferenceDate
                if err == nil { self?.captureGeometryChanged() }
                if let err = err, !err.contains("yet") { self?.status = .failed(err) }
            }
        } else if geometryDirty, capture.running, let geo = backend.captureGeometry {
            geometryDirty = false
            capture.update(size: geo.size, sourceRect: geo.sourceRect)
        }
        if videoID != nil && backend.isReady {
            backend.poll { [weak self] state in
                guard let self = self, let state = state else { return }
                self.sync(state)
            }
        }
        updateLive()
    }

    private func newTrack(_ track: TrackInfo) {
        isLive = false
        videoID = nil
        videoTitle = ""
        candidates = []
        candidateIndex = 0
        playerErrors = []
        capture.clearFrame()
        offset = (UserDefaults.standard.dictionary(forKey: YouTubeVideo.offsetsKey) as? [String: Double])?[trackKey] ?? 0
        backend?.pause()

        if let cached = YouTubeFinder.cached(trackKey) {
            YouTubeFinder.lastSeen = cached.map { "(saved) \($0.title)" }
            candidates = cached
            load(0)
            return
        }
        let apiKey = Settings.shared.youtubeKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else { status = .noKey; return }
        status = .searching
        let k = trackKey
        YouTubeFinder.search(track: track, apiKey: apiKey) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.trackKey == k, self.users > 0 else { return }
                switch result {
                case .success(let items):
                    if items.isEmpty {
                        self.status = .notFound
                    } else {
                        YouTubeFinder.store(k, items)
                        self.candidates = items
                        self.load(0)
                    }
                case .failure(let e):
                    self.status = .failed(e.message)
                }
            }
        }
    }

    private func load(_ i: Int) {
        guard i < candidates.count else { status = .notFound; return }
        let item = candidates[i]
        // Video ids are [A-Za-z0-9_-]; never put anything else into a page or URL.
        guard item.id.range(of: "^[A-Za-z0-9_-]{6,20}$", options: .regularExpression) != nil else {
            status = .notFound; return
        }
        candidateIndex = i
        videoID = item.id
        videoTitle = item.title
        status = .loading
        isLive = false
        lastVideoTime = -1
        stuckSince = nil
        lastSeek = Date().timeIntervalSinceReferenceDate
        capture.clearFrame()
        backend?.load(id: item.id, at: max(0, Player.shared.position + offset), play: Player.shared.isPlaying)
    }

    private func sync(_ s: VideoPlayerState) {
        guard let backend = backend, let id = videoID else { return }
        let now = Date().timeIntervalSinceReferenceDate
        let playing = Player.shared.isPlaying
        let want = Player.shared.position + offset

        // YouTube autoplay wandered off to another video: bring ours back.
        if let shown = s.videoID, !shown.isEmpty, shown != id, now - lastSeek > 3 {
            lastSeek = now
            backend.load(id: id, at: max(0, want), play: playing)
            return
        }

        // Ads: the source sees YouTube's own ad marker and is already skipping / fast-forwarding.
        if s.ad == true {
            if !wasAd { adsSkipped += 1; wasAd = true }
            status = .ad
            return
        }
        wasAd = false
        // Sources that can't see the marker: "playing" but the video clock doesn't move = an ad.
        if s.ad == nil {
            if s.playing && playing {
                if abs(s.time - lastVideoTime) < 0.05 {
                    if stuckSince == nil { stuckSince = now }
                } else {
                    stuckSince = nil
                }
            } else {
                stuckSince = nil
            }
            lastVideoTime = s.time
            if let st = stuckSince, now - st > 1.5 { status = .ad; return }
        }

        if want < 0 {                                   // negative offset: the video hasn't "started" yet
            if s.playing { backend.pause() }
            if abs(s.time) > 0.3 && now - lastSeek > 1 { backend.seek(0); lastSeek = now }
            status = .waiting
            return
        }
        if (s.duration > 1 && want > s.duration - 0.3) || s.ended {
            if s.playing { backend.pause() }
            status = .ended
            return
        }

        if playing {
            if !s.playing && !s.buffering { backend.play() }
            if abs(s.time - want) > 0.45 && now - lastSeek > 1.5 && !s.buffering {
                backend.seek(want); lastSeek = now
            }
        } else {
            if s.playing { backend.pause() }
            if abs(s.time - want) > 0.45 && now - lastSeek > 1.0 {
                backend.seek(want); lastSeek = now
            }
        }
        if s.ready && (s.playing || !playing) { status = .live }
    }

    private func updateLive() {
        let live = status == .live && capture.hasFrame
        if live != isLive {
            isLive = live
            if live { liveSince = Date().timeIntervalSinceReferenceDate }
        }
    }

    private func saveOffset() {
        var all = (UserDefaults.standard.dictionary(forKey: YouTubeVideo.offsetsKey) as? [String: Double]) ?? [:]
        if offset == 0 { all[trackKey] = nil } else { all[trackKey] = offset }
        UserDefaults.standard.set(all, forKey: YouTubeVideo.offsetsKey)
    }
}

// MARK: - Metal renderer (video → ASCII on the GPU)

private struct VideoUniforms {
    var grid: SIMD2<UInt32>
    var cropScale: SIMD2<Float>
    var cropOffset: SIMD2<Float>
    var t: Float
    var kick: Float
    var ringPh: Float
    var ringOn: Float
    var ringGain: Float
    var cutAge: Float
    var cutDur: Float
    var shimmer: Float
    var frameSeed: UInt32
    var pad: UInt32
}

private struct VideoDrawUniforms {
    var cell: SIMD2<Float>
    var pan: SIMD2<Float>
}

final class VideoAsciiRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let compute: MTLComputePipelineState
    private let drawPipeline: MTLRenderPipelineState
    private var textureCache: CVMetalTextureCache?
    private var atlas: MTLTexture?
    private var atlasW = 0, atlasH = 0
    private var states: [MTLTexture] = []
    private var dataTex: MTLTexture?
    private var stateIndex = 0
    private var cols = 0, rows = 0
    private var lastSeq = -1
    private var lastCut: Double = 0
    private var prevGrid: [Float] = []
    private var frameSeed: UInt32 = 1
    /// The part of the frame that is actual picture (x0, y0, x1, y1), after removing black bars.
    private var content = SIMD4<Float>(0, 0, 1, 1)
    private var barCandidate = SIMD4<Float>(0, 0, 1, 1)
    private var barStable = 0
    private var framesSeen = 0
    private var contentFor: Double = -1
    private var pictureArea = SIMD4<Float>(0, 0, 1, 1)

    init?(view: MTKView) {
        guard let dev = view.device ?? MTLCreateSystemDefaultDevice(),
              let q = dev.makeCommandQueue() else { return nil }
        do {
            let lib = try dev.makeLibrary(source: VideoAsciiRenderer.shaderSource, options: nil)
            guard let kfn = lib.makeFunction(name: "video_ascii") else { return nil }
            compute = try dev.makeComputePipelineState(function: kfn)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = lib.makeFunction(name: "vascii_vertex")
            desc.fragmentFunction = lib.makeFunction(name: "vascii_fragment")
            desc.colorAttachments[0].pixelFormat = view.colorPixelFormat
            drawPipeline = try dev.makeRenderPipelineState(descriptor: desc)
        } catch {
            NSLog("Orbit video ASCII: Metal setup failed: \(error)")
            return nil
        }
        device = dev
        queue = q
        super.init()
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &textureCache)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        if let win = view.window, !win.occlusionState.contains(.visible) { return }
        let W = Int(view.drawableSize.width), H = Int(view.drawableSize.height)
        guard W > 16, H > 16 else { return }

        let cw = AsciiRenderer.cellPixels(drawableWidth: W, scale: view.window?.backingScaleFactor ?? 2)
        let chh = Int((Double(cw) * Double(AsciiCover.cellAspect)).rounded())
        if atlas == nil || atlasW != cw || atlasH != chh {
            atlas = VideoAsciiRenderer.makeAtlas(device: device, cellW: cw, cellH: chh)
            atlasW = cw; atlasH = chh
        }
        let c = (W + cw - 1) / cw, r = (H + chh - 1) / chh
        if c != cols || r != rows || states.count != 2 || dataTex == nil {
            cols = c; rows = r
            makeGridTextures(c, r)
        }

        let t = Date().timeIntervalSinceReferenceDate
        let engine = AsciiEngine.shared
        engine.tick(t: t)
        let yt = YouTubeVideo.shared
        guard let fr = yt.capture.frame(), let cache = textureCache,
              let atlas = atlas, let dataTex = dataTex, states.count == 2 else { return }
        let pb = fr.0, seq = fr.1
        let area = yt.pictureArea
        if yt.liveSince != contentFor || area != pictureArea {   // new video or window: start from its picture area
            contentFor = yt.liveSince
            pictureArea = area
            content = area; barCandidate = area; barStable = 0
        }
        if seq != lastSeq {
            lastSeq = seq
            detectCut(pb, t: t)
            framesSeen += 1
            if framesSeen % 10 == 0 { detectBars(pb) }
        }

        let pw = CVPixelBufferGetWidth(pb), ph = CVPixelBufferGetHeight(pb)
        var cvTex: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, pb, nil, .bgra8Unorm, pw, ph, 0, &cvTex)
        guard let cvt = cvTex, let video = CVMetalTextureGetTexture(cvt) else { return }

        // Fill the screen with the picture (black bars removed, then cropped to the screen's shape).
        let rw = content.z - content.x, rh = content.w - content.y
        let va = (rw * Float(pw)) / max(1, rh * Float(ph)), sa = Float(W) / Float(H)
        var cropScale = SIMD2<Float>(rw, rh)
        if sa > va { cropScale.y = rh * va / sa } else { cropScale.x = rw * sa / va }
        let cropOffset = SIMD2<Float>(content.x + (rw - cropScale.x) * 0.5, content.y + (rh - cropScale.y) * 0.5)

        // Beat ring, kick, shimmer (same feel as ASCII Art).
        let playing = Player.shared.isPlaying
        let bd = BeatDetector.shared
        let since = bd.sinceBeat(t)
        let period = engine.period
        let kick: Float = 0            // beat brightness pulse removed (by request)
        let ph01 = Float(min(1, since / period))
        let ringOn: Float = 0          // beat light ring removed (by request)

        // Scene cut → quick scramble; new video going live → longer decode-in.
        var cutAge = Float(t - lastCut), cutDur: Float = 0.5
        let sinceLive = Float(t - yt.liveSince)
        if sinceLive < 1.2 && sinceLive < cutAge { cutAge = sinceLive; cutDur = 1.2 }

        frameSeed = frameSeed &+ 1
        var u = VideoUniforms(grid: SIMD2<UInt32>(UInt32(c), UInt32(r)), cropScale: cropScale, cropOffset: cropOffset,
                              t: Float(t.truncatingRemainder(dividingBy: 10_000)), kick: kick, ringPh: ph01,
                              ringOn: ringOn, ringGain: min(1.2, 0.6 + bd.lastStrength), cutAge: cutAge,
                              cutDur: cutDur, shimmer: playing ? 0.004 : 0.0015, frameSeed: frameSeed, pad: 0)

        guard let rpd = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cb = queue.makeCommandBuffer(), let ce = cb.makeComputeCommandEncoder() else { return }
        let prev = states[stateIndex], next = states[1 - stateIndex]
        ce.setComputePipelineState(compute)
        ce.setTexture(video, index: 0)
        ce.setTexture(prev, index: 1)
        ce.setTexture(next, index: 2)
        ce.setTexture(dataTex, index: 3)
        ce.setBytes(&u, length: MemoryLayout<VideoUniforms>.stride, index: 0)
        let tg = MTLSize(width: 8, height: 8, depth: 1)
        ce.dispatchThreadgroups(MTLSize(width: (c + 7) / 8, height: (r + 7) / 8, depth: 1), threadsPerThreadgroup: tg)
        ce.endEncoding()
        stateIndex = 1 - stateIndex

        guard let enc = cb.makeRenderCommandEncoder(descriptor: rpd) else { return }
        var du = VideoDrawUniforms(cell: SIMD2<Float>(Float(cw), Float(chh)), pan: .zero)
        enc.setRenderPipelineState(drawPipeline)
        enc.setFragmentTexture(dataTex, index: 0)
        enc.setFragmentTexture(atlas, index: 1)
        enc.setFragmentBytes(&du, length: MemoryLayout<VideoDrawUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cb.addCompletedHandler { _ in _ = cvt }      // keep the video frame alive until the GPU is done
        cb.present(drawable)
        cb.commit()
    }

    private func makeGridTextures(_ c: Int, _ r: Int) {
        let sd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: c, height: r, mipmapped: false)
        sd.usage = [.shaderRead, .shaderWrite]
        states = (0..<2).compactMap { _ in device.makeTexture(descriptor: sd) }
        let zeros = [UInt16](repeating: 0, count: c * r * 4)
        for s in states {
            zeros.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    s.replace(region: MTLRegionMake2D(0, 0, c, r), mipmapLevel: 0, withBytes: base, bytesPerRow: c * 8)
                }
            }
        }
        let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: c, height: r, mipmapped: false)
        dd.usage = [.shaderRead, .shaderWrite]
        dataTex = device.makeTexture(descriptor: dd)
        stateIndex = 0
    }

    /// Compares a coarse 16×9 brightness grid with the last frame to spot hard cuts.
    private func detectCut(_ pb: CVPixelBuffer, t: Double) {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        guard w > 16, h > 9 else { return }
        var grid = [Float](repeating: 0, count: 16 * 9)
        let p = base.assumingMemoryBound(to: UInt8.self)
        for gy in 0..<9 {
            for gx in 0..<16 {
                let x = (gx * 2 + 1) * w / 32, y = (gy * 2 + 1) * h / 18
                let o = y * bpr + x * 4                                   // BGRA
                grid[gy * 16 + gx] = (0.0722 * Float(p[o]) + 0.7152 * Float(p[o + 1]) + 0.2126 * Float(p[o + 2])) / 255
            }
        }
        if prevGrid.count == grid.count {
            var diff: Float = 0
            for i in 0..<grid.count { diff += abs(grid[i] - prevGrid[i]) }
            diff /= Float(grid.count)
            if diff > 0.2 && t - lastCut > 0.4 { lastCut = t }
        }
        prevGrid = grid
    }

    /// Finds letterbox (top/bottom) and pillarbox (left/right) black bars. Bars must be roughly
    /// symmetric and stay put for ~1 s, so dark scenes don't get cropped by mistake.
    private func detectBars(_ pb: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        guard w > 64, h > 64 else { return }
        let p = base.assumingMemoryBound(to: UInt8.self)
        func lum(_ x: Int, _ y: Int) -> Float {
            let o = y * bpr + x * 4
            return (0.0722 * Float(p[o]) + 0.7152 * Float(p[o + 1]) + 0.2126 * Float(p[o + 2])) / 255
        }
        let samples = 40, threshold: Float = 0.06
        func rowLit(_ y: Int) -> Bool {
            for i in 0..<samples where lum((i * 2 + 1) * w / (samples * 2), y) > threshold { return true }
            return false
        }
        func colLit(_ x: Int, _ y0: Int, _ y1: Int) -> Bool {
            for i in 0..<samples {
                let y = y0 + (i * 2 + 1) * max(1, y1 - y0) / (samples * 2)
                if lum(x, min(h - 1, y)) > threshold { return true }
            }
            return false
        }
        // Search only inside the picture area (e.g. below Brave's toolbar).
        let ax0 = Int(pictureArea.x * Float(w)), ay0 = Int(pictureArea.y * Float(h))
        let ax1 = max(ax0 + 32, min(w - 1, Int(pictureArea.z * Float(w)) - 1))
        let ay1 = max(ay0 + 32, min(h - 1, Int(pictureArea.w * Float(h)) - 1))
        let midY = (ay0 + ay1) / 2, midX = (ax0 + ax1) / 2
        var top = ay0, bottom = ay1
        while top < midY && !rowLit(top) { top += 2 }
        while bottom > midY && !rowLit(bottom) { bottom -= 2 }
        var left = ax0, right = ax1
        while left < midX && !colLit(left, top, bottom) { left += 2 }
        while right > midX && !colLit(right, top, bottom) { right -= 2 }
        // Only symmetric bars count, and only if a decent picture is left.
        let fh = Float(h), fw = Float(w)
        let ah = Float(ay1 - ay0), aw = Float(ax1 - ax0)
        var cand = pictureArea
        if abs(Float(top - ay0) - Float(ay1 - bottom)) < ah * 0.04 && Float(bottom - top) > ah * 0.35 {
            cand.y = Float(top) / fh + 0.004
            cand.w = Float(bottom + 1) / fh - 0.004
        }
        if abs(Float(left - ax0) - Float(ax1 - right)) < aw * 0.04 && Float(right - left) > aw * 0.35 {
            cand.x = Float(left) / fw + 0.004
            cand.z = Float(right + 1) / fw - 0.004
        }
        let d = cand - barCandidate
        if max(max(abs(d.x), abs(d.y)), max(abs(d.z), abs(d.w))) < 0.01 { barStable += 1 } else { barCandidate = cand; barStable = 1 }
        // Only change the crop after ~2 s of agreement, and only for a real difference: no jumping around.
        let c = barCandidate - content
        if barStable >= 6 && max(max(abs(c.x), abs(c.y)), max(abs(c.z), abs(c.w))) > 0.02 { content = barCandidate }
    }

    private static func makeAtlas(device: MTLDevice, cellW: Int, cellH: Int) -> MTLTexture? {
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

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VideoU {
        uint2 grid; float2 cropScale; float2 cropOffset;
        float t; float kick; float ringPh; float ringOn; float ringGain; float cutAge; float cutDur; float shimmer;
        uint frameSeed; uint pad;
    };
    struct DrawU { float2 cell; float2 pan; };
    struct VOut { float4 pos [[position]]; };

    constexpr sampler vsamp(filter::linear, address::clamp_to_edge, coord::normalized);
    constant uint BRIGHT[6] = {7u, 8u, 9u, 10u, 11u, 12u};
    constant uint SCRAMBLE[7] = {10u, 13u, 7u, 14u, 15u, 6u, 8u};

    static float lumOf(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }
    static float lumAt(texture2d<float> v, float2 uv) { return lumOf(v.sample(vsamp, uv).rgb); }
    static float hash3(uint2 p, uint s) {
        uint h = p.x * 374761393u + p.y * 668265263u + s * 2246822519u;
        h = (h ^ (h >> 13u)) * 1274126177u;
        h ^= h >> 16u;
        return float(h & 0xffffffu) / 16777216.0;
    }
    constant uint RAMP[9] = {16u, 18u, 2u, 6u, 14u, 15u, 8u, 7u, 9u};
    // Edge direction to one of 8 strokes: dash, underscore, tilde, backslash, ), bar, (, slash
    static uint strokeFor(float gx, float gy) {
        float a = atan2(gy, gx) * 57.29578 + 90.0;
        a = fmod(a + 360.0, 180.0);
        if (a < 15.0 || a >= 165.0) return (gy < 0.0 && length(float2(gx, gy)) * 60.0 > 0.9) ? 19u : 2u;
        if (a < 30.0 || a >= 150.0) return 26u;
        if (a < 62.0) return 5u;
        if (a < 80.0) return 21u;
        if (a < 100.0) return 3u;
        if (a < 118.0) return 20u;
        return 4u;
    }

    kernel void video_ascii(texture2d<float> video [[texture(0)]],
                            texture2d<float, access::read> prevState [[texture(1)]],
                            texture2d<float, access::write> state [[texture(2)]],
                            texture2d<float, access::write> outData [[texture(3)]],
                            constant VideoU& u [[buffer(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= u.grid.x || gid.y >= u.grid.y) return;
        float2 cell = u.cropScale / float2(u.grid);
        float2 uv = u.cropOffset + (float2(gid) + 0.5) * cell;
        float3 c = (video.sample(vsamp, uv + cell * float2(-0.25, -0.25)).rgb +
                    video.sample(vsamp, uv + cell * float2( 0.25, -0.25)).rgb +
                    video.sample(vsamp, uv + cell * float2(-0.25,  0.25)).rgb +
                    video.sample(vsamp, uv + cell * float2( 0.25,  0.25)).rgb) * 0.25;
        float l = lumOf(c);

        float gx = (lumAt(video, uv + float2(cell.x, 0.0)) - lumAt(video, uv - float2(cell.x, 0.0))) / 10.0;
        float gy = (lumAt(video, uv + float2(0.0, cell.y)) - lumAt(video, uv - float2(0.0, cell.y))) / 18.0;
        float m = length(float2(gx, gy)) * 60.0;
        float sgx = (lumAt(video, uv + float2(cell.x * 3.0, 0.0)) - lumAt(video, uv - float2(cell.x * 3.0, 0.0))) / 30.0;
        float sgy = (lumAt(video, uv + float2(0.0, cell.y * 3.0)) - lumAt(video, uv - float2(0.0, cell.y * 3.0))) / 54.0;
        float sm = length(float2(sgx, sgy)) * 60.0;

        uint g;
        if (l < 0.03) g = 0u;
        else if (l < 0.08) g = ((gid.x + gid.y) & 1u) ? 1u : 0u;
        else if (l > 0.85) g = BRIGHT[(gid.x * 7u + gid.y * 13u) % 6u];
        else if (m > 0.35) g = strokeFor(gx, gy);
        else if (sm > 0.08) g = strokeFor(sgx, sgy);
        else {
            // Flat area: brightness ramp, lightly dithered so steps don't band.
            float dither = float((gid.x * 3u + gid.y * 5u) % 4u) / 4.0 - 0.375;
            float pos = (sqrt(l) - 0.22) / 0.68 * 9.0 + dither;
            g = RAMP[uint(clamp(pos, 0.0, 8.0))];
        }

        // Flicker control: keep the previous glyph unless this cell really changed.
        float4 prev = prevState.read(gid);
        bool init = prev.w > 0.5;
        float delta = init ? abs(l - prev.x) : 0.0;
        float motion = init ? max(min(1.0, delta * 5.0), prev.z * 0.82) : 0.0;
        float refL = l;
        uint pg = uint(prev.y * 255.0 + 0.5);
        if (init && delta < 0.045 && u.cutAge > u.cutDur) { g = pg; refL = prev.x; }
        state.write(float4(refL, float(g) / 255.0, motion, 1.0), gid);

        // Movement glows and turns dense.
        float br = 0.85 + 0.15 * u.kick + motion * 0.6;
        if (g != 0u && motion > 0.55) g = BRIGHT[(gid.x * 7u + gid.y * 13u + uint(u.t * 8.0)) % 6u];

        // Beat light ring from the centre.
        float2 d = float2(float(gid.x) - float(u.grid.x) * 0.5, (float(gid.y) - float(u.grid.y) * 0.5) * 1.8);
        float dd = length(d);
        float maxR = length(float2(float(u.grid.x), float(u.grid.y) * 1.8)) * 0.5;
        float ring = 0.0;
        if (u.ringOn > 0.5) {
            float q = (dd - u.ringPh * maxR) / 3.2;
            if (abs(q) < 4.0) ring = exp(-q * q) * (1.0 - u.ringPh) * u.ringGain;
        }
        br += ring * 0.9;
        if (g == 0u) { if (ring > 0.35 && l > 0.02) g = 1u; }
        else if (ring > 0.5 && l < 0.8 && g != 1u) g = 6u;

        if (g != 0u && hash3(gid, u.frameSeed) < u.shimmer) g = SCRAMBLE[uint(hash3(gid, u.frameSeed + 7u) * 7.0) % 7u];

        // Scene cut / new video: scramble, then decode left to right.
        if (u.cutAge < u.cutDur) {
            float fx = float(gid.x) / float(u.grid.x);
            float p = (0.15 + hash3(gid, 99u) * 0.45 + fx * 0.4) * u.cutDur;
            if (u.cutAge < p) {
                g = SCRAMBLE[uint(hash3(gid, u.frameSeed + 3u) * 7.0) % 7u];
                br *= 0.35 + 0.65 * (u.cutAge / p);
            }
        }

        if (g == 0u) { outData.write(float4(0.0), gid); return; }
        float mx = max(max(c.r, c.g), max(c.b, 0.004));
        float target = 0.42 + 0.58 * sqrt(l);
        float sc = min(4.0, target / mx);
        float3 col = min(c * sc * br, float3(1.0));
        outData.write(float4(col, float(g) / 255.0), gid);
    }

    vertex VOut vascii_vertex(uint vid [[vertex_id]]) {
        float2 p[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
        VOut o;
        o.pos = float4(p[vid], 0.0, 1.0);
        return o;
    }

    fragment float4 vascii_fragment(VOut in [[stage_in]],
                                    texture2d<float, access::read> data [[texture(0)]],
                                    texture2d<float, access::read> atlas [[texture(1)]],
                                    constant DrawU& u [[buffer(0)]]) {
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

struct VideoAsciiMetalView: NSViewRepresentable {
    final class Holder { var renderer: VideoAsciiRenderer? }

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
        let r = VideoAsciiRenderer(view: v)
        context.coordinator.renderer = r
        v.delegate = r
        return v
    }

    func updateNSView(_ nsView: MTKView, context: Context) {}
}

/// The raw video in a small corner window (full screen only, H). Reads the same frames as the ASCII,
/// so showing or hiding it never touches the ASCII picture.
final class SourcePreviewNSView: NSView {
    private var timer: Timer?
    private var lastSeq = -1

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contentsGravity = .resizeAspect
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func refresh() {
        guard let fr = YouTubeVideo.shared.capture.frame(), fr.1 != lastSeq else { return }
        lastSeq = fr.1
        if let surface = CVPixelBufferGetIOSurface(fr.0)?.takeUnretainedValue() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.contents = surface
            CATransaction.commit()
        }
    }

    deinit { timer?.invalidate() }
}

struct SourcePreview: NSViewRepresentable {
    func makeNSView(context: Context) -> SourcePreviewNSView { SourcePreviewNSView(frame: .zero) }
    func updateNSView(_ nsView: SourcePreviewNSView, context: Context) {}
}

struct VideoAsciiView: View {
    let size: CGSize
    let topInset: CGFloat
    /// The small source preview (H) only appears in Orbit's full screen.
    var fullscreen: Bool = false
    @ObservedObject private var yt = YouTubeVideo.shared
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        let s = max(0.85, min(1.6, size.width / 1440))
        ZStack {
            if yt.isLive {
                Color.black
                VideoAsciiMetalView()
                    .allowsHitTesting(false)
                AsciiHUD(size: size, topInset: topInset)
                    .allowsHitTesting(false)
            } else {
                AsciiArtView(size: size, topInset: topInset)
            }
            if fullscreen && settings.showSourceVideo && yt.isLive {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        SourcePreview()
                            .frame(width: 384 * s, height: 216 * s)
                            .shadow(color: .black.opacity(0.6), radius: 12)
                    }
                }
                .padding(.trailing, 24 * s)
                .padding(.bottom, 48 * s)
                .allowsHitTesting(false)
            }
            if let note = yt.note {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text(note)
                            .font(.system(size: 12 * s, design: .monospaced))
                            .foregroundColor(.white.opacity(0.7))
                            .shadow(color: .black, radius: 3)
                    }
                }
                .padding(.horizontal, 22 * s)
                .padding(.bottom, 18 * s)
                .allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height)
        .onAppear { yt.acquire() }
        .onDisappear { yt.relinquish() }
    }
}

struct VideoSettingsSection: View {
    @ObservedObject var settings = Settings.shared
    @ObservedObject var yt = YouTubeVideo.shared

    var body: some View {
        Section("Music Video (ASCII), experimental") {
            if settings.style != .video {
                Button("Switch to Music Video") { settings.style = .video }
            }
            Text("Finds the song's official music video on YouTube, plays it silently out of sight, and redraws it as live ASCII in sync with Spotify. Shows the album cover when there's no video.")
                .font(.caption).foregroundColor(.secondary)
            HStack {
                SecureField("YouTube API key", text: $settings.youtubeKey)
                Button("Get a free key") {
                    if let url = URL(string: "https://console.cloud.google.com/apis/library/youtube.googleapis.com") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            Picker("Video source", selection: $settings.videoSource) {
                Text(BraveBackend.isInstalled ? "Brave (blocks ads)" : "Brave (not installed)").tag(0)
                Text("Built-in player").tag(1)
            }
            Text("Brave mode opens a separate, private Brave window just for Orbit (bottom-left; it never touches your own Brave). Move it anywhere or cover it; Orbit won't move it. Both sources skip and fast-forward any ad that gets through.")
                .font(.caption).foregroundColor(.secondary)
            Toggle("Small preview of the real video in full screen (press H)", isOn: $settings.showSourceVideo)
            LabeledContent("Status", value: yt.statusText)
            if !yt.videoTitle.isEmpty {
                LabeledContent("Video", value: yt.videoTitle)
            }
            HStack {
                Text("Video sync")
                Spacer()
                Button("−0.5 s") { yt.nudge(-0.5) }
                Text(String(format: "%+.1f s", yt.offset))
                    .monospacedDigit()
                    .frame(minWidth: 56)
                Button("+0.5 s") { yt.nudge(0.5) }
                Button("Reset") { yt.resetOffset() }
            }
            HStack {
                Button("Wrong video? Try the next one") { yt.tryNext() }
                    .disabled(yt.videoID == nil)
                Button("Open on YouTube") { yt.openOnYouTube() }
                    .disabled(yt.videoID == nil)
            }
            if !yt.debugLines.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(yt.debugLines.enumerated()), id: \.offset) { _, line in
                        Text(line).lineLimit(1).truncationMode(.tail)
                    }
                }
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(.secondary)
                .textSelection(.enabled)
            }
            Text("⌃⌥[ and ⌃⌥] also nudge the video while this style is on. Uses the Screen Recording permission Orbit already has for audio.")
                .font(.caption).foregroundColor(.secondary)
        }
    }
}
