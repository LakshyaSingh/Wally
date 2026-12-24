import AppKit
import CryptoKit
import Observation
import UniformTypeIdentifiers

struct DisplayInfo: Identifiable, Equatable {
    let id: String          // stable display UUID
    let name: String
    let frame: CGRect
    let scale: CGFloat
}

func displayKey(_ screen: NSScreen) -> String {
    let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
    let did = CGDirectDisplayID(num?.uint32Value ?? 0)
    if let uuid = CGDisplayCreateUUIDFromDisplayID(did)?.takeRetainedValue(),
       let s = CFUUIDCreateString(nil, uuid) as String? {
        return s
    }
    return "display-\(did)"
}

@Observable
final class Store {
    var state = AppState()
    var route: Route = .grid
    var dragging: UUID?
    var displays: [DisplayInfo] = []
    var busyImporting = false
    var menuBarBackgroundOn = MenuBarBackground.isOn
    var dockGlassLevel = DockGlass.level

    @ObservationIgnored private var applyGeneration = 0
    @ObservationIgnored private(set) var lastURLs: [String: URL] = [:]
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var saveWork: DispatchWorkItem?
    @ObservationIgnored private var applyWork: DispatchWorkItem?
    @ObservationIgnored private let renderQueue = DispatchQueue(label: "wally.render", qos: .userInitiated)

    let baseDir: URL
    let libraryDir: URL
    let thumbsDir: URL
    let renderedDir: URL
    private var stateURL: URL { baseDir.appendingPathComponent("state.json") }

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        baseDir = support.appendingPathComponent("Wally", isDirectory: true)
        libraryDir = baseDir.appendingPathComponent("Library", isDirectory: true)
        thumbsDir = baseDir.appendingPathComponent("Thumbs", isDirectory: true)
        renderedDir = baseDir.appendingPathComponent("Rendered", isDirectory: true)
        for d in [baseDir, libraryDir, thumbsDir, renderedDir] {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        load()
        refreshDisplays()
    }

    // MARK: Persistence

    private func load() {
        guard let data = try? Data(contentsOf: stateURL),
              let s = try? JSONDecoder().decode(AppState.self, from: data) else { return }
        state = s
        // Drop entries whose file vanished.
        state.wallpapers.removeAll { !FileManager.default.fileExists(atPath: fileURL($0).path) }
    }

    /// Re-reads state.json (used by the background helper, since the app may have changed it).
    func reloadFromDisk() { load() }

    func save() {
        saveWork?.cancel()
        let snapshot = state
        let url = stateURL
        let work = DispatchWorkItem {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? enc.encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
        saveWork = work
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    /// Writes a pending save right away (when quitting, so the last choice isn't lost).
    func saveNow() {
        guard let work = saveWork else { return }
        work.perform()
        work.cancel()   // or the delayed one would write the same thing again later, over newer changes
        saveWork = nil
    }

    func fileURL(_ w: Wallpaper) -> URL { libraryDir.appendingPathComponent(w.file) }
    func thumbURL(_ id: UUID) -> URL { thumbsDir.appendingPathComponent("\(id.uuidString).jpg") }
    func wallpaper(_ id: UUID?) -> Wallpaper? {
        guard let id else { return nil }
        return state.wallpapers.first { $0.id == id }
    }

    // MARK: Displays

    func refreshDisplays() {
        displays = NSScreen.screens.map {
            DisplayInfo(id: displayKey($0), name: $0.localizedName, frame: $0.frame, scale: $0.backingScaleFactor)
        }
    }

    var hasMultipleDisplays: Bool { displays.count > 1 }

    /// Effective mode: with one display everything behaves like "same".
    var mode: DisplayMode { hasMultipleDisplays ? state.displayMode : .same }

    var targetDisplayKey: String {
        if let t = state.targetDisplay, displays.contains(where: { $0.id == t }) { return t }
        return displays.first?.id ?? "all"
    }

    /// The assignment / slideshow key that clicks and the footer act on.
    var activeKey: String { mode == .each ? targetDisplayKey : "all" }

    func currentID(for key: String) -> UUID? {
        state.assignments[key] ?? (key == "all" ? nil : state.assignments["all"])
    }

    func keyUnderPointer() -> String {
        guard mode == .each else { return "all" }
        let p = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) {
            return displayKey(screen)
        }
        return targetDisplayKey
    }

    func setMode(_ m: DisplayMode) {
        guard state.displayMode != m else { return }
        // Seed per-display assignments from the shared one so nothing jumps.
        if m == .each, let shared = state.assignments["all"] {
            for d in displays where state.assignments[d.id] == nil { state.assignments[d.id] = shared }
        }
        if m != .each, state.assignments["all"] == nil, let first = state.assignments[targetDisplayKey] {
            state.assignments["all"] = first
        }
        state.displayMode = m
        save()
        apply()
    }

    func setTarget(_ key: String) {
        state.targetDisplay = key
        save()
    }

    // MARK: Selection

    func select(_ id: UUID, key: String? = nil) {
        let k = key ?? activeKey
        state.assignments[k] = id
        resetSlideshowClock(k)
        save()
        apply()
    }

    func advance(_ key: String, _ dir: Direction, applyNow: Bool = true) {
        let ids = state.wallpapers.map(\.id)
        guard !ids.isEmpty else { return }
        let cur = currentID(for: key)
        let idx = cur.flatMap { ids.firstIndex(of: $0) }
        let next: UUID
        switch dir {
        case .next: next = ids[((idx ?? -1) + 1) % ids.count]
        case .previous: next = ids[((idx ?? 0) - 1 + ids.count) % ids.count]
        case .random:
            let pool = ids.filter { $0 != cur }
            next = pool.randomElement() ?? ids[0]
        }
        state.assignments[key] = next
        save()
        if applyNow { apply() }
    }

    func hotkey(_ action: HotKeyAction) {
        let key = keyUnderPointer()
        switch action {
        case .next: advance(key, .next)
        case .previous: advance(key, .previous)
        case .random: advance(key, .random)
        }
        resetSlideshowClock(key)
        save()
    }

    // MARK: Library management

    func move(_ id: UUID, before target: UUID) {
        guard id != target,
              let from = state.wallpapers.firstIndex(where: { $0.id == id }),
              let to = state.wallpapers.firstIndex(where: { $0.id == target }) else { return }
        let item = state.wallpapers.remove(at: from)
        state.wallpapers.insert(item, at: to)
    }

    func remove(_ id: UUID) {
        guard let w = wallpaper(id) else { return }
        discardRenders(renders(of: w))   // before the file goes: a render's name depends on it
        try? FileManager.default.removeItem(at: fileURL(w))
        try? FileManager.default.removeItem(at: thumbURL(id))
        state.wallpapers.removeAll { $0.id == id }
        for (k, v) in state.assignments where v == id { state.assignments.removeValue(forKey: k) }
        if state.appearance.light == id { state.appearance.light = nil; state.appearance.enabled = false }
        if state.appearance.dark == id { state.appearance.dark = nil; state.appearance.enabled = false }
        save()
    }

    func rename(_ id: UUID, to name: String) {
        guard let i = state.wallpapers.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        state.wallpapers[i].name = trimmed
        save()
    }

    func updateFit(_ id: UUID, display: String?, _ fit: FitSetting) {
        guard let i = state.wallpapers.firstIndex(where: { $0.id == id }) else { return }
        discardRenders(renders(of: state.wallpapers[i]))
        if let display { state.wallpapers[i].displayFits[display] = fit } else { state.wallpapers[i].fit = fit }
        save()
    }

    func clearDisplayFit(_ id: UUID, display: String) {
        guard let i = state.wallpapers.firstIndex(where: { $0.id == id }) else { return }
        discardRenders(renders(of: state.wallpapers[i]))
        state.wallpapers[i].displayFits.removeValue(forKey: display)
        save()
    }

    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp", "gif", "bmp", "avif", "jxl"]

    private static func isImage(_ url: URL) -> Bool {
        if let t = UTType(filenameExtension: url.pathExtension.lowercased()), t.conforms(to: .image) { return true }
        return imageExtensions.contains(url.pathExtension.lowercased())
    }

    /// Copies images (and images inside folders) into Wally's own library.
    func importURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        busyImporting = true
        let libraryDir = self.libraryDir
        DispatchQueue.global(qos: .userInitiated).async {
            var files: [URL] = []
            let fm = FileManager.default
            for url in urls {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
                if isDir.boolValue {
                    let e = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey],
                                          options: [.skipsHiddenFiles, .skipsPackageDescendants])
                    while let f = e?.nextObject() as? URL {
                        if Store.isImage(f) { files.append(f) }
                    }
                } else if Store.isImage(url) {
                    files.append(url)
                }
            }
            files.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

            var added: [Wallpaper] = []
            for f in files {
                let id = UUID()
                let ext = f.pathExtension.isEmpty ? "jpg" : f.pathExtension.lowercased()
                let dest = libraryDir.appendingPathComponent("\(id.uuidString).\(ext)")
                do { try fm.copyItem(at: f, to: dest) } catch { continue }
                guard Renderer.pixelSize(dest) != nil else { try? fm.removeItem(at: dest); continue }
                self.makeThumbnail(id: id, source: dest)
                added.append(Wallpaper(id: id, file: dest.lastPathComponent, name: f.deletingPathExtension().lastPathComponent))
            }
            DispatchQueue.main.async {
                self.state.wallpapers.append(contentsOf: added)
                self.busyImporting = false
                self.save()
                if self.state.assignments.isEmpty, let first = added.first { self.select(first.id) }
            }
        }
    }

    func makeThumbnail(id: UUID, source: URL) {
        if let img = Renderer.loadImage(source, maxPixel: 640) {
            Renderer.writeJPEG(img, to: thumbURL(id), quality: 0.85)
        }
    }

    // MARK: Applying

    func applySoon() {
        applyWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.apply() }
        applyWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    private struct Job {
        let key: String
        let wallpaper: Wallpaper
        let canvas: CGSize
        let region: CGRect
        let outPixels: CGSize
        let fit: FitSetting
        var frame = 0   // which picture of a dynamic wallpaper
    }

    private func currentJobs(showing only: Wallpaper? = nil) -> [Job] {
        let screens = displays
        guard !screens.isEmpty else { return [] }
        var jobs: [Job] = []

        func px(_ d: DisplayInfo) -> CGSize { CGSize(width: d.frame.width * d.scale, height: d.frame.height * d.scale) }

        switch mode {
        case .same:
            guard let w = only ?? wallpaper(state.assignments["all"]) else { return [] }
            for d in screens {
                jobs.append(Job(key: d.id, wallpaper: w, canvas: d.frame.size,
                                region: CGRect(origin: .zero, size: d.frame.size),
                                outPixels: px(d), fit: w.displayFits[d.id] ?? w.fit))
            }
        case .each:
            for d in screens {
                guard let w = only ?? wallpaper(currentID(for: d.id)) else { continue }
                jobs.append(Job(key: d.id, wallpaper: w, canvas: d.frame.size,
                                region: CGRect(origin: .zero, size: d.frame.size),
                                outPixels: px(d), fit: w.displayFits[d.id] ?? w.fit))
            }
        case .span:
            guard let w = only ?? wallpaper(state.assignments["all"]) else { return [] }
            let union = screens.dropFirst().reduce(screens[0].frame) { $0.union($1.frame) }
            for d in screens {
                let region = d.frame.offsetBy(dx: -union.minX, dy: -union.minY)
                jobs.append(Job(key: d.id, wallpaper: w, canvas: union.size, region: region,
                                outPixels: px(d), fit: w.fit))
            }
        }
        for i in jobs.indices {
            guard let dynamic = SourceInfo.of(fileURL(jobs[i].wallpaper)).dynamic else { continue }
            jobs[i].frame = dynamic.frame(dark: Store.systemIsDark)
        }
        return jobs
    }

    // MARK: Dynamic wallpapers

    /// Dynamic wallpapers on screen now (or that would be, once Wally's desktop is showing).
    private var currentDynamic: [DynamicWallpaper] {
        Set(currentJobs().map { fileURL($0.wallpaper) }).compactMap { SourceInfo.of($0).dynamic }
    }

    var hasTimedWallpaper: Bool { currentDynamic.contains(where: \.changesWithTime) }

    @ObservationIgnored private var lastDynamicAttempt: Set<URL> = []

    /// Moves a dynamic wallpaper on to the picture for this time of day or appearance, if that has changed.
    @discardableResult
    func refreshDynamic() -> Bool {
        guard !currentDynamic.isEmpty else { return false }
        let wanted = currentJobs().map { ($0.key, Store.renderURL($0, source: fileURL($0.wallpaper), defaultFit: state.defaultFit, in: renderedDir)) }
        let urls = Set(wanted.map(\.1))
        // Trying the same thing twice means it can't be drawn; don't keep at it.
        guard wanted.contains(where: { lastURLs[$0.0] != $0.1 }), urls != lastDynamicAttempt else { return false }
        lastDynamicAttempt = urls
        apply()
        return true
    }

    private static func renderURL(_ j: Job, source: URL, defaultFit: FitMode, in dir: URL) -> URL {
        let safeKey = j.key.replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent("\(safeKey)-\(renderSignature(j, source: source, defaultFit: defaultFit)).jpg")
    }

    /// Points `lastURLs` at the wallpapers the saved state asks for now. The helper needs this because the
    /// app may have changed the wallpaper since the helper last applied one. False if one isn't rendered yet.
    func adoptCurrentRenders() -> Bool {
        refreshDisplays()
        var ready = true
        for j in currentJobs() {
            let url = Store.renderURL(j, source: fileURL(j.wallpaper), defaultFit: state.defaultFit, in: renderedDir)
            if FileManager.default.fileExists(atPath: url.path) { lastURLs[j.key] = url } else { ready = false }
        }
        return ready
    }

    func apply() {
        refreshDisplays()
        let jobs = currentJobs()
        guard !jobs.isEmpty else { return }

        applyGeneration += 1
        let gen = applyGeneration
        let defaultFit = state.defaultFit
        let renderedDir = self.renderedDir
        let urlsByID = Dictionary(jobs.map { ($0.wallpaper.id, fileURL($0.wallpaper)) }, uniquingKeysWith: { a, _ in a })

        renderQueue.async {
            // Reuse renders that already exist; only render what's new.
            var results: [(String, URL)] = []
            var toRender: [(Job, URL)] = []
            for j in jobs {
                guard let src = urlsByID[j.wallpaper.id] else { continue }
                let url = Store.renderURL(j, source: src, defaultFit: defaultFit, in: renderedDir)
                if FileManager.default.fileExists(atPath: url.path) {
                    // Mark as newest so the helper and cleanup treat it as current.
                    try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
                    results.append((j.key, url))
                } else {
                    toRender.append((j, url))
                }
            }

            // Load each source once, big enough for the largest canvas that uses it.
            var need: [UUID: CGFloat] = [:]
            for (j, _) in toRender {
                let k = j.outPixels.width / j.region.width
                need[j.wallpaper.id] = max(need[j.wallpaper.id] ?? 0, max(j.canvas.width, j.canvas.height) * k)
            }
            let frames = Dictionary(toRender.map { ($0.0.wallpaper.id, $0.0.frame) }, uniquingKeysWith: { a, _ in a })
            var images: [UUID: CGImage] = [:]
            var blurs: [UUID: CGImage] = [:]
            for (id, maxPx) in need {
                guard let url = urlsByID[id], let img = Renderer.loadImage(url, maxPixel: maxPx, frame: frames[id] ?? 0) else { continue }
                images[id] = img
            }

            for (j, url) in toRender {
                guard let img = images[j.wallpaper.id], let src = urlsByID[j.wallpaper.id] else { continue }
                let wide = SourceInfo.of(src).wideColor
                let fit = Renderer.resolve(j.fit, defaultMode: defaultFit,
                                           imageSize: CGSize(width: img.width, height: img.height), canvas: j.canvas)
                if case .extend = fit, blurs[j.wallpaper.id] == nil { blurs[j.wallpaper.id] = Renderer.blurred(img, wide: wide) }
                guard let out = Renderer.render(img, blur: blurs[j.wallpaper.id], canvas: j.canvas, region: j.region,
                                                outPixels: j.outPixels, fit: fit, wide: wide) else { continue }
                if Renderer.writeJPEG(out, to: url) { results.append((j.key, url)) }
            }

            DispatchQueue.main.async {
                guard gen == self.applyGeneration else { return }
                // Leave full-screen Spaces alone: changing the picture there can show as a flash when the
                // window closes. The Space-change check sets it once the desktop is back.
                let covered = Store.screensInFullScreen()
                for (key, url) in results {
                    self.lastURLs[key] = url
                    if let screen = NSScreen.screens.first(where: { displayKey($0) == key }),
                       !covered.contains(where: { $0.intersects(Store.cgFrame(of: screen)) }) {
                        self.setDesktop(url, on: screen)
                    }
                }
                self.cleanupRendered()
                self.applyMenuBarPreference()
            }
        }
    }

    /// Sets the wallpaper only if this screen isn't already showing exactly this file.
    /// macOS doesn't skip repeats itself: each call costs WallpaperAgent seconds of CPU and saves
    /// another entry for the current Space.
    @discardableResult
    private func setDesktop(_ url: URL, on screen: NSScreen) -> Bool {
        if NSWorkspace.shared.desktopImageURL(for: screen)?.standardizedFileURL == url.standardizedFileURL { return false }
        let opts: [NSWorkspace.DesktopImageOptionKey: Any] = [
            .imageScaling: NSNumber(value: NSImageScaling.scaleProportionallyUpOrDown.rawValue),
            .allowClipping: true,
        ]
        do {
            try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: opts)
            return true
        } catch {
            NSLog("Wally: failed to set wallpaper: \(error)")
            return false
        }
    }

    /// Optional logger (the helper writes to its log file).
    @ObservationIgnored var log: ((String) -> Void)?

    /// Puts macOS's wallpaper store back in order: "Show on all Spaces" on again (a wallpaper change turns
    /// it off), which also clears the per-Space entries that pile up. It restarts WallpaperAgent, so this
    /// only runs at quiet moments (QuietTime).
    func tidyWallpaperStore() { AllSpaces.restoreIfNeeded(log: log ?? { _ in }) }

    /// The instant version, for the moment the Mac goes to sleep.
    func tidyWallpaperStoreBeforeSleep() { AllSpaces.restoreBeforeSleep(log: log ?? { _ in }) }

    /// Re-applies the last rendered images (used when switching Spaces).
    ///
    /// Only touches a screen when it is actually showing the wrong picture and its desktop is visible.
    /// Every call to setDesktopImageURL makes macOS save an entry for the current Space, and macOS never
    /// deletes them. Full-screen apps get a new temporary Space each time, so writing unconditionally on
    /// every Space switch piled up thousands of entries and slowed WallpaperAgent and WindowServer.
    func reapplyLast() {
        let visible = Store.screensShowingDesktop()
        for screen in NSScreen.screens {
            guard let url = lastURLs[displayKey(screen)], FileManager.default.fileExists(atPath: url.path) else { continue }
            if NSWorkspace.shared.desktopImageURL(for: screen)?.standardizedFileURL == url.standardizedFileURL { continue }
            guard visible.contains(where: { $0.intersects(Store.cgFrame(of: screen)) }) else { continue }  // full-screen app
            setDesktop(url, on: screen)
        }
    }

    @ObservationIgnored private var reapplyWork: DispatchWorkItem?

    /// Waits for the Space-switch animation to settle, then checks once.
    func reapplyLastSoon() {
        reapplyWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.reapplyLast() }
        reapplyWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
    }

    /// Bounds (CoreGraphics, top-left origin) of macOS's own on-screen desktop windows, `offset` levels from the desktop.
    /// Found by level, not name: macOS hides most window names from apps without Screen Recording permission,
    /// and the helper doesn't have it.
    private static func desktopWindows(offset: Int) -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let level = Int(CGWindowLevelForKey(.desktopWindow)) + offset
        return list.compactMap { w in
            guard (w[kCGWindowOwnerName as String] as? String) == "WindowManager",
                  (w[kCGWindowLayer as String] as? Int) == level,
                  let b = w[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: b)
        }
    }

    /// Displays showing a full-screen app: macOS puts a black backdrop behind it, just above the desktop level.
    static func screensInFullScreen() -> [CGRect] {
        desktopWindows(offset: 1).map { $0.insetBy(dx: 1, dy: 1) }
    }

    /// Any on-screen wallpaper window. Matched by name, which macOS does share for this one.
    private static func wallpaperWindows() -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { w in
            guard (w[kCGWindowName as String] as? String) == "Wallpaper", let b = w[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: b)
        }
    }

    /// Displays whose desktop can be seen right now. macOS keeps a "Wallpaper" window behind full-screen
    /// apps too, so those have to be ruled out separately.
    static func screensShowingDesktop() -> [CGRect] {
        let covered = screensInFullScreen()
        return wallpaperWindows().filter { w in !covered.contains { $0.intersects(w) } }
    }

    static func cgFrame(of screen: NSScreen) -> CGRect {
        let mainHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let f = screen.frame
        return CGRect(x: f.minX, y: mainHeight - f.maxY, width: f.width, height: f.height).insetBy(dx: 1, dy: 1)
    }

    /// Newest rendered image per display key. Files are named "<displayKey>-<milliseconds>.jpg".
    static func newestRendered(in dir: URL) -> [String: URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var best: [String: (Date, URL)] = [:]
        for f in files where f.pathExtension == "jpg" {
            let name = f.deletingPathExtension().lastPathComponent
            guard let dash = name.lastIndex(of: "-") else { continue }
            let key = String(name[..<dash])
            let date = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if date > best[key]?.0 ?? .distantPast { best[key] = (date, f) }
        }
        return best.mapValues(\.1)
    }

    /// A render's name comes from everything that affects its pixels, so the same picture always gets
    /// the same file. macOS treats every new file URL as a new wallpaper (another saved entry per Space,
    /// another cached copy), so re-applying an unchanged picture must reuse the same URL.
    private static func renderSignature(_ j: Job, source: URL, defaultFit: FitMode) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: source.path)
        let srcSize = (attrs?[.size] as? Int) ?? 0
        let srcDate = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        func r(_ v: CGFloat) -> String { String(format: "%.1f", Double(v)) }
        var parts = [
            "v1", j.wallpaper.id.uuidString, "\(srcSize)", "\(Int(srcDate))",
            "\(j.fit.mode)", String(format: "%.4f", j.fit.focalX), String(format: "%.4f", j.fit.focalY), "\(defaultFit)",
            r(j.canvas.width), r(j.canvas.height),
            r(j.region.minX), r(j.region.minY), r(j.region.width), r(j.region.height),
            r(j.outPixels.width), r(j.outPixels.height),
        ]
        // Added only when they apply, so every other picture keeps the render it already has.
        if SourceInfo.of(source).wideColor { parts.append("p3") }
        if j.frame > 0 { parts.append("frame \(j.frame)") }
        let digest = SHA256.hash(data: Data(parts.joined(separator: "|").utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Starts from the images already on screen, so Space switches can re-apply them without rendering.
    func adoptLastRendered() {
        for (k, url) in Store.newestRendered(in: renderedDir) where lastURLs[k] == nil { lastURLs[k] = url }
    }

    /// Renders are kept so that going back to a wallpaper is instant. This is the most they may use on disk.
    static let renderCacheLimit = 500_000_000
    /// Renders nobody has used for this long go too (old displays, old crops).
    static let renderCacheMaxAge: TimeInterval = 60 * 86400

    /// Trims the kept renders, least recently used first. `apply()` updates a render's date each time it is used.
    /// Never touches the newest file per display (whichever process wrote it), so the app and the background
    /// helper can't delete an image the other just put on screen.
    private func cleanupRendered() {
        let dir = renderedDir
        let mine = Set(lastURLs.values.map(\.lastPathComponent))
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10) {
            let keep = mine.union(Store.newestRendered(in: dir).values.map(\.lastPathComponent))
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
            var files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))) ?? []).map { f in
                let v = try? f.resourceValues(forKeys: keys)
                return (url: f, used: v?.contentModificationDate ?? .distantPast, size: v?.fileSize ?? 0)
            }
            files.sort { $0.used > $1.used }
            var total = 0
            for f in files {
                let name = f.url.lastPathComponent, age = Date().timeIntervalSince(f.used)
                if name.hasPrefix(".") {   // temporary file: leave it while it may still be being written
                    if age > 3600 { try? FileManager.default.removeItem(at: f.url) }
                    continue
                }
                total += f.size
                if keep.contains(name) { continue }
                if total > Store.renderCacheLimit || age > Store.renderCacheMaxAge {
                    try? FileManager.default.removeItem(at: f.url)
                    total -= f.size
                }
            }
        }
    }

    /// Where this wallpaper's renders are for the connected displays, with its current crop.
    private func renders(of w: Wallpaper) -> [URL] {
        let source = fileURL(w), frames = SourceInfo.of(source).dynamic?.frameCount ?? 1
        return currentJobs(showing: w).flatMap { job in
            (0..<frames).map { i in
                var j = job
                j.frame = i
                return Store.renderURL(j, source: source, defaultFit: state.defaultFit, in: renderedDir)
            }
        }
    }

    /// Deletes renders that can't be needed again (wallpaper removed or cropped differently), a little later
    /// and only if they aren't in use by then.
    private func discardRenders(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self else { return }
            let keep = Set(self.lastURLs.values.map(\.lastPathComponent))
                .union(Store.newestRendered(in: self.renderedDir).values.map(\.lastPathComponent))
            for u in urls where !keep.contains(u.lastPathComponent) { try? FileManager.default.removeItem(at: u) }
        }
    }

    // MARK: Menu bar background

    /// The wallpaper on the primary display (the one whose menu bar you look at most).
    var menuBarWallpaperID: UUID? {
        mode == .each ? currentID(for: displays.first?.id ?? "all") : state.assignments["all"]
    }

    func refreshMenuBarBackground() {
        menuBarBackgroundOn = MenuBarBackground.isOn
        dockGlassLevel = DockGlass.level
    }

    /// Changes the Liquid Glass level now and remembers it for the current wallpaper.
    func setDockGlass(_ value: Double) {
        DockGlass.set(value)
        dockGlassLevel = value
        if let id = menuBarWallpaperID, let i = state.wallpapers.firstIndex(where: { $0.id == id }) {
            state.wallpapers[i].dockGlass = value
            save()
        }
    }

    func setDockGlassPreference(_ id: UUID, _ value: Double?) {
        guard let i = state.wallpapers.firstIndex(where: { $0.id == id }) else { return }
        state.wallpapers[i].dockGlass = value
        save()
        if id == menuBarWallpaperID { applyMenuBarPreference() }
    }

    /// Flips the macOS setting now and remembers the choice for the current wallpaper.
    func setMenuBarBackground(_ on: Bool) {
        MenuBarBackground.set(on)
        menuBarBackgroundOn = MenuBarBackground.isOn
        if let id = menuBarWallpaperID, let i = state.wallpapers.firstIndex(where: { $0.id == id }) {
            state.wallpapers[i].menuBarBackground = on
            save()
        }
    }

    /// Sets (or clears, with nil) a wallpaper's remembered choice without changing anything right now,
    /// unless it is the wallpaper currently on screen.
    func setMenuBarPreference(_ id: UUID, _ value: Bool?) {
        guard let i = state.wallpapers.firstIndex(where: { $0.id == id }) else { return }
        state.wallpapers[i].menuBarBackground = value
        save()
        if id == menuBarWallpaperID { applyMenuBarPreference() }
    }

    /// Applies the current wallpaper's remembered menu bar and Dock glass choices.
    private func applyMenuBarPreference() {
        let w = wallpaper(menuBarWallpaperID)
        if MenuBarBackground.isAvailable, let pref = w?.menuBarBackground {
            if MenuBarBackground.isOn != pref { MenuBarBackground.set(pref) }
            menuBarBackgroundOn = MenuBarBackground.isOn
        }
        if let glass = w?.dockGlass {
            DockGlass.set(glass)
            dockGlassLevel = glass
        }
    }

    // MARK: Slideshow

    func slideshow(_ key: String) -> SlideshowConfig { state.slideshows[key] ?? SlideshowConfig() }

    func updateSlideshow(_ key: String, _ change: (inout SlideshowConfig) -> Void) {
        var cfg = slideshow(key)
        let wasEnabled = cfg.enabled, oldInterval = cfg.interval
        change(&cfg)
        if cfg.enabled && (!wasEnabled || cfg.interval != oldInterval) {
            cfg.nextDate = Date().addingTimeInterval(cfg.interval)
        }
        state.slideshows[key] = cfg
        save()
    }

    func resetSlideshowClock(_ key: String) {
        guard var cfg = state.slideshows[key], cfg.enabled else { return }
        cfg.nextDate = Date().addingTimeInterval(cfg.interval)
        state.slideshows[key] = cfg
    }

    func startTicker() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.tick() }
        ticker?.tolerance = 5
    }

    /// When the next slideshow change is due, if a slideshow is running.
    var nextSlideshowDate: Date? {
        let keys = mode == .each ? displays.map(\.id) : ["all"]
        return keys.compactMap { state.slideshows[$0] }.filter(\.enabled).map { $0.nextDate ?? .distantPast }.min()
    }

    func tick() {
        let now = Date()
        let keys = mode == .each ? displays.map(\.id) : ["all"]
        var changed = false
        for k in keys {
            guard var cfg = state.slideshows[k], cfg.enabled else { continue }
            if let due = cfg.nextDate, due > now { continue }
            advance(k, cfg.shuffle ? .random : .next, applyNow: false)
            cfg.nextDate = now.addingTimeInterval(cfg.interval)
            state.slideshows[k] = cfg
            changed = true
        }
        if changed { save(); apply() } else { refreshDynamic() }
    }
}
