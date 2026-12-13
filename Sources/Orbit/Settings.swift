import AppKit
import SwiftUI
import Combine

enum VisualizerStyle: Int, CaseIterable, Identifiable {
    case sunburst = 0
    case halo = 1
    case dots = 2
    case blocks = 3
    case vinyl = 4
    case constellation = 5
    case messages = 6
    case ascii = 7
    case video = 8

    var id: Int { rawValue }
    var name: String {
        switch self {
        case .sunburst: return "Sunburst"
        case .halo: return "Halo Wave"
        case .dots: return "Stardust"
        case .blocks: return "Pixel Blocks"
        case .vinyl: return "Vinyl Deck"
        case .constellation: return "Constellation"
        case .messages: return "Messages"
        case .ascii: return "ASCII Art"
        case .video: return "Music Video (ASCII)"
        }
    }
    /// Styles drawn across the whole screen (in the desktop "stage" window) instead of the hero widget.
    var isFullScreenStyle: Bool { self == .vinyl || self == .constellation || self == .messages || self == .ascii || self == .video }

    /// SF Symbol for pickers and menus.
    var symbol: String {
        switch self {
        case .sunburst: return "sun.max"
        case .halo: return "circle.dashed"
        case .dots: return "sparkles"
        case .blocks: return "square.grid.3x3"
        case .vinyl: return "opticaldisc"
        case .constellation: return "star"
        case .messages: return "message"
        case .ascii: return "textformat.abc"
        case .video: return "play.rectangle"
        }
    }

    /// ASCII Art and Music Video share one engine, so only one screen can show either.
    var isAsciiFamily: Bool { self == .ascii || self == .video }

    var next: VisualizerStyle {
        VisualizerStyle(rawValue: (rawValue + 1) % VisualizerStyle.allCases.count) ?? .sunburst
    }
}

/// All user preferences, persisted to UserDefaults.
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    @Published var style: VisualizerStyle { didSet { d.set(style.rawValue, forKey: "style") } }
    @Published var showLyrics: Bool { didSet { d.set(showLyrics, forKey: "showLyrics") } }
    @Published var showQueue: Bool { didSet { d.set(showQueue, forKey: "showQueue") } }
    @Published var showClock: Bool { didSet { d.set(showClock, forKey: "showClock") } }
    @Published var locked: Bool { didSet { d.set(locked, forKey: "locked") } }
    @Published var clock24h: Bool { didSet { d.set(clock24h, forKey: "clock24h") } }
    @Published var heroScale: Double { didSet { d.set(heroScale, forKey: "heroScale") } }
    @Published var cardScale: Double { didSet { d.set(cardScale, forKey: "cardScale") } }
    @Published var clockScale: Double { didSet { d.set(clockScale, forKey: "clockScale") } }
    @Published var lyricsOffset: Double { didSet { d.set(lyricsOffset, forKey: "lyricsOffset") } }
    @Published var sensitivity: Double { didSet { d.set(sensitivity, forKey: "sensitivity") } }
    @Published var useAlbumColors: Bool { didSet { d.set(useAlbumColors, forKey: "useAlbumColors") } }
    @Published var customColorHex: String { didSet { d.set(customColorHex, forKey: "customColorHex") } }
    @Published var backdrop: Double { didSet { d.set(backdrop, forKey: "backdrop") } }
    @Published var spinCover: Bool { didSet { d.set(spinCover, forKey: "spinCover") } }
    @Published var spotifyClientID: String { didSet { d.set(spotifyClientID, forKey: "spotifyClientID") } }
    @Published var vinylEdge: Int { didSet { d.set(vinylEdge, forKey: "vinylEdge") } }          // 0 left, 1 right
    @Published var vinylScale: Double { didSet { d.set(vinylScale, forKey: "vinylScale") } }
    @Published var vinylOffsetY: Double { didSet { d.set(vinylOffsetY, forKey: "vinylOffsetY") } }
    @Published var vinylColor: Int { didSet { d.set(vinylColor, forKey: "vinylColor") } }       // VinylColor
    @Published var vinylGlow: Bool { didSet { d.set(vinylGlow, forKey: "vinylGlow") } }
    @Published var edgeGlow: Bool { didSet { d.set(edgeGlow, forKey: "edgeGlow") } }
    @Published var ambientMode: Bool { didSet { d.set(ambientMode, forKey: "ambientMode") } }
    @Published var ambientMinutes: Double { didSet { d.set(ambientMinutes, forKey: "ambientMinutes") } }
    @Published var keepAwake: Bool { didSet { d.set(keepAwake, forKey: "keepAwake") } }
    @Published var fullscreenWallpaper: Bool { didSet { d.set(fullscreenWallpaper, forKey: "fullscreenWallpaper") } }
    @Published var karaoke: Bool { didSet { d.set(karaoke, forKey: "karaoke") } }
    /// Messages colours: 0 = classic iMessage, 1 = from the album cover.
    @Published var chatScheme: Int { didSet { d.set(chatScheme, forKey: "chatScheme") } }
    /// Display Orbit lives on (CGDirectDisplayID); 0 = the main display.
    @Published var displayID: Int { didSet { d.set(displayID, forKey: "displayID") } }
    /// YouTube Data API key for the Music Video visualizer (each person uses their own; free).
    @Published var youtubeKey: String { didSet { d.set(youtubeKey, forKey: "youtubeKey") } }
    /// Music Video: show the real YouTube video in a small floating window too.
    @Published var showSourceVideo: Bool { didSet { d.set(showSourceVideo, forKey: "showSourceVideo") } }
    /// Music Video source: 0 = Brave when installed (blocks ads), 1 = Orbit's built-in player.
    @Published var videoSource: Int { didSet { d.set(videoSource, forKey: "videoSource") } }
    /// Extra screens: display ID (as text) → visualizer shown there on the desktop (-1 = nothing).
    @Published var screenStyles: [String: Int] { didSet { d.set(screenStyles, forKey: "screenStyles") } }

    private init() {
        let d = UserDefaults.standard   // local copy: `self` isn't usable until every property is set
        d.register(defaults: [
            "style": 0, "showLyrics": true, "showQueue": true, "showClock": true,
            "locked": true, "clock24h": true, "heroScale": 1.0, "cardScale": 1.0, "clockScale": 1.0,
            "lyricsOffset": 0.0, "sensitivity": 1.0, "useAlbumColors": true,
            "customColorHex": "#F2E6C9", "backdrop": 0.0, "spinCover": false, "spotifyClientID": "",
            "vinylEdge": 0, "vinylScale": 1.0, "vinylOffsetY": 0.0, "vinylColor": 0, "vinylGlow": false, "edgeGlow": true,
            "ambientMode": false, "ambientMinutes": 2.0, "keepAwake": false, "fullscreenWallpaper": true,
            "karaoke": false, "chatScheme": 0, "displayID": 0, "youtubeKey": "", "showSourceVideo": false, "videoSource": 0,
        ])
        style = VisualizerStyle(rawValue: d.integer(forKey: "style")) ?? .sunburst
        showLyrics = d.bool(forKey: "showLyrics")
        showQueue = d.bool(forKey: "showQueue")
        showClock = d.bool(forKey: "showClock")
        locked = d.bool(forKey: "locked")
        clock24h = d.bool(forKey: "clock24h")
        heroScale = d.double(forKey: "heroScale")
        cardScale = d.double(forKey: "cardScale")
        clockScale = d.double(forKey: "clockScale")
        lyricsOffset = d.double(forKey: "lyricsOffset")
        sensitivity = d.double(forKey: "sensitivity")
        useAlbumColors = d.bool(forKey: "useAlbumColors")
        customColorHex = d.string(forKey: "customColorHex") ?? "#F2E6C9"
        backdrop = d.double(forKey: "backdrop")
        spinCover = d.bool(forKey: "spinCover")
        spotifyClientID = d.string(forKey: "spotifyClientID") ?? ""
        vinylEdge = d.integer(forKey: "vinylEdge")
        vinylScale = d.double(forKey: "vinylScale")
        vinylOffsetY = d.double(forKey: "vinylOffsetY")
        vinylColor = d.integer(forKey: "vinylColor")
        vinylGlow = d.bool(forKey: "vinylGlow")
        edgeGlow = d.bool(forKey: "edgeGlow")
        ambientMode = d.bool(forKey: "ambientMode")
        ambientMinutes = d.double(forKey: "ambientMinutes")
        keepAwake = d.bool(forKey: "keepAwake")
        fullscreenWallpaper = d.bool(forKey: "fullscreenWallpaper")
        karaoke = d.bool(forKey: "karaoke")
        chatScheme = d.integer(forKey: "chatScheme")
        displayID = d.integer(forKey: "displayID")
        youtubeKey = d.string(forKey: "youtubeKey") ?? ""
        showSourceVideo = d.bool(forKey: "showSourceVideo")
        videoSource = d.integer(forKey: "videoSource")
        screenStyles = (d.dictionary(forKey: "screenStyles") as? [String: Int]) ?? [:]
    }

    var customColor: NSColor {
        get { NSColor(hex: customColorHex) ?? NSColor(calibratedRed: 0.95, green: 0.9, blue: 0.79, alpha: 1) }
        set { customColorHex = newValue.hexString }
    }
}

extension NSColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((v >> 16) & 0xFF) / 255,
                  green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        let r = Int((c.redComponent * 255).rounded())
        let g = Int((c.greenComponent * 255).rounded())
        let b = Int((c.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }
}
