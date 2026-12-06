import SwiftUI
import AppKit

// MARK: - Model: the song as a conversation

struct ChatMessage: Identifiable, Equatable {
    enum Kind: Equatable { case card, chip, text, note }
    let id: Int
    let kind: Kind
    let side: Int             // 0 = them (left), 1 = you (right)
    let start: Double         // when the bubble appears
    let words: [String]
    let times: [Double]       // when each word is typed in
    let rich: Bool            // shows a header strip + details row
}

/// Turns timed lyrics into chat messages (cached per song).
final class ChatModel {
    static let shared = ChatModel()
    private(set) var messages: [ChatMessage] = []
    private var key = ""

    func update(track: TrackInfo?, lines: [LyricLine], timed: Bool, status: Lyrics.Status) {
        let k = "\(track?.id ?? "none")|\(timed)|\(lines.count)|\(lines.first?.time ?? -1)|\(status)"
        guard k != key else { return }
        key = k
        var out: [ChatMessage] = []
        var nextID = 0
        func add(_ kind: ChatMessage.Kind, side: Int, start: Double, words: [String], times: [Double], rich: Bool = false) {
            out.append(ChatMessage(id: nextID, kind: kind, side: side, start: start, words: words, times: times, rich: rich))
            nextID += 1
        }
        guard let t = track else { messages = []; return }

        // The song itself opens the chat, like a shared link.
        add(.card, side: 0, start: 0, words: [], times: [])
        if let feat = ChatModel.featured(in: t.name) {
            add(.chip, side: 0, start: 0.5, words: ["feat.", feat], times: [0.5, 0.5])
        }

        guard timed, !lines.isEmpty else {
            let note: String
            switch status {
            case .loading: note = "Looking for the lyrics…"
            case .instrumental: note = "Instrumental — just vibes 🎧"
            default: note = "No synced lyrics for this one 🎧"
            }
            let ws = note.split(separator: " ").map(String.init)
            add(.note, side: 1, start: 1.0, words: ws, times: ws.indices.map { 1.0 + Double($0) * 0.12 })
            messages = out
            return
        }

        let timedWords = LyricTiming.words(for: lines)
        var i = 0
        var side = 1
        var leftCount = 0
        for li in lines.indices {
            var ws: [TimedWord] = []
            while i < timedWords.count && timedWords[i].line < li { i += 1 }
            while i < timedWords.count && timedWords[i].line == li { ws.append(timedWords[i]); i += 1 }
            guard !ws.isEmpty else { continue }
            // Fast or long lines become several quick texts, like someone sending in bursts.
            let span = max(0.3, (ws.last?.time ?? 0) - (ws.first?.time ?? 0))
            let rate = Double(ws.count) / span
            let maxPer = rate > 3.2 ? 5 : 9
            let parts = Int((Double(ws.count) / Double(maxPer)).rounded(.up))
            let per = Int((Double(ws.count) / Double(max(1, parts))).rounded(.up))
            var s = 0
            while s < ws.count {
                let slice = Array(ws[s..<min(ws.count, s + per)])
                var rich = false
                if side == 0 {
                    leftCount += 1
                    rich = leftCount % 5 == 2
                }
                add(.text, side: side, start: slice[0].time, words: slice.map(\.text), times: slice.map(\.time), rich: rich)
                s += per
            }
            side = 1 - side
        }
        messages = out
    }

    /// "Song (feat. Someone)" → "Someone"
    static func featured(in title: String) -> String? {
        guard let r = title.range(of: #"[\(\[](feat|ft|with)\.?\s+([^\)\]]+)[\)\]]"#,
                                  options: [.regularExpression, .caseInsensitive]) else { return nil }
        var s = String(title[r])
        s = s.replacingOccurrences(of: #"^[\(\[](feat|ft|with)\.?\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: ")] "))
        return s.isEmpty ? nil : s
    }
}

// MARK: - Colours

struct ChatColors {
    let them: Color
    let themText: Color
    let you: Color
    let youText: Color
    let meta: Color

    static func make(scheme: Int, palette: Palette) -> ChatColors {
        if scheme == 1 {
            // From the album: your bubbles in the cover's main colour, theirs a dark tint of the second.
            let main = palette.glow
            let youText: Color = main.luminance > 0.62 ? .black : .white
            let dark = palette.glow2.blended(withFraction: 0.72, of: .black) ?? palette.glow2
            return ChatColors(them: Color(nsColor: dark), themText: Color(nsColor: palette.bar),
                              you: Color(nsColor: main), youText: youText,
                              meta: Color(nsColor: palette.bar).opacity(0.6))
        }
        // Classic iMessage (dark mode)
        return ChatColors(them: Color(red: 0.23, green: 0.23, blue: 0.24), themText: .white,
                          you: Color(red: 0.04, green: 0.52, blue: 1.0), youText: .white,
                          meta: Color.white.opacity(0.5))
    }
}

extension NSColor {
    /// Perceived brightness 0…1.
    var luminance: CGFloat {
        let c = usingColorSpace(.sRGB) ?? self
        return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
    }
}

// MARK: - Bubble pieces

struct BubbleTail: Shape {
    let right: Bool
    func path(in r: CGRect) -> Path {
        var p = Path()
        if right {
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY), control: CGPoint(x: r.minX, y: r.maxY))
            p.addQuadCurve(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.45), control: CGPoint(x: r.midX * 0.9, y: r.maxY))
        } else {
            p.move(to: CGPoint(x: r.maxX, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.45), control: CGPoint(x: r.maxX - r.width * 0.45, y: r.maxY))
        }
        p.closeSubpath()
        return p
    }
}

struct TypingDots: View {
    let t: Double
    let punch: Double
    let color: Color
    let dot: CGFloat
    var body: some View {
        HStack(spacing: dot * 0.6) {
            ForEach(0..<3) { i in
                let wave = max(0, sin(t * 7 - Double(i) * 0.9))
                Circle()
                    .fill(color.opacity(0.45 + 0.55 * wave))
                    .frame(width: dot, height: dot)
                    .offset(y: -CGFloat(wave * (0.35 + punch * 0.5)) * dot)
            }
        }
    }
}

// MARK: - The view

struct MessagesView: View {
    @ObservedObject var player = Player.shared
    @ObservedObject var lyrics = Lyrics.shared
    @ObservedObject var settings = Settings.shared
    let size: CGSize

    private struct Row: Identifiable, Equatable {
        let id: Int
        let message: ChatMessage
        let text: String
        let wordCount: Int
        let tail: Bool
        let receipt: String?
    }

    var body: some View {
        let model = ChatModel.shared
        model.update(track: player.track, lines: lyrics.lines, timed: lyrics.isTimed, status: lyrics.status)
        let colors = ChatColors.make(scheme: settings.chatScheme, palette: player.activePalette)
        let S = max(0.6, size.width / 1440)
        let columnW = min(size.width * 0.46, 760 * S)
        return TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !player.isPlaying)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let bands = AudioEngine.shared.bands(time: t, playing: player.isPlaying)
            let bass = AudioEngine.bass(bands)
            let _ = BeatDetector.shared.update(bass: bass, t: t)
            let punch = exp(-BeatDetector.shared.sinceBeat(t) * 6) * (player.isPlaying ? 1 : 0)
            let pos = lyrics.isTimed ? LyricTiming.position : player.position
            let st = state(model.messages, pos: pos)
            let rows = st.0
            let typing = st.1
            VStack(spacing: 6 * S) {
                ForEach(rows) { row in
                    rowView(row, colors: colors, S: S, columnW: columnW, glow: Double(bass))
                        .transition(.asymmetric(
                            insertion: .scale(scale: 0.55, anchor: row.message.side == 1 ? .bottomTrailing : .bottomLeading)
                                .combined(with: .opacity),
                            removal: .opacity))
                }
                if let side = typing {
                    HStack {
                        if side == 1 { Spacer(minLength: 0) }
                        TypingDots(t: t, punch: punch, color: side == 1 ? colors.youText : colors.themText, dot: 10 * S)
                            .padding(.horizontal, 16 * S).padding(.vertical, 13 * S)
                            .background(Capsule().fill(side == 1 ? colors.you : colors.them))
                        if side == 0 { Spacer(minLength: 0) }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.7, anchor: side == 1 ? .bottomTrailing : .bottomLeading)))
                }
            }
            .animation(.spring(response: 0.38, dampingFraction: 0.82), value: rows.map(\.id))
            .animation(.easeOut(duration: 0.2), value: typing)
            .frame(width: columnW)
            .frame(width: size.width, height: size.height * 0.74, alignment: .bottom)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.35),
                                         .init(color: .black, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .frame(width: size.width, height: size.height * 0.86, alignment: .bottom)
            .frame(width: size.width, height: size.height, alignment: .top)
        }
        .frame(width: size.width, height: size.height)
    }

    /// Which bubbles are on screen at `pos`, how much of each is typed, and whether someone is "typing".
    private func state(_ all: [ChatMessage], pos: Double) -> ([Row], Int?) {
        let shown = all.filter { $0.start <= pos }
        let recent = Array(shown.suffix(9))
        var rows: [Row] = []
        let lastYou = recent.last(where: { $0.side == 1 && $0.kind != .card })?.id
        for (k, m) in recent.enumerated() {
            let typed = m.kind == .card ? 0 : max(1, m.times.filter { $0 <= pos }.count)
            let text = m.words.prefix(typed).joined(separator: " ")
            let nextSide = k + 1 < recent.count ? recent[k + 1].side : -1
            var receipt: String? = nil
            if m.id == lastYou {
                receipt = k == recent.count - 1 ? "Delivered" : "Read \(MessagesView.clock())"
            }
            rows.append(Row(id: m.id, message: m, text: text, wordCount: typed,
                            tail: nextSide != m.side && m.kind != .card, receipt: receipt))
        }
        // "Typing…" shows during a pause before the next bubble.
        var typing: Int? = nil
        if let next = all.first(where: { $0.start > pos }), player.isPlaying {
            let lastWord = shown.last?.times.last ?? -10
            if next.start - pos < 2.2 && pos - lastWord > 0.6 { typing = next.side }
        }
        return (rows, typing)
    }

    private static func clock() -> String {
        let f = DateFormatter()
        f.dateFormat = "h:mm a"
        return f.string(from: Date())
    }

    @ViewBuilder
    private func rowView(_ row: Row, colors: ChatColors, S: CGFloat, columnW: CGFloat, glow: Double) -> some View {
        let right = row.message.side == 1
        VStack(alignment: right ? .trailing : .leading, spacing: 3 * S) {
            HStack(spacing: 0) {
                if right { Spacer(minLength: columnW * 0.18) }
                bubble(row, colors: colors, S: S, columnW: columnW)
                    .shadow(color: (right ? colors.you : colors.them).opacity(row.tail ? 0.25 + 0.3 * glow : 0),
                            radius: 18 * S)
                if !right { Spacer(minLength: columnW * 0.18) }
            }
            if let r = row.receipt {
                Text(r)
                    .font(.system(size: 12 * S, weight: .medium))
                    .foregroundColor(colors.meta)
                    .padding(.trailing, 6 * S)
            }
        }
    }

    @ViewBuilder
    private func bubble(_ row: Row, colors: ChatColors, S: CGFloat, columnW: CGFloat) -> some View {
        let m = row.message
        let right = m.side == 1
        let fill = right ? colors.you : colors.them
        let ink = right ? colors.youText : colors.themText
        let radius = 22 * S
        switch m.kind {
        case .card:
            HStack(spacing: 14 * S) {
                Group {
                    if let art = player.artwork {
                        Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Color.white.opacity(0.1)
                    }
                }
                .frame(width: 74 * S, height: 74 * S)
                .clipShape(RoundedRectangle(cornerRadius: 12 * S, style: .continuous))
                VStack(alignment: .leading, spacing: 3 * S) {
                    Text(player.track?.name ?? "").font(.system(size: 19 * S, weight: .bold)).lineLimit(1)
                    Text(player.track?.artist ?? "").font(.system(size: 15 * S, weight: .medium)).opacity(0.75).lineLimit(1)
                    HStack(spacing: 5 * S) {
                        Image(systemName: "music.note")
                        Text(player.track?.album ?? "").lineLimit(1)
                    }
                    .font(.system(size: 12 * S, weight: .medium))
                    .opacity(0.55)
                }
                .foregroundColor(ink)
                .frame(maxWidth: columnW * 0.5, alignment: .leading)
            }
            .padding(12 * S)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill))

        case .chip:
            Text(row.text)
                .font(.system(size: 15 * S, weight: .semibold))
                .foregroundColor(ink)
                .padding(.horizontal, 14 * S).padding(.vertical, 8 * S)
                .background(Capsule().fill(fill))

        case .text, .note:
            VStack(alignment: .leading, spacing: 0) {
                if m.rich, let art = player.artwork {
                    // Header strip from the cover, like a shared location / link preview.
                    Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                        .frame(height: 38 * S)
                        .frame(maxWidth: .infinity)
                        .clipped()
                        .overlay(LinearGradient(colors: [.clear, fill], startPoint: .top, endPoint: .bottom))
                }
                VStack(alignment: .leading, spacing: 4 * S) {
                    Text(row.text)
                        .font(.system(size: 24 * S, weight: .semibold))
                        .foregroundColor(ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .animation(.easeOut(duration: 0.12), value: row.wordCount)
                    if m.rich {
                        HStack(spacing: 5 * S) {
                            Image(systemName: "mappin.and.ellipse")
                            Text("\(player.track?.album ?? "") · \(player.track?.artist ?? "")").lineLimit(1)
                        }
                        .font(.system(size: 12 * S, weight: .medium))
                        .foregroundColor(ink.opacity(0.65))
                    }
                }
                .padding(.horizontal, 17 * S)
                .padding(.vertical, 11 * S)
            }
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background(alignment: right ? .bottomTrailing : .bottomLeading) {
                if row.tail {
                    BubbleTail(right: right)
                        .fill(fill)
                        .frame(width: 16 * S, height: 16 * S)
                        .offset(x: right ? 6 * S : -6 * S, y: 1 * S)
                }
            }
        }
    }
}
