import SwiftUI
import AppKit
import ServiceManagement
import Combine

struct SettingsView: View {
    var body: some View {
        TabView {
            VisualizerSettings()
                .tabItem { Label("Visualizers", systemImage: "waveform.circle") }
            LyricsSettings()
                .tabItem { Label("Lyrics", systemImage: "text.quote") }
            DisplaySettings()
                .tabItem { Label("Display", systemImage: "display.2") }
            SpotifySettings()
                .tabItem { Label("Spotify", systemImage: "music.note.list") }
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
        }
        .frame(width: 560, height: 660)
    }
}

/// Slider row with a value read-out.
private func valueSlider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
    HStack {
        Text(title)
        Slider(value: value, in: range)
        Text(String(format: "%.2f", value.wrappedValue)).monospacedDigit().frame(width: 40)
    }
}

// MARK: - Visualizers

private struct VisualizerSettings: View {
    @ObservedObject var settings = Settings.shared

    var body: some View {
        Form {
            Section("Style") {
                Picker("Visualizer", selection: $settings.style) {
                    ForEach(VisualizerStyle.allCases) { Text($0.name).tag($0) }
                }
                Toggle("Glow travelling around the screen edges", isOn: $settings.edgeGlow)
                Toggle("Colours from album art", isOn: $settings.useAlbumColors)
                if !settings.useAlbumColors {
                    ColorPicker("Custom colour", selection: Binding(
                        get: { Color(nsColor: settings.customColor) },
                        set: { settings.customColor = NSColor($0) }), supportsOpacity: false)
                }
                valueSlider("Sensitivity", $settings.sensitivity, 0.4...2.0)
            }

            Section("Rings (Sunburst, Halo Wave, Stardust, Pixel Blocks)") {
                Toggle("Spin the cover like a record", isOn: $settings.spinCover)
                valueSlider("Size", $settings.heroScale, 0.5...1.8)
            }

            Section("Messages") {
                Picker("Colours", selection: $settings.chatScheme) {
                    Text("Classic iMessage").tag(0)
                    Text("From the album").tag(1)
                }
                .pickerStyle(.segmented)
                if settings.style != .messages {
                    Button("Switch to Messages") { settings.style = .messages }
                }
            }

            Section("Vinyl Deck") {
                if settings.style != .vinyl {
                    Button("Switch to Vinyl Deck") { settings.style = .vinyl }
                }
                Picker("Record side", selection: $settings.vinylEdge) {
                    Text("Left edge").tag(0)
                    Text("Right edge").tag(1)
                }
                .pickerStyle(.segmented)
                Picker("Record", selection: $settings.vinylColor) {
                    ForEach(VinylColor.allCases) { Text($0.name).tag($0.rawValue) }
                }
                Toggle("Glow under the record", isOn: $settings.vinylGlow)
                valueSlider("Record size", $settings.vinylScale, 0.6...1.4)
                valueSlider("Up / down", $settings.vinylOffsetY, -0.35...0.35)
            }

            Section("Constellation") {
                if settings.style != .constellation {
                    Button("Switch to Constellation") { settings.style = .constellation }
                }
                Text("Words land as stars in time with the song. On fast verses, two or three words share a star. With no lyrics, stars land on the beat.")
                    .font(.caption).foregroundColor(.secondary)
            }

            Section("ASCII Art") {
                if settings.style != .ascii {
                    Button("Switch to ASCII Art") { settings.style = .ascii }
                }
                Text("The album cover redrawn as live text art across the whole screen. Strokes follow the cover's shapes, a ring of light pulses out on every beat, and the background ripples with the bass. Always uses the cover's own colours; no lyrics or edge glow.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Lyrics

private struct LyricsSettings: View {
    @ObservedObject var settings = Settings.shared
    @ObservedObject var lyrics = Lyrics.shared
    @ObservedObject var player = Player.shared

    var body: some View {
        Form {
            Section("This song") {
                HStack {
                    Circle().fill(statusColor).frame(width: 8, height: 8)
                    Text(statusText)
                    Spacer()
                    Button("Search again") { lyrics.reload() }
                }
                HStack {
                    Text("Sync for this song")
                    Spacer()
                    Button { lyrics.nudge(-0.25) } label: { Image(systemName: "minus") }
                    Text(String(format: "%+.2fs", lyrics.songOffset)).monospacedDigit().frame(width: 60)
                    Button { lyrics.nudge(0.25) } label: { Image(systemName: "plus") }
                    Button("Reset") { lyrics.resetNudge() }
                }
                Text("Shortcut while listening: ⌃⌥[ earlier, ⌃⌥] later. Remembered for each song.")
                    .font(.caption).foregroundColor(.secondary)
            }

            Section("All songs") {
                HStack {
                    Text("Timing offset")
                    Slider(value: $settings.lyricsOffset, in: -1.5...1.5, step: 0.05)
                    Text(String(format: "%+.2fs", settings.lyricsOffset)).monospacedDigit().frame(width: 56)
                }
                Toggle("Karaoke highlight on the word being sung", isOn: $settings.karaoke)
                Toggle("Lyrics next to the ring visualizers", isOn: $settings.showLyrics)
            }

            Section("Your own lyrics files") {
                Text("Missing or wrong lyrics? Put a .lrc file named \"Artist - Title.lrc\" in the Orbit Lyrics folder and click Search again. Your files always win.")
                    .font(.caption).foregroundColor(.secondary)
                Button("Open Orbit Lyrics folder") { Lyrics.openFolder() }
            }

            Section("Where lyrics come from") {
                Text("Synced lyrics come from LRCLIB, a free community database. If a song only has plain lyrics, Orbit spreads them across the song automatically (marked as estimated).")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var statusColor: Color {
        switch lyrics.status {
        case .synced: return .green
        case .estimated: return .yellow
        case .loading: return .blue
        default: return .orange
        }
    }

    private var statusText: String {
        guard player.track != nil else { return "Nothing playing" }
        switch lyrics.status {
        case .synced: return lyrics.source == .localFile ? "Synced (your .lrc file)" : "Synced lyrics found"
        case .estimated: return "Estimated timing (only plain lyrics exist)"
        case .loading: return "Searching…"
        case .instrumental: return "Instrumental"
        case .unsynced, .notFound: return "No lyrics found — beat mode"
        case .idle: return "Waiting for a song"
        }
    }
}

// MARK: - Display

private struct DisplaySettings: View {
    @ObservedObject var settings = Settings.shared
    @State private var screens: [(id: Int, name: String)] = []

    var body: some View {
        Form {
            Section("Show Orbit on") {
                Picker("Display", selection: $settings.displayID) {
                    Text("Main display").tag(0)
                    ForEach(screens, id: \.id) { s in
                        Text(s.name).tag(s.id)
                    }
                }
                .pickerStyle(.radioGroup)
                if !Displays.targetConnected {
                    Text("That display isn't connected right now, so Orbit is on your main display. It moves back when you plug it in.")
                        .font(.caption).foregroundColor(.orange)
                }
                Text("Widgets, full screen (⌃⌥F) and ambient mode all use this display. ⌃⌥D jumps to the next one.")
                    .font(.caption).foregroundColor(.secondary)
            }

            Section("Widgets") {
                Toggle("Now-playing card", isOn: $settings.showQueue)
                Toggle("Desktop clock", isOn: $settings.showClock)
                Toggle("24-hour clock", isOn: $settings.clock24h)
                Toggle("Lock positions (unlock to drag widgets)", isOn: $settings.locked)
                valueSlider("Card size", $settings.cardScale, 0.7...1.6)
                valueSlider("Clock size", $settings.clockScale, 0.5...2.0)
                valueSlider("Card backdrop", $settings.backdrop, 0...0.8)
                Button("Reset widget positions") { WidgetManager.shared.resetPositions() }
            }

            Section("Full screen (⌃⌥F)") {
                Picker("Background", selection: $settings.fullscreenWallpaper) {
                    Text("My wallpaper").tag(true)
                    Text("Blurred album cover").tag(false)
                }
                .pickerStyle(.segmented)
            }

            Section("Ambient mode") {
                Toggle("Go full screen when I'm away and music is playing", isOn: $settings.ambientMode)
                HStack {
                    Text("After")
                    Slider(value: $settings.ambientMinutes, in: 1...15, step: 1)
                    Text("\(Int(settings.ambientMinutes)) min").monospacedDigit().frame(width: 50)
                }
                .disabled(!settings.ambientMode)
            }

            Section("Screen") {
                Toggle("Keep the screen on while music plays", isOn: $settings.keepAwake)
                Text("While Spotify is playing, your Mac won't dim, turn the display off, start the screen saver or auto-lock. When the music stops, normal sleep comes back after a minute.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            refresh()
        }
    }

    private func refresh() {
        screens = NSScreen.screens.map { (Displays.id(of: $0), Displays.name(of: $0)) }
    }
}

// MARK: - Spotify

private struct SpotifySettings: View {
    @ObservedObject var settings = Settings.shared
    @ObservedObject var player = Player.shared
    @ObservedObject var web = SpotifyWeb.shared
    @State private var copied = false

    var body: some View {
        Form {
            Section("Spotify app") {
                HStack {
                    Circle().fill(player.spotifyRunning ? Color.green : Color.orange).frame(width: 8, height: 8)
                    Text(player.spotifyRunning ? "Linked to the Spotify app" : "Spotify app isn't running")
                    Spacer()
                    if !player.spotifyRunning { Button("Open Spotify") { player.openSpotify() } }
                }
                if let err = player.lastError {
                    Text("Spotify said: \(err). Allow Orbit under System Settings › Privacy & Security › Automation › Spotify.")
                        .font(.caption).foregroundColor(.orange)
                }
            }

            Section("Up Next queue (optional)") {
                Text("Needs a Spotify developer app (Spotify Premium required). Everything else works without this.")
                    .font(.caption).foregroundColor(.secondary)
                HStack {
                    Text("Redirect URI:").font(.caption)
                    Text(SpotifyWeb.redirectURI).font(.caption.monospaced()).textSelection(.enabled)
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(SpotifyWeb.redirectURI, forType: .string)
                        copied = true
                    }.controlSize(.small)
                    Button("Open dashboard") {
                        if let url = URL(string: "https://developer.spotify.com/dashboard") { NSWorkspace.shared.open(url) }
                    }.controlSize(.small)
                }
                TextField("Client ID", text: $settings.spotifyClientID)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    if web.connected {
                        Label("Connected", systemImage: "checkmark.circle.fill").foregroundColor(.green)
                        Spacer()
                        Button("Disconnect") { web.disconnect() }
                    } else {
                        Button(web.connecting ? "Waiting for browser…" : "Connect Spotify") { web.connect() }
                            .disabled(settings.spotifyClientID.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if let m = web.message { Text(m).font(.caption).foregroundColor(.secondary) }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @ObservedObject var audio = AudioEngine.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section("Audio reactivity") {
                HStack {
                    Circle().fill(audioColor).frame(width: 8, height: 8)
                    Text(audioText)
                    Spacer()
                    if audio.status != .live {
                        Button("Allow…") { AudioEngine.shared.requestPermission() }
                        Button("Restart Orbit") { AppDelegate.shared?.relaunch() }
                    }
                }
                Text("Orbit listens to your Mac's sound output so the visuals follow the real music. Audio is analysed in memory and never recorded.")
                    .font(.caption).foregroundColor(.secondary)
            }

            Section("Startup") {
                Toggle("Open Orbit at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {}
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }))
            }

            Section("Shortcuts") {
                Text("""
                ⌃⌥F  full screen          ⌃⌥V  next visualizer
                ⌃⌥M  show / hide          ⌃⌥L  lock / unlock widgets
                ⌃⌥D  next display         ⌃⌥P  play / pause
                ⌃⌥← / →  previous / next track
                ⌃⌥[ / ]  lyrics earlier / later (this song)
                """)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var audioColor: Color {
        switch audio.status {
        case .live: return .green
        case .starting: return .yellow
        default: return .orange
        }
    }

    private var audioText: String {
        switch audio.status {
        case .live: return "Reacting to live system audio"
        case .starting: return "Starting audio capture…"
        case .needsPermission: return "Permission needed — using simulated motion"
        case .failed(let m): return "Capture stopped (\(m))"
        }
    }
}
