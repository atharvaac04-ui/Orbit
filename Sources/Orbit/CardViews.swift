import SwiftUI
import AppKit

// MARK: - Spinning record

struct SpinningDisc: View {
    @ObservedObject var player = Player.shared
    let size: CGFloat

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !player.isPlaying)) { _ in
            ZStack {
                Circle().fill(Color.black)
                CoverDisc(image: player.artwork, diameter: size * 0.94)
                // Vinyl grooves
                ForEach(1..<6) { i in
                    Circle().stroke(Color.black.opacity(0.18), lineWidth: 0.6)
                        .frame(width: size * (0.94 - CGFloat(i) * 0.12), height: size * (0.94 - CGFloat(i) * 0.12))
                }
                Circle().fill(Color.black.opacity(0.85)).frame(width: size * 0.12, height: size * 0.12)
                Circle().stroke(Color.white.opacity(0.25), lineWidth: 1).frame(width: size * 0.12, height: size * 0.12)
            }
            .frame(width: size, height: size)
            .rotationEffect(.degrees(player.position * 33))
            .shadow(color: Color(nsColor: player.activePalette.glow).opacity(0.5), radius: size * 0.12)
        }
    }
}

// MARK: - Small helpers

struct IconButton: View {
    let symbol: String
    var size: CGFloat = 11
    var help: String = ""
    let action: () -> Void
    @State private var hover = false

    init(symbol: String, size: CGFloat = 11, help: String = "", action: @escaping () -> Void) {
        self.symbol = symbol
        self.size = size
        self.help = help
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: size * 2.1, height: size * 2.1)
                .background(Circle().fill(Color.white.opacity(hover ? 0.22 : 0.1)))
                .foregroundColor(.white.opacity(hover ? 1 : 0.8))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }
}

struct ArtworkThumb: View {
    let url: URL?
    let size: CGFloat
    var body: some View {
        AsyncImage(url: url) { phase in
            if let img = phase.image {
                img.resizable().aspectRatio(contentMode: .fill)
            } else {
                Color.white.opacity(0.1)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
    }
}

// MARK: - Now playing + Up next card (bottom-left in the reference)

struct NowPlayingCard: View {
    @ObservedObject var player = Player.shared
    @ObservedObject var web = SpotifyWeb.shared
    @ObservedObject var settings = Settings.shared
    @State private var hover = false

    var body: some View {
        let s = CGFloat(settings.cardScale)
        HStack(alignment: .center, spacing: 16 * s) {
            SpinningDisc(size: 128 * s)
                .onTapGesture(count: 2) { player.playPause() }
            VStack(alignment: .leading, spacing: 7 * s) {
                toolbar(s)
                details(s)
            }
            .frame(width: 215 * s, alignment: .leading)
        }
        .padding(16 * s)
        .background(
            RoundedRectangle(cornerRadius: 22 * s, style: .continuous)
                .fill(Color.black.opacity(settings.backdrop + (hover ? 0.12 : 0)))
        )
        .shadow(color: .black.opacity(0.35), radius: 10)
        .onHover { h in withAnimation(.easeOut(duration: 0.2)) { hover = h } }
    }

    private func toolbar(_ s: CGFloat) -> some View {
        HStack(spacing: 6 * s) {
            IconButton(symbol: "arrow.clockwise", size: 9 * s, help: "Refresh") {
                player.poll()
                web.refreshQueue()
            }
            IconButton(symbol: "gearshape.fill", size: 9 * s, help: "Settings") {
                AppDelegate.shared?.openSettings()
            }
            IconButton(symbol: settings.locked ? "lock.fill" : "lock.open.fill", size: 9 * s,
                       help: settings.locked ? "Unlock to move widgets" : "Lock widgets") {
                settings.locked.toggle()
            }
            IconButton(symbol: "xmark", size: 9 * s, help: "Hide this card") {
                settings.showQueue = false
            }
        }
        .opacity(hover ? 1 : 0.55)
    }

    @ViewBuilder
    private func details(_ s: CGFloat) -> some View {
        if !player.spotifyInstalled {
            status("Spotify isn't installed", button: nil)
        } else if !player.spotifyRunning {
            status("Spotify is closed", button: ("Open Spotify", { player.openSpotify() }))
        } else if let err = player.lastError, player.track == nil {
            status(errorText(err), button: nil)
        } else if let t = player.track {
            nowPlaying(t, s)
        } else {
            status("Play something on Spotify", button: nil)
        }
    }

    private func errorText(_ err: String) -> String {
        if err.contains("Not authorized") || err.contains("-1743") || err.contains("not allowed") {
            return "Allow Orbit to control Spotify: System Settings › Privacy & Security › Automation"
        }
        return err
    }

    @ViewBuilder
    private func nowPlaying(_ t: TrackInfo, _ s: CGFloat) -> some View {
        let accent = Color(nsColor: player.activePalette.accent)
        Text("NOW PLAYING")
            .font(.system(size: 8.5 * s, weight: .heavy)).tracking(1.6 * s)
            .foregroundColor(accent)
        Text(t.name)
            .font(.system(size: 15 * s, weight: .bold)).lineLimit(1)
            .foregroundColor(.white)
        Text(t.artist)
            .font(.system(size: 11 * s, weight: .medium)).lineLimit(1)
            .foregroundColor(.white.opacity(0.65))
        controls(s, accent: accent)
        upNext(s)
    }

    @ViewBuilder
    private func upNext(_ s: CGFloat) -> some View {
        if web.connected {
            if !web.queue.isEmpty {
                Text("UP NEXT")
                    .font(.system(size: 8.5 * s, weight: .heavy)).tracking(1.6 * s)
                    .foregroundColor(.white.opacity(0.5))
                    .padding(.top, 3 * s)
                ForEach(web.queue.prefix(3)) { q in
                    queueRow(q, s)
                }
            }
        } else {
            Button { AppDelegate.shared?.openSettings() } label: {
                Text("Connect Spotify to see Up Next →")
                    .font(.system(size: 9.5 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(hover ? 0.75 : 0.4))
            }
            .buttonStyle(.plain)
            .padding(.top, 2 * s)
        }
    }

    private func queueRow(_ q: QueueItem, _ s: CGFloat) -> some View {
        HStack(spacing: 8 * s) {
            ArtworkThumb(url: q.imageURL, size: 24 * s)
            VStack(alignment: .leading, spacing: 0) {
                Text(q.name)
                    .font(.system(size: 11 * s, weight: .semibold)).lineLimit(1)
                    .foregroundColor(.white.opacity(0.92))
                Text(q.artist)
                    .font(.system(size: 9.5 * s)).lineLimit(1)
                    .foregroundColor(.white.opacity(0.55))
            }
        }
    }

    @ViewBuilder
    private func controls(_ s: CGFloat, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 6 * s) {
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.15))
                        Capsule().fill(accent).frame(width: max(2, g.size.width * CGFloat(player.progress)))
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onEnded { v in
                        guard let d = player.track?.duration else { return }
                        player.seek(to: max(0, min(1, Double(v.location.x / g.size.width))) * d)
                    })
                }
                .frame(height: 3 * s)
            }
            HStack(spacing: 14 * s) {
                Button { player.previous() } label: { Image(systemName: "backward.fill") }
                Button { player.playPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 15 * s, weight: .bold))
                }
                Button { player.next() } label: { Image(systemName: "forward.fill") }
            }
            .buttonStyle(.plain)
            .font(.system(size: 11 * s, weight: .bold))
            .foregroundColor(.white.opacity(0.9))
            .opacity(hover ? 1 : 0.7)
        }
    }

    private func status(_ text: String, button: (String, () -> Void)?) -> some View {
        VStack(alignment: .leading, spacing: 8 * CGFloat(settings.cardScale)) {
            Text(text)
                .font(.system(size: 12 * CGFloat(settings.cardScale), weight: .semibold))
                .foregroundColor(.white.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
            if let b = button {
                Button(b.0, action: b.1).controlSize(.small)
            }
        }
    }
}

// MARK: - Clock (top-right in the reference)

struct ClockWidget: View {
    @ObservedObject var settings = Settings.shared
    @ObservedObject var player = Player.shared

    var body: some View {
        let s = CGFloat(settings.clockScale)
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            VStack(alignment: .trailing, spacing: 2 * s) {
                Text(timeString(ctx.date))
                    .font(.system(size: 64 * s, weight: .ultraLight, design: .default).monospacedDigit())
                    .foregroundColor(.white.opacity(0.92))
                Text(dateString(ctx.date))
                    .font(.system(size: 10 * s, weight: .semibold)).tracking(2.5 * s)
                    .foregroundColor(.white.opacity(0.55))
            }
            .frame(width: 320 * s, alignment: .trailing)
            .shadow(color: Color(nsColor: player.activePalette.glow).opacity(0.35), radius: 14 * s)
            .padding(10 * s)
        }
    }

    private func timeString(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = settings.clock24h ? "HH:mm" : "h:mm"
        return f.string(from: d)
    }
    private func dateString(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "EEEE, d MMMM"
        return f.string(from: d).uppercased()
    }
}

// MARK: - Edit-mode chrome (drag to move)

struct WidgetChrome<Content: View>: View {
    let panel: WidgetPanel
    let label: String
    @ObservedObject var settings = Settings.shared
    let content: () -> Content
    @State private var startMouse: NSPoint?
    @State private var startOrigin: NSPoint?

    init(panel: WidgetPanel, label: String, @ViewBuilder content: @escaping () -> Content) {
        self.panel = panel
        self.label = label
        self.content = content
    }

    var body: some View {
        content()
            .overlay {
                if !settings.locked {
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 16)
                            .fill(Color.white.opacity(0.05))
                        Button { settings.locked = true } label: {
                            Text("Done")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(Capsule().fill(Color.white))
                                .foregroundColor(.black)
                        }
                        .buttonStyle(.plain)
                        .padding(8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        RoundedRectangle(cornerRadius: 16)
                            .strokeBorder(Color.white.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
                        Label("Drag to move · \(label)", systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Capsule().fill(Color.black.opacity(0.6)))
                            .foregroundColor(.white)
                            .padding(8)
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 1)
                            .onChanged { _ in
                                let mouse = NSEvent.mouseLocation
                                if startMouse == nil {
                                    startMouse = mouse
                                    startOrigin = panel.frame.origin
                                }
                                if let m0 = startMouse, let o0 = startOrigin {
                                    panel.setFrameOrigin(NSPoint(x: o0.x + mouse.x - m0.x, y: o0.y + mouse.y - m0.y))
                                }
                            }
                            .onEnded { _ in
                                startMouse = nil
                                startOrigin = nil
                                panel.saveOrigin()
                            }
                    )
                }
            }
    }
}
