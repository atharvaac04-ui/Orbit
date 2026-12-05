import AppKit
import IOKit.pwr_mgt

/// "Ambient mode": the closest thing to Orbit-on-the-lock-screen that macOS allows.
/// When you step away while music plays, Orbit takes over the screen like a screen saver.
/// Any key, click or mouse movement brings you straight back to what you were doing.
final class Ambient {
    static let shared = Ambient()

    private var timer: Timer?
    private var assertionID: IOPMAssertionID = 0
    private var holdingAwake = false
    private var notPlayingSince: Date?

    func start() {
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Seconds since the last keyboard/mouse/trackpad input anywhere on the Mac.
    static var idleSeconds: Double {
        guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }

    private func tick() {
        let settings = Settings.shared
        let player = Player.shared
        let fs = FullscreenController.shared

        // While the ambient view is up and music plays, optionally keep the display on.
        setKeepAwake(settings.keepAwake && fs.isOpen && fs.isAmbient && player.isPlaying)

        if fs.isOpen && fs.isAmbient {
            // Music stopped for a while → step aside so the Mac can sleep and lock as usual.
            if player.isPlaying {
                notPlayingSince = nil
            } else {
                if notPlayingSince == nil { notPlayingSince = Date() }
                if let since = notPlayingSince, Date().timeIntervalSince(since) > 45 {
                    fs.close()
                    notPlayingSince = nil
                }
            }
            return
        }
        notPlayingSince = nil

        guard settings.ambientMode, player.isPlaying, !fs.isOpen else { return }
        if Ambient.idleSeconds >= settings.ambientMinutes * 60 {
            fs.open(ambient: true)
        }
    }

    private func setKeepAwake(_ on: Bool) {
        if on && !holdingAwake {
            let result = IOPMAssertionCreateWithName("PreventUserIdleDisplaySleep" as CFString,
                                                     IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                     "Orbit is showing your music" as CFString,
                                                     &assertionID)
            holdingAwake = result == 0
        } else if !on && holdingAwake {
            _ = IOPMAssertionRelease(assertionID)
            holdingAwake = false
        }
    }

    func stop() { setKeepAwake(false) }
}
