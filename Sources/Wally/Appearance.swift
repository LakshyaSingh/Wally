import AppKit

/// Light & Dark wallpapers: switch automatically when macOS changes appearance.
extension Store {
    static var systemIsDark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// The wallpaper chosen for the current appearance, if the feature is on and both are set.
    var appearanceWallpaperID: UUID? {
        let a = state.appearance
        guard a.enabled, let id = Store.systemIsDark ? a.dark : a.light, wallpaper(id) != nil else { return nil }
        return id
    }

    /// Shows the Light or Dark wallpaper when macOS has changed appearance since the last time.
    ///
    /// Only the change itself switches wallpapers. A wallpaper you pick afterwards stays until the next
    /// change, so this can safely run at every wake, launch and display change.
    /// `force` is for when the setting itself was edited. Returns true if it changed the wallpaper.
    @discardableResult
    func applyAppearance(force: Bool = false) -> Bool {
        guard state.appearance.enabled else { return false }
        let dark = Store.systemIsDark
        guard force || state.appearance.appliedDark != dark else { return false }
        state.appearance.appliedDark = dark
        defer { save() }
        guard let id = appearanceWallpaperID else { return false }
        let shown = mode == .each ? displays.map(\.id) : ["all"]
        let changes = shown.contains { currentID(for: $0) != id }
        // Every saved display too, so one that is unplugged now doesn't come back with the old picture.
        for k in Set(shown).union(state.assignments.keys).union(["all"]) { state.assignments[k] = id }
        guard changes else { return false }
        shown.forEach(resetSlideshowClock)
        apply()
        return true
    }

    /// Picks (or clears) the wallpaper for one appearance. Choosing both turns the feature on.
    func setAppearanceWallpaper(_ id: UUID?, dark: Bool) {
        let wasOn = state.appearance.enabled
        if dark { state.appearance.dark = id } else { state.appearance.light = id }
        if id != nil, state.appearance.light != nil, state.appearance.dark != nil { state.appearance.enabled = true }
        save()
        // Editing the other appearance's wallpaper shouldn't touch what's on screen now.
        if !wasOn || dark == Store.systemIsDark { applyAppearance(force: true) }
    }

    func setAppearanceEnabled(_ on: Bool) {
        state.appearance.enabled = on
        save()
        applyAppearance(force: true)
    }
}

/// Calls back on the main thread whenever macOS switches between Light and Dark.
final class AppearanceWatcher {
    private var kvo: NSKeyValueObservation?
    private var token: NSObjectProtocol?
    private var lastDark: Bool

    init(_ changed: @escaping (Bool) -> Void) {
        lastDark = Store.systemIsDark
        let check: () -> Void = { [weak self] in
            guard let self else { return }
            let dark = Store.systemIsDark
            guard dark != self.lastDark else { return }
            self.lastDark = dark
            changed(dark)
        }
        kvo = NSApp.observe(\.effectiveAppearance, options: [.new]) { _, _ in DispatchQueue.main.async(execute: check) }
        // Backup signal; the app's appearance can update a moment after this arrives.
        token = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { _ in DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: check) }
    }

    deinit {
        if let token { DistributedNotificationCenter.default().removeObserver(token) }
    }
}
