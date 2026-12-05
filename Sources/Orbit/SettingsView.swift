import SwiftUI
import AppKit
import ServiceManagement

struct SettingsView: View {
    @ObservedObject var settings = Settings.shared
    @ObservedObject var player = Player.shared
    @ObservedObject var audio = AudioEngine.shared
    @ObservedObject var web = SpotifyWeb.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var copied = false

    var body: some View {
        Form {
            Section("Widgets") {
                Toggle("Lyrics next to the visualizer", isOn: $settings.showLyrics)
                Toggle("Now-playing card", isOn: $settings.showQueue)
                Toggle("Desktop clock", isOn: $settings.showClock)
                Toggle("24-hour clock", isOn: $settings.clock24h)
                Toggle("Lock positions (unlock to drag widgets)", isOn: $settings.locked)
                slider("Visualizer size", $settings.heroScale, 0.5...1.8)
                slider("Card size", $settings.cardScale, 0.7...1.6)
                slider("Clock size", $settings.clockScale, 0.5...2.0)
                slider("Card backdrop", $settings.backdrop, 0...0.8)
                Button("Reset widget positions") { WidgetManager.shared.resetPositions() }
            }

            Section("Visualizer") {
                Picker("Style", selection: $settings.style) {
                    ForEach(VisualizerStyle.allCases) { Text($0.name).tag($0) }
                }
                Toggle("Glow travelling around the screen edges", isOn: $settings.edgeGlow)
                Toggle("Colours from album art", isOn: $settings.useAlbumColors)
                if !settings.useAlbumColors {
                    ColorPicker("Custom colour", selection: Binding(
                        get: { Color(nsColor: settings.customColor) },
                        set: { settings.customColor = NSColor($0) }), supportsOpacity: false)
                }
                Toggle("Spin the cover like a record", isOn: $settings.spinCover)
                slider("Sensitivity", $settings.sensitivity, 0.4...2.0)
            }

            Section("Vinyl Deck") {
                Text("Choose \"Vinyl Deck\" as the visualizer style to show a large record on the edge of your screen, half on and half off, with the song's cover as its label.")
                    .font(.caption).foregroundColor(.secondary)
                if settings.style != .vinyl {
                    Button("Switch to Vinyl Deck") { settings.style = .vinyl }
                }
                Picker("Record side", selection: $settings.vinylEdge) {
                    Text("Left edge").tag(0)
                    Text("Right edge").tag(1)
                }
                .pickerStyle(.segmented)
                Picker("Record colour", selection: $settings.vinylColor) {
                    ForEach(VinylColor.allCases) { Text($0.name).tag($0.rawValue) }
                }
                Toggle("Glow under the record", isOn: $settings.vinylGlow)
                slider("Record size", $settings.vinylScale, 0.6...1.4)
                slider("Up / down", $settings.vinylOffsetY, -0.35...0.35)
            }

            Section("Full screen (⌃⌥F)") {
                Picker("Background", selection: $settings.fullscreenWallpaper) {
                    Text("My wallpaper").tag(true)
                    Text("Blurred album cover").tag(false)
                }
                .pickerStyle(.segmented)
                Text("Desktop icons, the Dock, the menu bar and other windows are hidden in full screen. Press B to switch background, Esc to exit.")
                    .font(.caption).foregroundColor(.secondary)
            }

            Section("Ambient mode") {
                Toggle("Go full screen when I'm away and music is playing", isOn: $settings.ambientMode)
                HStack {
                    Text("After")
                    Slider(value: $settings.ambientMinutes, in: 1...15, step: 1)
                    Text("\(Int(settings.ambientMinutes)) min").monospacedDigit().frame(width: 50)
                }
                .disabled(!settings.ambientMode)
                Toggle("Keep the screen on while music plays", isOn: $settings.keepAwake)
                    .disabled(!settings.ambientMode)
                Text("Any key, click or mouse movement brings you back. With \"keep the screen on\", your Mac won't sleep or auto-lock while music plays; it sleeps and locks normally after the music stops. macOS doesn't let apps draw on the real lock screen, so this is the closest equivalent.")
                    .font(.caption).foregroundColor(.secondary)
            }

            Section("Lyrics") {
                HStack {
                    Text("Timing offset")
                    Slider(value: $settings.lyricsOffset, in: -1.5...1.5, step: 0.05)
                    Text(String(format: "%+.2fs", settings.lyricsOffset)).monospacedDigit().frame(width: 56)
                }
                Text("Synced lyrics come from LRCLIB. Nudge the offset if words land early or late.")
                    .font(.caption).foregroundColor(.secondary)
            }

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
                Text("Orbit listens to your Mac's sound output (via Screen & System Audio Recording) so the visuals follow the real music. Audio is analysed in memory and never recorded. After allowing it, quit and reopen Orbit.")
                    .font(.caption).foregroundColor(.secondary)
            }

            Section("Spotify") {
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

                VStack(alignment: .leading, spacing: 8) {
                    Text("Up Next queue (optional)").font(.headline)
                    Text("Needs a free Spotify developer app (Spotify Premium required by Spotify for developer apps). Everything else works without this.")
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
                            NSWorkspace.shared.open(URL(string: "https://developer.spotify.com/dashboard")!)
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

            Section("General") {
                Toggle("Open Orbit at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {}
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }))
                Text("Shortcuts: ⌃⌥F full screen · ⌃⌥M show/hide · ⌃⌥V next visualizer · ⌃⌥L lock/unlock · ⌃⌥P play/pause · ⌃⌥← / → previous/next")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 640)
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

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack {
            Text(title)
            Slider(value: value, in: range)
            Text(String(format: "%.2f", value.wrappedValue)).monospacedDigit().frame(width: 40)
        }
    }
}
