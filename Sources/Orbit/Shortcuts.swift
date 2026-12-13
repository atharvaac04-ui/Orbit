import SwiftUI
import AppKit

// Every keyboard shortcut in one place: the ? overlay in full screen, the ⌃⌥/ window, and Settings.

enum ShortcutsList {
    struct Item {
        let keys: String
        let what: String
    }
    struct Group {
        let title: String
        let items: [Item]
    }

    static let groups: [Group] = [
        Group(title: "Anywhere", items: [
            Item(keys: "⌃⌥F", what: "Full screen"),
            Item(keys: "⌃⌥1 – 9", what: "Pick a visualizer"),
            Item(keys: "⌃⌥V", what: "Next visualizer"),
            Item(keys: "⌃⌥P", what: "Play / pause"),
            Item(keys: "⌃⌥← / →", what: "Previous / next track"),
            Item(keys: "⌃⌥M", what: "Hide / show Orbit"),
            Item(keys: "⌃⌥L", what: "Unlock widgets to move them"),
            Item(keys: "⌃⌥D", what: "Move Orbit to the next display"),
            Item(keys: "⌃⌥[ / ]", what: "Lyrics or music video earlier / later"),
            Item(keys: "⌃⌥H", what: "Music Video: small preview of the real video"),
            Item(keys: "⌃⌥/", what: "This list"),
        ]),
        Group(title: "In full screen", items: [
            Item(keys: "Space", what: "Play / pause"),
            Item(keys: "← / →", what: "Previous / next track"),
            Item(keys: "1 – 9", what: "Pick a visualizer"),
            Item(keys: "Tab", what: "Visualizer picker"),
            Item(keys: "V", what: "Next visualizer"),
            Item(keys: "C", what: "Colours (album or custom; Messages colours)"),
            Item(keys: "L", what: "Lyrics on / off"),
            Item(keys: "B", what: "Background: wallpaper or blurred cover"),
            Item(keys: "H", what: "Music Video: small preview"),
            Item(keys: "?", what: "This list"),
            Item(keys: "Esc", what: "Leave full screen"),
        ]),
    ]
}

struct ShortcutsView: View {
    var scale: CGFloat = 1

    var body: some View {
        HStack(alignment: .top, spacing: 40 * scale) {
            ForEach(ShortcutsList.groups, id: \.title) { group in
                VStack(alignment: .leading, spacing: 7 * scale) {
                    Text(group.title)
                        .font(.system(size: 15 * scale, weight: .bold))
                        .padding(.bottom, 4 * scale)
                    ForEach(group.items, id: \.keys) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 12 * scale) {
                            Text(item.keys)
                                .font(.system(size: 13 * scale, weight: .semibold, design: .monospaced))
                                .frame(width: 110 * scale, alignment: .leading)
                            Text(item.what)
                                .font(.system(size: 13 * scale))
                                .opacity(0.8)
                        }
                    }
                }
            }
        }
    }
}

/// The ? overlay in full screen.
struct ShortcutsOverlay: View {
    let s: CGFloat

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
            VStack(spacing: 18 * s) {
                ShortcutsView(scale: 1.15 * s)
                Text("Press any key to close")
                    .font(.system(size: 11 * s, weight: .semibold))
                    .opacity(0.5)
            }
            .padding(36 * s)
            .background(RoundedRectangle(cornerRadius: 18 * s).fill(Color.black.opacity(0.8)))
        }
        .foregroundColor(.white)
    }
}

/// ⌃⌥/ or "Keyboard Shortcuts…": a small window with the same list.
enum ShortcutsWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let hc = NSHostingController(rootView: ShortcutsView().padding(28))
            let w = NSWindow(contentViewController: hc)
            w.title = "Orbit Shortcuts"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// The Tab picker in full screen: one tile per visualizer.
struct VisualizerPickerOverlay: View {
    @ObservedObject var state: FullscreenState
    @ObservedObject var settings = Settings.shared
    let s: CGFloat

    var body: some View {
        VStack(spacing: 10 * s) {
            Spacer()
            HStack(spacing: 12 * s) {
                ForEach(Array(VisualizerStyle.allCases.enumerated()), id: \.offset) { pair in
                    tile(index: pair.offset, style: pair.element)
                }
            }
            .padding(16 * s)
            .background(RoundedRectangle(cornerRadius: 22 * s).fill(Color.black.opacity(0.75)))
            Text("← → choose    Return select    1 – 9 jump    Tab close")
                .font(.system(size: 11 * s, weight: .semibold))
                .opacity(0.55)
            Spacer().frame(height: 150 * s)
        }
        .foregroundColor(.white)
    }

    private func tile(index: Int, style: VisualizerStyle) -> some View {
        let highlighted = index == state.pickerIndex
        let current = style == settings.style
        return VStack(spacing: 8 * s) {
            Image(systemName: style.symbol)
                .font(.system(size: 28 * s))
            Text(style.name)
                .font(.system(size: 12 * s, weight: .semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.7)
            Text("\(index + 1)")
                .font(.system(size: 11 * s, weight: .bold, design: .monospaced))
                .opacity(0.55)
        }
        .padding(8 * s)
        .frame(width: 116 * s, height: 124 * s)
        .background(RoundedRectangle(cornerRadius: 14 * s).fill(Color.white.opacity(highlighted ? 0.3 : 0.08)))
        .overlay(RoundedRectangle(cornerRadius: 14 * s).stroke(Color.white.opacity(current ? 0.9 : 0), lineWidth: 2 * s))
        .contentShape(Rectangle())
        .onTapGesture {
            settings.style = style
            state.picker = false
        }
    }
}
