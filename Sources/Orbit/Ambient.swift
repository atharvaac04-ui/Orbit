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
    private var activityID: IOPMAssertionID = 0
    private var lastActivity: Date = .distantPast
    private var lastPlaying: Date = .distantPast
    private var notPlayingSince: Date?
    private var screenLocked = false
    private var screensAsleep = false

    func start() {
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t

        // Never fight a lock or sleep the user asked for.
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.screenLocked = true
        }
        dnc.addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.screenLocked = false
        }
        let wnc = NSWorkspace.shared.notificationCenter
        wnc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screensAsleep = true
        }
        wnc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screensAsleep = false
        }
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

        // Keep the screen on whenever music plays (not just in ambient mode), with a
        // one-minute grace after pausing so skipping or a short pause doesn't let it dim.
        if player.isPlaying { lastPlaying = Date() }
        let wantAwake = settings.keepAwake && !screenLocked && !screensAsleep
            && (player.isPlaying || Date().timeIntervalSince(lastPlaying) < 60)
        setKeepAwake(wantAwake)
        // The display assertion alone doesn't always stop the screen saver / auto-lock,
        // so also tell macOS the user is active. Skipped while ambient mode is still
        // waiting for you to go idle, so it can still kick in.
        if wantAwake && (!settings.ambientMode || fs.isOpen) {
            declareActivity()
        }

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

    private func declareActivity() {
        guard Date().timeIntervalSince(lastActivity) > 25 else { return }
        lastActivity = Date()
        // 0 = kIOPMUserActiveLocal (spelled numerically so it builds with every SDK).
        let local = unsafeBitCast(UInt32(0), to: IOPMUserActiveType.self)
        _ = IOPMAssertionDeclareUserActivity("Orbit is showing your music" as CFString, local, &activityID)
    }

    func stop() { setKeepAwake(false) }
}
