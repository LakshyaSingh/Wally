import AppKit

/// Runs a job at moments when changes to the desktop can't be seen: the screen locks, the display
/// sleeps, the screen saver starts, or nobody has touched the Mac for a few minutes.
/// Used for work that restarts WallpaperAgent, which briefly redraws the whole desktop.
final class QuietTime {
    static let idleAfter: TimeInterval = 5 * 60
    private let job: () -> Void
    private let beforeSleep: () -> Void
    private var tokens: [NSObjectProtocol] = []
    private var timer: Timer?
    private var ranWhileIdle = false
    private var pending: DispatchWorkItem?

    /// `beforeSleep` must finish quickly and synchronously: the Mac is about to sleep (lid closed).
    init(beforeSleep: @escaping () -> Void, _ job: @escaping () -> Void) {
        self.job = job
        self.beforeSleep = beforeSleep
        let ws = NSWorkspace.shared.notificationCenter
        tokens.append(ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.pending?.cancel()
            self?.beforeSleep()
        })
        tokens.append(ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.soon(after: 1)
        })
        let dnc = DistributedNotificationCenter.default()
        for name in ["com.apple.screenIsLocked", "com.apple.screensaver.didstart"] {
            tokens.append(dnc.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                self?.soon(after: 2)   // after the lock screen / screen saver has covered the desktop
            })
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.checkIdle() }
    }

    static var secondsIdle: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    private func checkIdle() {
        if QuietTime.secondsIdle >= QuietTime.idleAfter {
            guard !ranWhileIdle else { return }
            ranWhileIdle = true
            job()
        } else {
            ranWhileIdle = false
        }
    }

    private func soon(after delay: TimeInterval) {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.job() }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    deinit {
        tokens.forEach { DistributedNotificationCenter.default().removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
    }
}
