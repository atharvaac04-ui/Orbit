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

    /// ⌃⌥D: hop to the next connected display.
    static func cycle() {
        let screens = NSScreen.screens
        guard screens.count > 1 else { return }
        let current = screens.firstIndex(where: { id(of: $0) == id(of: target) }) ?? 0
        let next = screens[(current + 1) % screens.count]
        Settings.shared.displayID = next == screens.first ? 0 : id(of: next)
    }
}
