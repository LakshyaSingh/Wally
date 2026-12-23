import Foundation

/// Controls macOS's "Show menu bar background" setting (System Settings › Menu Bar, macOS 26+).
///
/// The setting lives in the global preference `SLSMenuBarUseBlurredAppearance`. Writing that key alone
/// doesn't redraw the menu bar, so we call the same SkyLight functions System Settings uses:
///   bool SLSGetMenuBarUseBlurredAppearance(void)
///   void SLSSetMenuBarUseBlurredAppearance(bool blurred, bool postNotification)
/// The setter stores the preference, tells WindowServer to update immediately, and notifies the system.
/// SkyLight is private, so it is loaded at runtime; if the symbols are missing the feature hides itself.
enum MenuBarBackground {
    private typealias GetFn = @convention(c) () -> Bool
    private typealias SetFn = @convention(c) (Bool, Bool) -> Void

    private static let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

    private static let getFn: GetFn? = {
        guard let handle, let sym = dlsym(handle, "SLSGetMenuBarUseBlurredAppearance") else { return nil }
        return unsafeBitCast(sym, to: GetFn.self)
    }()

    private static let setFn: SetFn? = {
        guard let handle, let sym = dlsym(handle, "SLSSetMenuBarUseBlurredAppearance") else { return nil }
        return unsafeBitCast(sym, to: SetFn.self)
    }()

    static var isAvailable: Bool { getFn != nil && setFn != nil }

    static var isOn: Bool { getFn?() ?? false }

    static func set(_ on: Bool) {
        guard let setFn, isOn != on else { return }
        setFn(on, true)
    }
}
