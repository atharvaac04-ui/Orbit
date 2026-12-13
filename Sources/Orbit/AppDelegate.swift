import AppKit
import SwiftUI
import Carbon

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static weak var shared: AppDelegate?

    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self

        // Only one copy at a time.
        let me = Bundle.main.bundleIdentifier ?? "com.orbit.visualizer"
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: me)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if !others.isEmpty {
            NSApp.terminate(nil)
            return
        }

        setUpStatusItem()
        WidgetManager.shared.setUp()
        registerHotKeys()
        AudioEngine.shared.start()
        SpotifyWeb.shared.start()
        Ambient.shared.start()
        // Spotify access may show a one-time macOS prompt; start after the widgets are on screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { Player.shared.start() }

        if !UserDefaults.standard.bool(forKey: "didOnboard") {
            UserDefaults.standard.set(true, forKey: "didOnboard")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.openSettings() }
        }
    }

    // MARK: Menu bar

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "smallcircle.filled.circle", accessibilityDescription: "Orbit")
            button.image?.isTemplate = true
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let s = Settings.shared
        let p = Player.shared

        // Now playing + transport
        let title: String
        if let t = p.track { title = "\(p.isPlaying ? "▶︎" : "❚❚")  \(t.name) — \(t.artist)" }
        else if !p.spotifyRunning { title = "Spotify isn't running" }
        else { title = "Nothing playing" }
        let now = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        now.isEnabled = false
        menu.addItem(now)
        menu.addItem(item(p.isPlaying ? "Pause" : "Play", #selector(playPause)))
        menu.addItem(item("Next Track", #selector(nextTrack)))
        menu.addItem(item("Previous Track", #selector(prevTrack)))
        menu.addItem(.separator())

        // Visualizer
        menu.addItem(item("Full Screen   ⌃⌥F", #selector(toggleFullscreen)))
        let viz = NSMenu()
        for (i, style) in VisualizerStyle.allCases.enumerated() {
            let it = item("\(style.name)   ⌃⌥\(i + 1)", #selector(pickStyle(_:)))
            it.tag = style.rawValue
            it.state = s.style == style ? .on : .off
            it.image = NSImage(systemSymbolName: style.symbol, accessibilityDescription: nil)
            viz.addItem(it)
        }
        menu.addItem(submenu("Visualizer: \(s.style.name)", viz))

        // Options for the current visualizer (only what applies to it)
        let opts = NSMenu()
        switch s.style {
        case .messages:
            opts.addItem(item(s.chatScheme == 0 ? "Use Album Colours" : "Use iMessage Colours", #selector(toggleChatScheme)))
        case .vinyl:
            opts.addItem(item(s.vinylEdge == 0 ? "Move Record to Right Edge" : "Move Record to Left Edge", #selector(flipVinyl)))
            opts.addItem(check("Glow Under Record", s.vinylGlow, #selector(toggleVinylGlow)))
        case .video:
            opts.addItem(check("Preview of the Real Video in Full Screen   ⌃⌥H", s.showSourceVideo, #selector(toggleSourceVideo)))
        case .sunburst, .halo, .dots, .blocks:
            opts.addItem(check("Lyrics Beside the Ring", s.showLyrics, #selector(toggleLyrics)))
        default:
            break
        }
        if !s.style.isAsciiFamily {
            opts.addItem(check("Glow Around the Screen Edges", s.edgeGlow, #selector(toggleEdgeGlow)))
        }
        if opts.numberOfItems > 0 { menu.addItem(submenu("\(s.style.name) Options", opts)) }

        // Widgets
        let show = NSMenu()
        show.addItem(check("Now-Playing Card", s.showQueue, #selector(toggleCard)))
        show.addItem(check("Clock", s.showClock, #selector(toggleClock)))
        show.addItem(.separator())
        show.addItem(item(WidgetManager.shared.hidden ? "Show Orbit   ⌃⌥M" : "Hide Orbit   ⌃⌥M", #selector(toggleHidden)))
        show.addItem(item(s.locked ? "Unlock to Move Widgets   ⌃⌥L" : "Lock Widgets   ⌃⌥L", #selector(toggleLock)))
        menu.addItem(submenu("Widgets", show))

        // Displays (only with more than one screen)
        if NSScreen.screens.count > 1 {
            let disp = NSMenu()
            let head = NSMenuItem(title: "Main screen for Orbit", action: nil, keyEquivalent: "")
            head.isEnabled = false
            disp.addItem(head)
            let mainItem = item("Main Display", #selector(pickDisplay(_:)))
            mainItem.tag = 0
            mainItem.state = s.displayID == 0 ? .on : .off
            disp.addItem(mainItem)
            for screen in NSScreen.screens {
                let i = item(Displays.name(of: screen), #selector(pickDisplay(_:)))
                i.tag = Displays.id(of: screen)
                i.state = s.displayID == i.tag ? .on : .off
                disp.addItem(i)
            }
            disp.addItem(.separator())
            for screen in Displays.otherScreens {
                let sid = Displays.id(of: screen)
                let chosen = s.screenStyles[String(sid)] ?? -1
                let per = NSMenu()
                let none = item("Nothing", #selector(pickExtraStyle(_:)))
                none.representedObject = [sid, -1]
                none.state = chosen < 0 ? .on : .off
                per.addItem(none)
                for style in VisualizerStyle.allCases {
                    let it = item(style.name, #selector(pickExtraStyle(_:)))
                    it.representedObject = [sid, style.rawValue]
                    it.state = chosen == style.rawValue ? .on : .off
                    per.addItem(it)
                }
                disp.addItem(submenu("Also on \(Displays.name(of: screen))", per))
            }
            menu.addItem(submenu("Displays", disp))
        }

        // Screen behaviour
        let screen = NSMenu()
        screen.addItem(check("Ambient Mode (full screen when idle)", s.ambientMode, #selector(toggleAmbient)))
        screen.addItem(check("Keep Screen On While Music Plays", s.keepAwake, #selector(toggleKeepAwake)))
        menu.addItem(submenu("Screen", screen))
        menu.addItem(.separator())

        if AudioEngine.shared.status != .live {
            menu.addItem(item("Enable Real Audio Reactivity…", #selector(openAudioPermission)))
            menu.addItem(item("Restart Orbit (after allowing audio)", #selector(relaunch)))
        }
        menu.addItem(item("Keyboard Shortcuts…   ⌃⌥/", #selector(openShortcuts)))
        menu.addItem(item("Settings…", #selector(openSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(item("Quit Orbit", #selector(quit), key: "q"))
    }

    private func submenu(_ title: String, _ sub: NSMenu) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.submenu = sub
        return i
    }

    private func check(_ title: String, _ on: Bool, _ action: Selector) -> NSMenuItem {
        let i = item(title, action)
        i.state = on ? .on : .off
        return i
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    // MARK: Actions

    @objc func playPause() { Player.shared.playPause() }
    @objc func nextTrack() { Player.shared.next() }
    @objc func prevTrack() { Player.shared.previous() }
    @objc func toggleFullscreen() { FullscreenController.shared.toggle() }
    @objc func toggleHidden() { WidgetManager.shared.toggleHidden() }
    @objc func toggleLock() { Settings.shared.locked.toggle() }
    @objc func toggleLyrics() { Settings.shared.showLyrics.toggle() }
    @objc func toggleCard() { Settings.shared.showQueue.toggle() }
    @objc func toggleClock() { Settings.shared.showClock.toggle() }
    @objc func toggleAmbient() { Settings.shared.ambientMode.toggle() }
    @objc func toggleVinylGlow() { Settings.shared.vinylGlow.toggle() }
    @objc func toggleEdgeGlow() { Settings.shared.edgeGlow.toggle() }
    @objc func toggleKeepAwake() { Settings.shared.keepAwake.toggle() }
    @objc func toggleSourceVideo() { Settings.shared.showSourceVideo.toggle() }
    @objc func toggleChatScheme() { Settings.shared.chatScheme = Settings.shared.chatScheme == 0 ? 1 : 0 }
    @objc func pickDisplay(_ sender: NSMenuItem) { Settings.shared.displayID = sender.tag }
    @objc func flipVinyl() { Settings.shared.vinylEdge = Settings.shared.vinylEdge == 0 ? 1 : 0 }
    @objc func pickStyle(_ sender: NSMenuItem) {
        Settings.shared.style = VisualizerStyle(rawValue: sender.tag) ?? .sunburst
    }
    @objc func pickExtraStyle(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [Int], pair.count == 2 else { return }
        Settings.shared.screenStyles[String(pair[0])] = pair[1]
    }
    @objc func openShortcuts() { ShortcutsWindow.show() }
    @objc func openAudioPermission() { AudioEngine.openPermissionSettings() }
    @objc func quit() { NSApp.terminate(nil) }

    /// Relaunch so newly granted permissions take effect.
    @objc func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? task.run()
        NSApp.terminate(nil)
    }

    @objc func openSettings() {
        if settingsWindow == nil {
            let hc = NSHostingController(rootView: SettingsView())
            let w = NSWindow(contentViewController: hc)
            w.title = "Orbit Settings"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: Hotkeys

    private func registerHotKeys() {
        HotKeys.register(kVK_ANSI_F) { FullscreenController.shared.toggle() }
        HotKeys.register(kVK_ANSI_M) { WidgetManager.shared.toggleHidden() }
        HotKeys.register(kVK_ANSI_V) { Settings.shared.style = Settings.shared.style.next }
        HotKeys.register(kVK_ANSI_L) { Settings.shared.locked.toggle() }
        HotKeys.register(kVK_ANSI_P) { Player.shared.playPause() }
        HotKeys.register(kVK_RightArrow) { Player.shared.next() }
        HotKeys.register(kVK_LeftArrow) { Player.shared.previous() }
        HotKeys.register(kVK_ANSI_D) { Displays.cycle() }
        // ⌃⌥1–9: jump straight to a visualizer.
        let numberKeys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                          kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        for (i, key) in numberKeys.enumerated() where i < VisualizerStyle.allCases.count {
            let style = VisualizerStyle.allCases[i]
            HotKeys.register(key) { Settings.shared.style = style }
        }
        HotKeys.register(kVK_ANSI_Slash) { ShortcutsWindow.show() }
        HotKeys.register(kVK_ANSI_H) {                       // ⌃⌥H: show/hide the source music video
            if Settings.shared.style == .video { Settings.shared.showSourceVideo.toggle() }
        }
        HotKeys.register(kVK_ANSI_LeftBracket) {
            if Settings.shared.style == .video { YouTubeVideo.shared.nudge(-0.5) } else { Lyrics.shared.nudge(-0.25) }
        }
        HotKeys.register(kVK_ANSI_RightBracket) {
            if Settings.shared.style == .video { YouTubeVideo.shared.nudge(0.5) } else { Lyrics.shared.nudge(0.25) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        AudioEngine.shared.stop()
        Ambient.shared.stop()
    }
}
