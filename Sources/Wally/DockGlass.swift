import AppKit

/// Controls macOS's Liquid Glass level (System Settings › Appearance › Liquid Glass, macOS 27).
///
/// There is no Dock-only blur in macOS. The Liquid Glass slider is the closest control: the Dock changes
/// the most, but other glass (sidebars, toolbars) follows too. The slider is stored in the global
/// preference `NSGlassTintAmount`, a number from 0 (clear) to 1 (most frosted).
///
/// Writing the preference alone doesn't redraw anything. System Settings then posts a SkyLight
/// "coordinated distributed notification" of type 12 (`kSLSCoordinatedGlassAppearanceSettingsChange…`),
/// which tells the Dock and every app to re-read it live. We do the same, stepping the value over a
/// short ease-in-out so the glass fades between levels instead of jumping.
///   void SLSPostCoordinatedDistributedNotification(uint32 unused, uint32 type, double timeout, block completion)
/// If that symbol is missing, we fall back to restarting the Dock.
enum DockGlass {
    private static let key = "NSGlassTintAmount" as CFString
    private static let glassChangedType: UInt32 = 12

    static let presets: [(String, Double)] = [("Clear", 0), ("Medium", 0.5), ("Frosted", 1)]

    private typealias PostFn = @convention(c) (UInt32, UInt32, Double, @convention(block) () -> Void) -> Void
    private static let postFn: PostFn? = {
        guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let sym = dlsym(h, "SLSPostCoordinatedDistributedNotification") else { return nil }
        return unsafeBitCast(sym, to: PostFn.self)
    }()

    static var level: Double {
        let v = CFPreferencesCopyValue(key, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return (v as? NSNumber)?.doubleValue ?? 0
    }

    // MARK: Setting

    private static var animation: Timer?

    /// Moves the glass to `value`, fading over `duration` seconds (0 = immediately).
    static func set(_ value: Double, duration: Double = 0.45) {
        let target = min(1, max(0, value))
        animation?.invalidate()
        animation = nil
        let start = level
        guard abs(start - target) > 0.001 else { return }

        guard postFn != nil else {
            write(target)
            restartDock()
            return
        }
        guard duration > 0 else { write(target); notify(); return }

        let began = Date()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { t in
            let p = min(1, Date().timeIntervalSince(began) / duration)
            let eased = p < 0.5 ? 2 * p * p : 1 - pow(-2 * p + 2, 2) / 2   // ease-in-out
            write(start + (target - start) * eased)
            notify()
            if p >= 1 { t.invalidate(); if animation === t { animation = nil } }
        }
        animation = timer
        RunLoop.main.add(timer, forMode: .common)
        timer.fire()
    }

    private static func write(_ v: Double) {
        CFPreferencesSetValue(key, NSNumber(value: Float(v)), kCFPreferencesAnyApplication,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    private static func notify() {
        postFn?(0, glassChangedType, 0.5, {})
    }

    /// Fallback when the live notification isn't available: the Dock reads the level on launch.
    private static func restartDock() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p.arguments = ["Dock"]
        try? p.run()
    }

    static func label(_ value: Double) -> String {
        presets.min(by: { abs($0.1 - value) < abs($1.1 - value) })?.0 ?? "Clear"
    }
}
