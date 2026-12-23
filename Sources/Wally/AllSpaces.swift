import AppKit

/// Keeps macOS's "Show on all Spaces" on.
///
/// Setting a wallpaper from an app (NSWorkspace.setDesktopImageURL) turns "Show on all Spaces" off, so
/// macOS stores the choice per Space and copies it into a new entry for every Space that is ever created
/// (each full-screen window gets a fresh one). Those entries pile up by the thousand and slow down
/// WallpaperAgent and WindowServer. After Wally sets a wallpaper, this puts the store back into the shape
/// System Settings writes with "Show on all Spaces" on: one shared entry, no per-Space entries. It then
/// restarts WallpaperAgent so it reads the file, as other wallpaper tools do (no public API exists for this).
enum AllSpaces {
    private static let storeURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
    private static let queue = DispatchQueue(label: "wally.allspaces")
    private static let lock = NSLock()
    private static var _generation = 0
    private static var generation: Int { lock.lock(); defer { lock.unlock() }; return _generation }

    /// `urls`: display key → the file Wally just set on it. `primaryKey`: the display with the menu bar.
    static func promote(_ urls: [String: URL], primaryKey: String, log: @escaping (String) -> Void = { _ in }) {
        guard !urls.isEmpty, urls[primaryKey] != nil else { return }
        lock.lock(); _generation += 1; let gen = _generation; lock.unlock()
        queue.async {
            // Wait for WallpaperAgent to save the new choice (up to 4 s).
            var found: [String: NSMutableDictionary] = [:]
            for _ in 0..<20 {
                Thread.sleep(forTimeInterval: 0.2)
                guard gen == generation else { return }      // a newer change took over
                guard let (store, _) = read() else { continue }
                found = desktops(in: store, for: urls)
                if found.count == urls.count { break }
            }
            guard gen == generation, found.count == urls.count else {
                log("show on all Spaces: macOS hadn't saved the new wallpaper yet; left as is")
                return
            }
            Thread.sleep(forTimeInterval: 0.4)                // let the agent finish its write
            guard gen == generation else { return }
            _ = write(found, urls, primaryKey: primaryKey, cover: true, log: log)
        }
    }

    /// Rewrites the store so one shared entry covers every Space, then restarts WallpaperAgent.
    /// Returns false if nothing needed changing or the store couldn't be read or written.
    @discardableResult
    private static func write(_ found: [String: NSMutableDictionary], _ urls: [String: URL], primaryKey: String,
                              cover: Bool, log: (String) -> Void) -> Bool {
        guard let (store, format) = read(), let spaces = store["Spaces"] as? NSDictionary else { return false }
        if spaces.count == 0, isAlreadyShared(store, urls, primaryKey: primaryKey) { return false }

        let all = (store["AllSpacesAndDisplays"] as? NSMutableDictionary) ?? NSMutableDictionary()
        let idle = all["Idle"]
        all["Type"] = "individual"
        all["Desktop"] = found[primaryKey]
        store["AllSpacesAndDisplays"] = all
        store["Spaces"] = NSMutableDictionary()
        let displays = NSMutableDictionary()
        if urls.count > 1 {
            // Different pictures per display: keep one all-Spaces entry per display.
            for (key, desktop) in found {
                let entry: NSMutableDictionary = ["Type": "individual", "Desktop": desktop]
                if let idle { entry["Idle"] = idle }
                displays[key] = entry
            }
        }
        store["Displays"] = displays

        guard let data = try? PropertyListSerialization.data(fromPropertyList: store, format: format, options: 0),
              (try? data.write(to: storeURL, options: .atomic)) != nil else { return false }
        if cover {
            AgentRestart.restart()
        } else {
            AgentRestart.restartNow()
        }
        log("show on all Spaces: restored (\(spaces.count) per-Space entries cleared)")
        return true
    }

    /// Current pictures per display, from what macOS reports. Main thread.
    private static func currentURLs() -> (urls: [String: URL], primaryKey: String)? {
        guard let primary = NSScreen.screens.first else { return nil }
        var urls: [String: URL] = [:]
        for screen in NSScreen.screens {
            if let u = NSWorkspace.shared.desktopImageURL(for: screen), u.isFileURL { urls[displayKey(screen)] = u }
        }
        let key = displayKey(primary)
        return urls[key] == nil ? nil : (urls, key)
    }

    /// Same as restoreIfNeeded, but finishes before returning, with no waiting and no cover: for the
    /// moment the Mac is about to sleep (lid closed), when the screen is already off. Main thread.
    static func restoreBeforeSleep(log: (String) -> Void = { _ in }) {
        guard let (urls, primaryKey) = currentURLs(), let (store, _) = read() else { return }
        let found = desktops(in: store, for: urls)
        guard found.count == urls.count else { return }
        write(found, urls, primaryKey: primaryKey, cover: false, log: log)
    }

    /// Turns "Show on all Spaces" back on if a wallpaper change turned it off. Call at a quiet moment
    /// (see QuietTime): it restarts WallpaperAgent. Main thread.
    static func restoreIfNeeded(log: @escaping (String) -> Void = { _ in }) {
        guard let (urls, primaryKey) = currentURLs(), let (store, _) = read() else { return }
        let perSpace = (store["Spaces"] as? NSDictionary)?.count ?? 0
        guard perSpace > 0 || !isAlreadyShared(store, urls, primaryKey: primaryKey) else { return }
        promote(urls, primaryKey: primaryKey, log: log)
    }

    // MARK: Store helpers

    static func read() -> (NSMutableDictionary, PropertyListSerialization.PropertyListFormat)? {
        guard let data = try? Data(contentsOf: storeURL) else { return nil }
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: .mutableContainersAndLeaves, format: &format),
              let dict = plist as? NSMutableDictionary else { return nil }
        return (dict, format)
    }

    /// The file a saved Desktop entry points at.
    static func fileURL(of desktop: NSDictionary) -> URL? {
        guard let content = desktop["Content"] as? NSDictionary,
              let choice = (content["Choices"] as? [NSDictionary])?.first,
              let cfgData = choice["Configuration"] as? Data,
              let cfg = try? PropertyListSerialization.propertyList(from: cfgData, format: nil) as? NSDictionary,
              let url = cfg["url"] as? NSDictionary,
              let s = url["relative"] as? String else { return nil }
        return URL(string: s)?.standardizedFileURL
    }

    /// For each display, a saved Desktop entry showing Wally's file (from any Space or display slot).
    private static func desktops(in store: NSDictionary, for urls: [String: URL]) -> [String: NSMutableDictionary] {
        var slots: [(String?, NSDictionary)] = []   // (display key or nil for "Default", Desktop dict)
        func add(_ entry: Any?, key: String?) {
            if let e = entry as? NSDictionary, let d = e["Desktop"] as? NSDictionary { slots.append((key, d)) }
        }
        for case let space as NSDictionary in ((store["Spaces"] as? NSDictionary)?.allValues ?? []) {
            for (k, v) in (space["Displays"] as? NSDictionary) ?? [:] { add(v, key: k as? String) }
            add(space["Default"], key: nil)
        }
        for (k, v) in (store["Displays"] as? NSDictionary) ?? [:] { add(v, key: k as? String) }
        add(store["AllSpacesAndDisplays"], key: nil)

        var out: [String: NSMutableDictionary] = [:]
        for (key, url) in urls {
            let want = url.standardizedFileURL
            // Prefer the slot for this display; any slot with the same file is fine too.
            let match = slots.first { $0.0 == key && fileURL(of: $0.1) == want } ?? slots.first { fileURL(of: $0.1) == want }
            if let m = match?.1, let copy = m.mutableCopy() as? NSMutableDictionary { out[key] = copy }
        }
        return out
    }

    private static func isAlreadyShared(_ store: NSDictionary, _ urls: [String: URL], primaryKey: String) -> Bool {
        guard let all = store["AllSpacesAndDisplays"] as? NSDictionary, let d = all["Desktop"] as? NSDictionary,
              fileURL(of: d) == urls[primaryKey]?.standardizedFileURL else { return false }
        guard urls.count > 1 else { return true }
        let displays = (store["Displays"] as? NSDictionary) ?? [:]
        return urls.allSatisfy { key, url in
            ((displays[key] as? NSDictionary)?["Desktop"] as? NSDictionary).flatMap(fileURL(of:)) == url.standardizedFileURL
        }
    }
}
