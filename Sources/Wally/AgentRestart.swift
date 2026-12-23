import AppKit

/// Restarts WallpaperAgent without a visible flash.
///
/// While WallpaperAgent restarts, the wallpaper disappears for a frame and the desktop flashes black.
/// So first each screen's current picture is shown in a window just above the wallpaper layer (and below
/// desktop icons and every app), the agent is restarted underneath it, and the cover fades away once the
/// new agent has drawn the wallpaper again.
enum AgentRestart {
    private static var covers: [NSWindow] = []
    private static var pendingFade: DispatchWorkItem?

    /// Safe to call from any thread.
    static func restart() {
        guard Thread.isMainThread else { DispatchQueue.main.async { restart() }; return }
        showCovers()
        // Give the window server a moment to put the covers on screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
                p.arguments = ["-TERM", "-U", "\(getuid())", "-x", "WallpaperAgent"]
                try? p.run()
                p.waitUntilExit()
                DispatchQueue.main.async { scheduleFade() }
            }
        }
    }

    /// Restarts at once without a cover, and returns when done (for when the screen is off).
    static func restartNow() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        p.arguments = ["-TERM", "-U", "\(getuid())", "-x", "WallpaperAgent"]
        try? p.run()
        p.waitUntilExit()
    }

    private static func showCovers() {
        pendingFade?.cancel()
        covers.forEach { $0.orderOut(nil) }
        covers = []
        for screen in NSScreen.screens {
            guard let url = NSWorkspace.shared.desktopImageURL(for: screen),
                  let image = NSImage(contentsOf: url) else { continue }
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
            w.ignoresMouseEvents = true
            w.isOpaque = true
            w.hasShadow = false
            w.backgroundColor = .black
            w.isReleasedWhenClosed = false
            w.animationBehavior = .none
            let view = NSImageView()
            view.image = image
            view.imageScaling = .scaleAxesIndependently   // renders are made at the display's exact size
            w.contentView = view
            w.setFrame(screen.frame, display: true)
            w.orderFrontRegardless()
            covers.append(w)
        }
    }

    private static func scheduleFade() {
        let work = DispatchWorkItem {
            let fading = covers
            covers = []
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.3
                fading.forEach { $0.animator().alphaValue = 0 }
            }, completionHandler: {
                fading.forEach { $0.orderOut(nil) }
            })
        }
        pendingFade = work
        // The new agent redraws within a few hundred milliseconds; keep a margin.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }
}
