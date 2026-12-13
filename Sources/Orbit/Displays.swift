import AppKit

/// Which screen Orbit lives on.
enum Displays {
    static func id(of screen: NSScreen) -> Int {
        let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return n?.intValue ?? 0
    }

    static func name(of screen: NSScreen) -> String {
        screen.localizedName
    }

    /// The chosen display, falling back to the main one if it's unplugged.
    static var target: NSScreen {
        let wanted = Settings.shared.displayID
        if wanted != 0, let s = NSScreen.screens.first(where: { id(of: $0) == wanted }) { return s }
        return NSScreen.main ?? NSScreen.screens[0]
    }

    /// Whether the chosen display is currently connected.
    static var targetConnected: Bool {
        let wanted = Settings.shared.displayID
        return wanted == 0 || NSScreen.screens.contains(where: { id(of: $0) == wanted })
    }

    /// Height of the menu bar on the target screen (0 if it has none).
    static var menuBarHeight: CGFloat {
        let s = target
        return max(0, s.frame.maxY - s.visibleFrame.maxY)
    }

    static func screen(withID id: Int) -> NSScreen? {
        NSScreen.screens.first { Self.id(of: $0) == id }
    }

    static func menuBarHeight(of s: NSScreen) -> CGFloat {
        max(0, s.frame.maxY - s.visibleFrame.maxY)
    }

    /// Screens other than Orbit's main one.
    static var otherScreens: [NSScreen] {
        let main = id(of: target)
        return NSScreen.screens.filter { id(of: $0) != main }
    }

    /// The visualizer an extra screen should show on the desktop, or nil for nothing.
    /// Each visualizer runs on one screen at a time (the main screen wins, then screens in order),
    /// and ASCII Art / Music Video count as one because they share an engine.
    static func extraStyle(forScreenID sid: Int) -> VisualizerStyle? {
        let s = Settings.shared
        guard sid != id(of: target), let raw = s.screenStyles[String(sid)], raw >= 0,
              let style = VisualizerStyle(rawValue: raw) else { return nil }
        func clash(_ a: VisualizerStyle, _ b: VisualizerStyle) -> Bool {
            a == b || (a.isAsciiFamily && b.isAsciiFamily)
        }
        if clash(style, s.style) { return nil }
        for other in otherScreens {
            let oid = id(of: other)
            if oid == sid { break }               // only screens earlier in the list can claim it first
            if let r = s.screenStyles[String(oid)], r >= 0, let o = VisualizerStyle(rawValue: r), clash(style, o) {
                return nil
            }
        }
        return style
    }

    /// ⌃⌥D: hop to the next connected display.
    static func cycle() {
        let screens = NSScreen.screens
        guard screens.count > 1 else { return }
        let current = screens.firstIndex(where: { id(of: $0) == id(of: target) }) ?? 0
        let next = screens[(current + 1) % screens.count]
        Settings.shared.displayID = next == screens.first ? 0 : id(of: next)
    }
}
