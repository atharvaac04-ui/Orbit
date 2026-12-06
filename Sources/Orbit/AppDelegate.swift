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

        menu.addItem(item("Full-Screen Mode   ⌃⌥F", #selector(toggleFullscreen)))
        menu.addItem(item(WidgetManager.shared.hidden ? "Show Widgets   ⌃⌥M" : "Hide Widgets   ⌃⌥M", #selector(toggleHidden)))
        menu.addItem(item(s.locked ? "Unlock to Move Widgets   ⌃⌥L" : "Lock Widgets   ⌃⌥L", #selector(toggleLock)))

        let viz = NSMenuItem(title: "Visualizer", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for style in VisualizerStyle.allCases {
            let i = item(style.name, #selector(pickStyle(_:)))
            i.tag = style.rawValue
            i.state = s.style == style ? .on : .off
            sub.addItem(i)
        }
        viz.submenu = sub
        menu.addItem(viz)

        if s.style == .messages {
            let scheme = item(s.chatScheme == 0 ? "Messages: Use Album Colours" : "Messages: Use iMessage Colours",
                              #selector(toggleChatScheme))
            menu.addItem(scheme)
        }
        if s.style == .vinyl {
            let side = item(s.vinylEdge == 0 ? "Move Record to Right Edge" : "Move Record to Left Edge", #selector(flipVinyl))
            menu.addItem(side)
            let glow = item("Glow Under Record", #selector(toggleVinylGlow))
            glow.state = s.vinylGlow ? .on : .off
            menu.addItem(glow)
        }
        // Display picker (only when more than one screen is connected)
        if NSScreen.screens.count > 1 {
            let disp = NSMenuItem(title: "Show On Display", action: nil, keyEquivalent: "")
            let dsub = NSMenu()
            let mainItem = item("Main Display", #selector(pickDisplay(_:)))
            mainItem.tag = 0
            mainItem.state = s.displayID == 0 ? .on : .off
            dsub.addItem(mainItem)
            for screen in NSScreen.screens {
                let i = item(Displays.name(of: screen), #selector(pickDisplay(_:)))
                i.tag = Displays.id(of: screen)
                i.state = s.displayID == i.tag ? .on : .off
                dsub.addItem(i)
            }
            disp.submenu = dsub
            menu.addItem(disp)
        }
        if s.style != .ascii {
            let edge = item("Screen Edge Glow", #selector(toggleEdgeGlow))
            edge.state = s.edgeGlow ? .on : .off
            menu.addItem(edge)
        }
        let amb = item("Ambient Mode (full screen when idle)", #selector(toggleAmbient))
        amb.state = s.ambientMode ? .on : .off
        menu.addItem(amb)
        let awake = item("Keep Screen On While Music Plays", #selector(toggleKeepAwake))
        awake.state = s.keepAwake ? .on : .off
        menu.addItem(awake)

        let lyr = item("Show Lyrics", #selector(toggleLyrics)); lyr.state = s.showLyrics ? .on : .off
        let card = item("Show Now-Playing Card", #selector(toggleCard)); card.state = s.showQueue ? .on : .off
        let clk = item("Show Clock", #selector(toggleClock)); clk.state = s.showClock ? .on : .off
        menu.addItem(lyr); menu.addItem(card); menu.addItem(clk)
        menu.addItem(.separator())

        if AudioEngine.shared.status != .live {
            menu.addItem(item("Enable Real Audio Reactivity…", #selector(openAudioPermission)))
            menu.addItem(item("Restart Orbit (after allowing audio)", #selector(relaunch)))
        }
        menu.addItem(item("Settings…", #selector(openSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(item("Quit Orbit", #selector(quit), key: "q"))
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
    @objc func toggleChatScheme() { Settings.shared.chatScheme = Settings.shared.chatScheme == 0 ? 1 : 0 }
    @objc func pickDisplay(_ sender: NSMenuItem) { Settings.shared.displayID = sender.tag }
    @objc func flipVinyl() { Settings.shared.vinylEdge = Settings.shared.vinylEdge == 0 ? 1 : 0 }
    @objc func pickStyle(_ sender: NSMenuItem) {
        Settings.shared.style = VisualizerStyle(rawValue: sender.tag) ?? .sunburst
    }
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
        HotKeys.register(kVK_ANSI_LeftBracket) { Lyrics.shared.nudge(-0.25) }
        HotKeys.register(kVK_ANSI_RightBracket) { Lyrics.shared.nudge(0.25) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        AudioEngine.shared.stop()
        Ambient.shared.stop()
    }
}
