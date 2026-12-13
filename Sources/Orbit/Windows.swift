import AppKit
import SwiftUI
import Combine

/// A borderless, transparent panel that lives on the desktop: above the wallpaper,
/// behind every app window, on every Space, and out of ⌘-Tab / Mission Control.
final class WidgetPanel: NSPanel {
    let key: String
    var interactiveWhenLocked = false
    var clickThrough = false          // the full-screen vinyl deck never takes clicks

    static let desktopLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)

    init(key: String) {
        self.key = key
        super.init(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = WidgetPanel.desktopLevel
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovable = false
        becomesKeyOnlyIfNeeded = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var canBecomeKey: Bool { !clickThrough }
    override var canBecomeMain: Bool { false }

    // Allow positions partly off-screen (macOS would otherwise push windows back inside).
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func apply(locked: Bool) {
        if clickThrough {
            level = WidgetPanel.desktopLevel
            ignoresMouseEvents = true
            return
        }
        if locked {
            level = WidgetPanel.desktopLevel
            ignoresMouseEvents = !interactiveWhenLocked
        } else {
            // While editing, float above windows so widgets can be dragged anywhere.
            level = .floating
            ignoresMouseEvents = false
        }
    }

    func saveOrigin() {
        UserDefaults.standard.set(NSStringFromPoint(frame.origin), forKey: "origin.\(key)")
    }

    func restoreOrigin(default fallback: (NSSize, NSRect) -> NSPoint) {
        let vf = Displays.target.visibleFrame
        let size = frame.size
        if let s = UserDefaults.standard.string(forKey: "origin.\(key)") {
            let p = NSPointFromString(s)
            let probe = NSRect(origin: p, size: size).insetBy(dx: size.width * 0.3, dy: size.height * 0.3)
            if NSScreen.screens.contains(where: { $0.frame.intersects(probe) }) {
                setFrameOrigin(p)
                return
            }
        }
        setFrameOrigin(fallback(size, vf))
    }
}

/// Owns the three desktop widgets.
final class WidgetManager {
    static let shared = WidgetManager()

    private(set) var hero: WidgetPanel!
    private(set) var card: WidgetPanel!
    private(set) var clock: WidgetPanel!
    private(set) var deck: WidgetPanel!
    /// Desktop stage windows on other screens, each with its own visualizer (Settings → Displays).
    private var extras: [Int: WidgetPanel] = [:]
    private var cancellables = Set<AnyCancellable>()
    private(set) var hidden = false
    /// Screen asleep or Mac locked: hide the animated windows so nothing renders in the background.
    private var resting = false
    private var placedOnScreen = 0

    private init() {}

    private func makePanel<V: View>(key: String, label: String, interactive: Bool,
                                    @ViewBuilder _ view: @escaping () -> V) -> WidgetPanel {
        let p = WidgetPanel(key: key)
        p.interactiveWhenLocked = interactive
        let root = WidgetChrome(panel: p, label: label) { view() }
            .fixedSize()
            .environment(\.colorScheme, .dark)
        let hc = NSHostingController(rootView: root)
        hc.sizingOptions = [.preferredContentSize]
        hc.view.setFrameSize(hc.view.fittingSize)
        hc.view.wantsLayer = true
        hc.view.layer?.backgroundColor = NSColor.clear.cgColor
        p.contentViewController = hc
        p.setContentSize(hc.view.fittingSize)
        return p
    }

    private func makeDeck() -> WidgetPanel {
        let p = WidgetPanel(key: "deck")
        p.clickThrough = true
        let host = NSHostingView(rootView: DeckWidget().environment(\.colorScheme, .dark))
        host.autoresizingMask = [.width, .height]
        p.contentView = host
        fitDeck(p)
        return p
    }

    /// The stage window covers the whole chosen display (vinyl, constellation, messages, edge glow).
    private func fitDeck(_ p: WidgetPanel) {
        let frame = Displays.target.frame
        p.setFrame(frame, display: true)
        p.contentView?.frame = NSRect(origin: .zero, size: frame.size)
    }

    /// Moves every widget to the chosen display, keeping their relative spots.
    func moveToTargetDisplay() {
        let target = Displays.target
        let tf = target.visibleFrame
        for p in [hero, card, clock].compactMap({ $0 }) {
            let mid = NSPoint(x: p.frame.midX, y: p.frame.midY)
            let from = NSScreen.screens.first(where: { $0.frame.contains(mid) }) ?? target
            if Displays.id(of: from) == Displays.id(of: target) { continue }
            let ff = from.visibleFrame
            let fx = (p.frame.minX - ff.minX) / max(1, ff.width - p.frame.width)
            let fy = (p.frame.minY - ff.minY) / max(1, ff.height - p.frame.height)
            let x = tf.minX + max(0, min(1, fx)) * max(0, tf.width - p.frame.width)
            let y = tf.minY + max(0, min(1, fy)) * max(0, tf.height - p.frame.height)
            p.setFrameOrigin(NSPoint(x: x, y: y))
            p.saveOrigin()
        }
        if let d = deck { fitDeck(d) }
        placedOnScreen = Displays.id(of: target)
        avoidDisc()
        refreshVisibility()                              // the old main screen may now be an extra one
    }

    func setUp() {
        let settings = Settings.shared
        deck = makeDeck()

        hero = makePanel(key: "hero", label: "Visualizer & lyrics", interactive: false) { HeroWidget() }
        card = makePanel(key: "card", label: "Now playing", interactive: true) { NowPlayingCard() }
        clock = makePanel(key: "clock", label: "Clock", interactive: false) { ClockWidget() }

        hero.restoreOrigin { size, vf in
            NSPoint(x: vf.midX - size.width / 2 - 60, y: vf.midY - size.height / 2 + 20)
        }
        card.restoreOrigin { _, vf in NSPoint(x: vf.minX + 28, y: vf.minY + 28) }
        clock.restoreOrigin { size, vf in NSPoint(x: vf.maxX - size.width - 36, y: vf.maxY - size.height - 24) }

        settings.$locked.sink { [weak self] locked in
            guard let self = self else { return }
            for p in [self.deck, self.hero, self.card, self.clock] { p?.apply(locked: locked) }
        }.store(in: &cancellables)

        settings.$showQueue.sink { [weak self] _ in DispatchQueue.main.async { self?.refreshVisibility() } }
            .store(in: &cancellables)
        settings.$showClock.sink { [weak self] _ in DispatchQueue.main.async { self?.refreshVisibility() } }
            .store(in: &cancellables)
        settings.$edgeGlow.sink { [weak self] _ in DispatchQueue.main.async { self?.refreshVisibility() } }
            .store(in: &cancellables)
        settings.$screenStyles.sink { [weak self] _ in DispatchQueue.main.async { self?.refreshVisibility() } }
            .store(in: &cancellables)

        // Switching to/from the vinyl deck, or moving it, may need widgets nudged out of its way.
        Publishers.Merge4(settings.$style.map { _ in () },
                          settings.$vinylEdge.map { _ in () },
                          settings.$vinylScale.map { _ in () },
                          settings.$vinylOffsetY.map { _ in () })
            .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshVisibility()
                self?.avoidDisc()
            }
            .store(in: &cancellables)

        refreshVisibility()
        placedOnScreen = Displays.id(of: Displays.target)

        // Choosing another display in Settings / ⌃⌥D.
        settings.$displayID.dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.moveToTargetDisplay() } }
            .store(in: &cancellables)

        // Pause rendering while the screens sleep or the Mac is locked.
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setResting(true)
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setResting(false)
        }
        let dn = DistributedNotificationCenter.default()
        dn.addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.setResting(true)
        }
        dn.addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.setResting(false)
        }

        // Re-place widgets if displays change (e.g. unplugging a monitor, or plugging it back in).
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            if Displays.id(of: Displays.target) != self.placedOnScreen {
                self.moveToTargetDisplay()
                return
            }
            if let d = self.deck { self.fitDeck(d) }
            self.refreshVisibility()                     // screens plugged in / out: extra screens follow
            for p in [self.hero, self.card, self.clock] {
                guard let p = p else { continue }
                if !NSScreen.screens.contains(where: { $0.frame.intersects(p.frame) }) {
                    UserDefaults.standard.removeObject(forKey: "origin.\(p.key)")
                }
            }
            self.hero.restoreOrigin { size, vf in NSPoint(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2) }
            self.card.restoreOrigin { _, vf in NSPoint(x: vf.minX + 28, y: vf.minY + 28) }
            self.clock.restoreOrigin { size, vf in NSPoint(x: vf.maxX - size.width - 36, y: vf.maxY - size.height - 24) }
        }
    }

    func refreshVisibility() {
        let s = Settings.shared
        let stageStyle = s.style.isFullScreenStyle
        let on = !hidden && !resting
        show(deck, on && (stageStyle || s.edgeGlow))   // ordered first so the cards stay on top of it
        show(hero, on && !stageStyle)
        show(card, on && s.showQueue)
        show(clock, on && s.showClock)
        syncExtraScreens()
        for p in extras.values { show(p, on) }
    }

    /// Creates / removes / resizes the stage windows on other screens to match Settings.
    private func syncExtraScreens() {
        var wanted: [Int: NSScreen] = [:]
        for screen in Displays.otherScreens {
            let id = Displays.id(of: screen)
            if Displays.extraStyle(forScreenID: id) != nil { wanted[id] = screen }
        }
        for (id, p) in extras where wanted[id] == nil {
            p.orderOut(nil)
            p.close()
            extras[id] = nil
        }
        for (id, screen) in wanted {
            let p = extras[id] ?? makeExtra(id)
            extras[id] = p
            if p.frame != screen.frame {
                p.setFrame(screen.frame, display: true)
                p.contentView?.frame = NSRect(origin: .zero, size: screen.frame.size)
            }
        }
    }

    private func makeExtra(_ id: Int) -> WidgetPanel {
        let p = WidgetPanel(key: "extra.\(id)")
        p.clickThrough = true
        p.apply(locked: true)
        let host = NSHostingView(rootView: ExtraStageView(screenID: id).environment(\.colorScheme, .dark))
        host.autoresizingMask = [.width, .height]
        p.contentView = host
        return p
    }

    private func setResting(_ r: Bool) {
        guard r != resting else { return }
        resting = r
        refreshVisibility()
    }

    private func show(_ p: WidgetPanel?, _ visible: Bool) {
        guard let p = p else { return }
        if visible { p.orderFrontRegardless() } else { p.orderOut(nil) }
    }

    /// Moves the now-playing card / clock to the other side if the record would cover them.
    func avoidDisc() {
        guard Settings.shared.style == .vinyl, let deck = deck else { return }
        let F = deck.frame
        let geo = DeckGeometry(size: F.size)
        let center = NSPoint(x: F.minX + geo.center.x, y: F.maxY - geo.center.y)
        let reach = geo.R * 1.25            // record plus tonearm
        for p in [card, clock].compactMap({ $0 }) {
            let r = p.frame
            let nx = max(r.minX, min(center.x, r.maxX))
            let ny = max(r.minY, min(center.y, r.maxY))
            let dist = ((center.x - nx) * (center.x - nx) + (center.y - ny) * (center.y - ny)).squareRoot()
            if dist < reach {
                p.setFrameOrigin(NSPoint(x: F.minX + (F.maxX - r.maxX), y: r.minY))
                p.saveOrigin()
            }
        }
    }

    func toggleHidden() {
        hidden.toggle()
        refreshVisibility()
    }

    func resetPositions() {
        for k in ["hero", "card", "clock"] { UserDefaults.standard.removeObject(forKey: "origin.\(k)") }
        hero.restoreOrigin { size, vf in NSPoint(x: vf.midX - size.width / 2 - 60, y: vf.midY - size.height / 2 + 20) }
        card.restoreOrigin { _, vf in NSPoint(x: vf.minX + 28, y: vf.minY + 28) }
        clock.restoreOrigin { size, vf in NSPoint(x: vf.maxX - size.width - 36, y: vf.maxY - size.height - 24) }
    }
}

// MARK: - Full-screen mode

final class FullscreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class FullscreenState: ObservableObject {
    @Published var controlsVisible = true
    @Published var wallpaper: NSImage?
    /// Tab: the visualizer picker, and which tile is highlighted.
    @Published var picker = false
    @Published var pickerIndex = 0
    /// ?: the shortcuts overlay.
    @Published var help = false

    /// Loads the wallpaper of the screen Orbit is opening on, so full screen shows just
    /// your wallpaper + Orbit (no desktop icons, Dock, menu bar or windows).
    func loadWallpaper(for screen: NSScreen?) {
        guard let screen = screen, let url = NSWorkspace.shared.desktopImageURL(for: screen) else {
            wallpaper = nil
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            let img = (exists && !isDir.boolValue) ? NSImage(contentsOf: url) : nil
            DispatchQueue.main.async { self?.wallpaper = img }
        }
    }
}

final class RippleTracker {
    var ripples: [Double] = []
    private var lastBass: Float = 0
    private var lastFire: Double = 0

    func update(t: Double, bass: Float) {
        if bass > 0.5 && bass - lastBass > 0.06 && t - lastFire > 0.28 {
            ripples.append(t)
            lastFire = t
        }
        lastBass = bass
        ripples.removeAll { t - $0 > 1.8 }
    }
}

final class FullscreenController {
    static let shared = FullscreenController()
    private var window: FullscreenWindow?
    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var idleTimer: Timer?
    private var lastMove = Date()
    private let state = FullscreenState()
    private(set) var isAmbient = false
    private var previousApp: NSRunningApplication?
    private var moveAccum: CGFloat = 0

    var isOpen: Bool { window != nil }

    func toggle() {
        if isOpen { close() } else { open() }
    }

    /// `ambient`: opened automatically while idle — any mouse movement or key closes it, like a screen saver.
    func open(ambient: Bool = false) {
        guard window == nil else { return }
        isAmbient = ambient
        moveAccum = 0
        previousApp = NSWorkspace.shared.frontmostApplication
        let screen: NSScreen? = Displays.target
        guard let frame = screen?.frame else { return }
        let w = FullscreenWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.level = .screenSaver
        w.backgroundColor = .black
        w.isReleasedWhenClosed = false
        w.acceptsMouseMovedEvents = true
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        state.loadWallpaper(for: screen)
        let hc = NSHostingController(rootView: FullscreenView(state: state).environment(\.colorScheme, .dark))
        w.contentViewController = hc
        w.setFrame(frame, display: true)
        w.alphaValue = 0
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.35
            w.animator().alphaValue = 1
        }
        window = w

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self = self, self.window != nil else { return e }
            self.poke()
            if self.isAmbient {
                self.close()
                return nil
            }
            // Number keys 1–9 → visualizers in order.
            let digits: [UInt16: Int] = [18: 0, 19: 1, 20: 2, 21: 3, 23: 4, 22: 5, 26: 6, 28: 7, 25: 8]
            let all = VisualizerStyle.allCases
            let plain = e.modifierFlags.intersection([.command, .control, .option]).isEmpty
            if self.state.help {                                  // any key closes the shortcuts list
                self.state.help = false
                return nil
            }
            if self.state.picker {                                // the Tab picker has the keyboard
                switch e.keyCode {
                case 123: self.state.pickerIndex = (self.state.pickerIndex + all.count - 1) % all.count
                case 124: self.state.pickerIndex = (self.state.pickerIndex + 1) % all.count
                case 36, 76:
                    Settings.shared.style = all[self.state.pickerIndex]
                    self.state.picker = false
                case 53, 48: self.state.picker = false
                default:
                    if let i = digits[e.keyCode], i < all.count {
                        Settings.shared.style = all[i]
                        self.state.picker = false
                    }
                }
                return nil
            }
            if plain, let i = digits[e.keyCode], i < all.count {
                Settings.shared.style = all[i]
                return nil
            }
            switch e.keyCode {
            case 48:                                                // Tab: visualizer picker
                self.state.pickerIndex = all.firstIndex(of: Settings.shared.style) ?? 0
                self.state.picker = true
            case 44: self.state.help = true                         // ? (or /): shortcuts
            case 53: self.close()                                   // Esc
            case 49: Player.shared.playPause()                      // Space
            case 123: Player.shared.previous()                      // ←
            case 124: Player.shared.next()                          // →
            case 9: Settings.shared.style = Settings.shared.style.next   // V
            case 8:                                                 // C: colours
                if Settings.shared.style == .messages {
                    Settings.shared.chatScheme = Settings.shared.chatScheme == 0 ? 1 : 0
                } else if Settings.shared.style == .ascii || Settings.shared.style == .video {
                    break                                           // ASCII Art always uses the cover's own colours
                } else {
                    Settings.shared.useAlbumColors.toggle()
                }
            case 37: Settings.shared.showLyrics.toggle()            // L
            case 4:                                                 // H: show/hide the source music video
                if Settings.shared.style == .video { Settings.shared.showSourceVideo.toggle() } else { return e }
            case 11: Settings.shared.fullscreenWallpaper.toggle()   // B: wallpaper / blurred cover
            default: return e
            }
            return nil
        }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown]) { [weak self] e in
            guard let self = self else { return e }
            self.poke()
            if self.isAmbient {
                if e.type == .leftMouseDown {
                    self.close()
                    return nil
                }
                self.moveAccum += abs(e.deltaX) + abs(e.deltaY)
                if self.moveAccum > 12 { self.close() }
            }
            return e
        }
        idleTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let visible = Date().timeIntervalSince(self.lastMove) < 2.5
            if visible != self.state.controlsVisible {
                withAnimation(.easeInOut(duration: 0.4)) { self.state.controlsVisible = visible }
                if !visible { NSCursor.setHiddenUntilMouseMoves(true) }
            }
        }
        poke()
        if ambient {
            state.controlsVisible = false
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    private func poke() { lastMove = Date() }

    func close() {
        guard let w = window else { return }
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        if let m = mouseMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil; mouseMonitor = nil
        idleTimer?.invalidate(); idleTimer = nil
        window = nil
        isAmbient = false
        // Hand focus back to whatever you were using.
        if let app = previousApp, app != NSRunningApplication.current { _ = app.activate(options: []) }
        previousApp = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            w.animator().alphaValue = 0
        }, completionHandler: {
            w.orderOut(nil)
        })
    }
}

struct FullscreenView: View {
    @ObservedObject var player = Player.shared
    @ObservedObject var settings = Settings.shared
    @ObservedObject var state: FullscreenState
    private let ripples = RippleTracker()

    init(state: FullscreenState) { self.state = state }

    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width / 1440, geo.size.height / 900)
            ZStack {
                Color.black
                TimelineView(.animation(minimumInterval: 1.0 / 60)) { ctx in
                    let t = ctx.date.timeIntervalSinceReferenceDate
                    let bands = AudioEngine.shared.bands(time: t, playing: player.isPlaying)
                    let bass = AudioEngine.bass(bands)
                    ZStack {
                        if settings.fullscreenWallpaper, let wp = state.wallpaper {
                            // Your wallpaper, clean — icons, Dock, menu bar and windows all hidden.
                            Image(nsImage: wp).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                                .frame(width: geo.size.width, height: geo.size.height)
                                .clipped()
                        } else if let img = player.artwork {
                            // Blurred, slowly drifting album art.
                            Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                                .frame(width: geo.size.width, height: geo.size.height)
                                .scaleEffect(CGFloat(1.35 + 0.05 * sin(t * 0.11) + Double(bass) * 0.02))
                                .offset(x: 50 * s * CGFloat(sin(t * 0.07)), y: 36 * s * CGFloat(cos(t * 0.05)))
                                .blur(radius: 80 * s)
                                .opacity(0.8)
                                .clipped()
                        }
                        Color.black.opacity(settings.fullscreenWallpaper && state.wallpaper != nil ? 0.15 : 0.42)
                        // Bass ripples (only for the ring visualizers)
                        if !settings.style.isFullScreenStyle {
                        Canvas { gc, size in
                            ripples.update(t: t, bass: bass)
                            // Centre of the ring inside the HStack below.
                            let shift: CGFloat = settings.showLyrics ? (640 + 50) / 2 * s : 0
                            let c = CGPoint(x: size.width / 2 + shift, y: size.height / 2)
                            let glow = Color(nsColor: player.activePalette.glow)
                            for r0 in ripples.ripples {
                                let age = t - r0
                                let rad = 160 * s + CGFloat(age) * 620 * s
                                let op = max(0, 1 - age / 1.8) * 0.35
                                gc.stroke(Path(ellipseIn: CGRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2)),
                                          with: .color(glow.opacity(op)), lineWidth: 2 * s)
                            }
                        }
                        }
                    }
                }

                if settings.style == .vinyl {
                    VinylDeck(size: geo.size)
                } else if settings.style == .constellation {
                    ConstellationView(size: geo.size)
                } else if settings.style == .messages {
                    MessagesView(size: geo.size)
                } else if settings.style == .ascii {
                    AsciiArtView(size: geo.size, topInset: 0)
                } else if settings.style == .video {
                    VideoAsciiView(size: geo.size, topInset: 0, fullscreen: true)
                } else {
                    HStack(spacing: 50 * s) {
                        if settings.showLyrics {
                            KineticLyrics(fontSize: 66 * s, width: 640 * s, height: 580 * s)
                        }
                        HeroRing(size: 580 * s)
                    }
                }

                if settings.edgeGlow && settings.style != .ascii && settings.style != .video {
                    EdgeGlow(size: geo.size, topInset: 0)
                }

                if state.picker {
                    VisualizerPickerOverlay(state: state, s: s)
                }
                if state.help {
                    ShortcutsOverlay(s: s)
                }

                VStack {
                    HStack {
                        if settings.style == .vinyl && settings.vinylEdge == 0 { Spacer() }
                        VStack(alignment: settings.style == .vinyl && settings.vinylEdge == 0 ? .trailing : .leading,
                               spacing: 4 * s) {
                            Text(player.track?.name ?? "Nothing playing")
                                .font(.system(size: 22 * s, weight: .bold))
                            Text(player.track?.artist ?? "Open Spotify and press play")
                                .font(.system(size: 15 * s, weight: .medium)).opacity(0.65)
                        }
                        if !(settings.style == .vinyl && settings.vinylEdge == 0) { Spacer() }
                    }
                    .opacity(settings.style == .ascii || settings.style == .video ? 0 : 1)   // ASCII Art has its own corner labels
                    Spacer()
                    controls(s)
                        .opacity(state.controlsVisible ? 1 : 0)
                        .frame(maxWidth: .infinity, alignment: controlsAlignment)
                }
                .foregroundColor(.white)
                .padding(40 * s)
            }
        }
        .ignoresSafeArea()
    }

    private func controls(_ s: CGFloat) -> some View {
        VStack(spacing: 14 * s) {
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                HStack(spacing: 12 * s) {
                    Text(fmt(player.position)).monospacedDigit()
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.2))
                            Capsule().fill(Color.white).frame(width: g.size.width * CGFloat(player.progress))
                        }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onEnded { v in
                            guard let d = player.track?.duration else { return }
                            player.seek(to: max(0, min(1, Double(v.location.x / g.size.width))) * d)
                        })
                    }
                    .frame(width: 520 * s, height: 4 * s)
                    Text(fmt(player.track?.duration ?? 0)).monospacedDigit()
                }
                .font(.system(size: 12 * s, weight: .medium))
                .opacity(0.8)
            }
            HStack(spacing: 34 * s) {
                Button { player.previous() } label: { Image(systemName: "backward.fill") }
                Button { player.playPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 46 * s))
                }
                Button { player.next() } label: { Image(systemName: "forward.fill") }
            }
            .buttonStyle(.plain)
            .font(.system(size: 22 * s, weight: .bold))
            Text("SPACE play/pause   ←/→ track   1–9 or TAB visualizers   C colours   L lyrics   B background   ? shortcuts   ESC exit")
                .font(.system(size: 10 * s, weight: .semibold)).tracking(1.2 * s)
                .opacity(0.45)
        }
    }

    /// Keep controls off the record when the vinyl deck is showing.
    private var controlsAlignment: Alignment {
        guard settings.style == .vinyl else { return .center }   // constellation keeps centred controls
        return settings.vinylEdge == 0 ? .trailing : .leading
    }

    private func fmt(_ x: Double) -> String {
        let v = max(0, Int(x))
        return String(format: "%d:%02d", v / 60, v % 60)
    }
}
