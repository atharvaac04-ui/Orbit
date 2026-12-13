import SwiftUI
import AppKit
import ServiceManagement
import Combine

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            VisualizerSettings()
                .tabItem { Label("Visualizers", systemImage: "waveform.circle") }
            Form { VideoSettingsSection() }
                .formStyle(.grouped)
                .tabItem { Label("Music Video", systemImage: "play.rectangle") }
            LyricsSettings()
                .tabItem { Label("Lyrics", systemImage: "text.quote") }
            DisplaySettings()
                .tabItem { Label("Displays", systemImage: "display.2") }
            SpotifySettings()
                .tabItem { Label("Spotify", systemImage: "music.note.list") }
        }
        .frame(width: 600, height: 680)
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
        let style = settings.style
        Form {
            Section {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(Array(VisualizerStyle.allCases.enumerated()), id: \.offset) { pair in
                        tile(pair.element, number: pair.offset + 1)
                    }
                }
                .padding(.vertical, 4)
                Text("⌃⌥1–9 picks one from anywhere. In full screen, press 1–9 or Tab.")
                    .font(.caption).foregroundColor(.secondary)
            } header: {
                Text("Visualizer")
            }

            options(for: style)

            if !style.isAsciiFamily {
                Section("Look") {
                    Toggle("Glow travelling around the screen edges", isOn: $settings.edgeGlow)
                    Toggle("Colours from album art", isOn: $settings.useAlbumColors)
                    if !settings.useAlbumColors {
                        ColorPicker("Custom colour", selection: Binding(
                            get: { Color(nsColor: settings.customColor) },
                            set: { settings.customColor = NSColor($0) }), supportsOpacity: false)
                    }
                }
            }
            Section("Movement") {
                valueSlider("Sensitivity to the music", $settings.sensitivity, 0.4...2.0)
            }
        }
        .formStyle(.grouped)
    }

    private func tile(_ st: VisualizerStyle, number: Int) -> some View {
        let current = st == settings.style
        return Button { settings.style = st } label: {
            VStack(spacing: 6) {
                Image(systemName: st.symbol).font(.title2)
                Text(st.name).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
                Text("⌃⌥\(number)").font(.caption2.monospaced()).foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 74)
            .background(RoundedRectangle(cornerRadius: 10)
                .fill(current ? Color.accentColor.opacity(0.22) : Color.gray.opacity(0.12)))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .stroke(current ? Color.accentColor : Color.clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Only the options for the visualizer in use.
    @ViewBuilder
    private func options(for style: VisualizerStyle) -> some View {
        switch style {
        case .sunburst, .halo, .dots, .blocks:
            Section("\(style.name) options") {
                Toggle("Lyrics beside the ring", isOn: $settings.showLyrics)
                Toggle("Spin the cover like a record", isOn: $settings.spinCover)
                valueSlider("Size", $settings.heroScale, 0.5...1.8)
            }
        case .vinyl:
            Section("Vinyl Deck options") {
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
        case .constellation:
            Section("Constellation") {
                Text("Words land as stars in time with the song. On fast verses, two or three words share a star. With no lyrics, stars land on the beat.")
                    .font(.caption).foregroundColor(.secondary)
            }
        case .messages:
            Section("Messages options") {
                Picker("Colours", selection: $settings.chatScheme) {
                    Text("Classic iMessage").tag(0)
                    Text("From the album").tag(1)
                }
                .pickerStyle(.segmented)
                Text("C switches colours in full screen.").font(.caption).foregroundColor(.secondary)
            }
        case .ascii:
            Section("ASCII Art") {
                Text("The album cover redrawn as live text art across the whole screen. Strokes follow the cover's shapes, flat areas are shaded with a brightness ramp, and the background ripples with the bass. Always uses the cover's own colours.")
                    .font(.caption).foregroundColor(.secondary)
            }
        case .video:
            Section("Music Video (ASCII)") {
                Text("Set up the YouTube key, video source and sync in the Music Video tab.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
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
            Section("Main screen for Orbit") {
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

            if screens.count > 1 {
                Section("Other screens") {
                    ForEach(screens.filter { $0.id != Displays.id(of: Displays.target) }, id: \.id) { scr in
                        Picker(scr.name, selection: Binding(
                            get: { settings.screenStyles[String(scr.id)] ?? -1 },
                            set: { settings.screenStyles[String(scr.id)] = $0 })) {
                            Text("Nothing").tag(-1)
                            ForEach(VisualizerStyle.allCases) { Text($0.name).tag($0.rawValue) }
                        }
                        if (settings.screenStyles[String(scr.id)] ?? -1) >= 0
                            && Displays.extraStyle(forScreenID: scr.id) == nil {
                            Text("That visualizer is already showing on another screen, so this one stays empty. (ASCII Art and Music Video count as one.)")
                                .font(.caption).foregroundColor(.orange)
                        }
                    }
                    Text("Show a second visualizer on your other screens' desktops, for example Vinyl on the MacBook and Music Video on the monitor. Each visualizer can be on one screen at a time.")
                        .font(.caption).foregroundColor(.secondary)
                }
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
    @ObservedObject var settings = Settings.shared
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

            Section("Screen") {
                Toggle("Keep the screen on while music plays", isOn: $settings.keepAwake)
                Text("While Spotify is playing, your Mac won't dim, turn the display off, start the screen saver or auto-lock. Normal sleep comes back a minute after the music stops.")
                    .font(.caption).foregroundColor(.secondary)
            }

            Section("Keyboard shortcuts") {
                Text("⌃⌥F full screen · ⌃⌥1–9 visualizers · ⌃⌥P play/pause · ⌃⌥M hide/show · ⌃⌥/ all shortcuts")
                    .font(.caption).foregroundColor(.secondary)
                Button("Show all shortcuts") { ShortcutsWindow.show() }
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
