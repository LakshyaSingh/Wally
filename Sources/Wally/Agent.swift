import AppKit
import ServiceManagement

/// Headless helper (the same Wally binary run with `--agent`, started by launchd as a login item).
///
/// macOS keeps wallpapers per display arrangement, so plugging in a display, waking, or switching Spaces
/// can show the default wallpaper again. While the Wally app is open it fixes this itself; this helper
/// does the same after you quit Wally. It stays idle whenever the Wally app is running, and reads the
/// app's saved state fresh each time, so the two never fight.
final class AgentDelegate: NSObject, NSApplicationDelegate {
    private let store = Store()
    private var observers: [NSObjectProtocol] = []
    private var appearanceWatcher: AppearanceWatcher?
    private var quiet: QuietTime?
    private var appWatch: DispatchSourceFileSystemObject?
    private var appListWatch: NSKeyValueObservation?
    private var appWasRunning = false
    private var nextChange: Timer?

    private var appIsRunning: Bool {
        let me = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == KeepAliveAgent.appBundleID && $0.processIdentifier != me
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        store.adoptLastRendered()
        store.log = { [weak self] in self?.log($0) }

        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.appIsRunning else { return }
            self.store.reloadFromDisk()
            // Follow the saved choice, not whatever this helper applied last: Wally may have changed it since.
            if self.store.adoptCurrentRenders() { self.store.reapplyLastSoon() } else { self.store.applySoon() }
        })
        // Wally just quit: make sure its last choice is on screen, even if it quit before finishing.
        // (macOS only sends didTerminateApplication for apps with a Dock icon, so watch the list instead.)
        appWasRunning = appIsRunning
        appListWatch = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                let running = self.appIsRunning
                if self.appWasRunning && !running { self.restore(reason: "Wally quit") }
                self.appWasRunning = running
            }
        }
        observers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.restore(reason: "wake")
        })
        // Light & Dark wallpapers, while Wally itself is closed.
        appearanceWatcher = AppearanceWatcher { [weak self] dark in
            guard let self, !self.appIsRunning else { return }
            self.store.reloadFromDisk()
            if self.store.applyAppearance() || self.store.refreshDynamic() {
                self.store.saveNow()
                self.log("switched to the \(dark ? "Dark" : "Light") mode wallpaper")
            }
        }
        // Puts macOS's wallpaper store back in order at moments you can't see it (screen locked,
        // display asleep, or idle). Runs even while the app is open; only the helper does it when installed.
        quiet = QuietTime(beforeSleep: { [weak self] in self?.store.tidyWallpaperStoreBeforeSleep() }) { [weak self] in
            self?.store.tidyWallpaperStore()
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.restore(reason: "screen parameters changed")
        })
        // A second, lower-level trigger straight from the window server.
        CGDisplayRegisterReconfigurationCallback({ _, flags, _ in
            guard !flags.contains(.beginConfigurationFlag) else { return }
            DispatchQueue.main.async { Main.agentDelegate?.restore(reason: "display reconfigured") }
        }, nil)

        log("helper started")
        watchForRemoval()
        // Covers login and the moment right after the app quits with a new display attached.
        restore(reason: "launch")
    }

    // MARK: Uninstalling

    /// Moving Wally to the Trash (or deleting it) also uninstalls this helper. Updating replaces the app at
    /// the same path within moments, so the helper only goes if Wally is still missing a little later.
    private func watchForRemoval() {
        guard let app = KeepAliveAgent.appContainingHelper else { return }
        appWatch?.cancel()
        appWatch = nil
        let fd = open(app.path, O_EVTONLY)
        guard fd >= 0 else { return checkForRemoval(app) }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.rename, .delete], queue: .main)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in
            self?.appWatch?.cancel()
            self?.appWatch = nil
            self?.checkForRemoval(app)
        }
        appWatch = source
        source.resume()
    }

    private func checkForRemoval(_ app: URL) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            if FileManager.default.fileExists(atPath: app.path) {
                self?.watchForRemoval()   // replaced by another version: watch the new copy
            } else {
                self?.log("Wally was removed, uninstalling the helper")
                KeepAliveAgent.uninstall()
            }
        }
    }

    // MARK: Slideshows and dynamic wallpapers

    /// Sleeps until the next change is due, instead of checking all the time. The saved state can only change
    /// while Wally is open, and `restore` runs when it quits, so this never misses an edit.
    private func scheduleNextChange(notBefore: TimeInterval) {
        nextChange?.invalidate()
        nextChange = nil
        var due = store.nextSlideshowDate
        if store.hasTimedWallpaper { due = min(due ?? .distantFuture, Date().addingTimeInterval(300)) }
        guard let due else { return }
        let timer = Timer(fire: max(due, Date().addingTimeInterval(notBefore)), interval: 0, repeats: false) { [weak self] _ in
            guard let self, !self.appIsRunning else { return }   // Wally does this itself while it's open
            self.store.reloadFromDisk()
            self.store.refreshDisplays()
            self.store.tick()
            self.store.saveNow()
            self.scheduleNextChange(notBefore: 5)
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        nextChange = timer
    }

    // MARK: Restoring

    private var passes: [DispatchWorkItem] = []
    private var lastAppliedKeys: Set<String> = []

    /// Re-applies wallpapers in a few passes. Right after a display is plugged in, AppKit's screen list
    /// can lag behind the hardware, so each pass compares it with CoreGraphics' list and only stops
    /// rendering once every connected display has been covered.
    func restore(reason: String) {
        guard !appIsRunning else { return }
        passes.forEach { $0.cancel() }
        passes = []
        lastAppliedKeys = []
        for (i, delay) in [0.3, 1.5, 4.0, 8.0].enumerated() {
            let work = DispatchWorkItem { [weak self] in self?.pass(i, reason: reason) }
            passes.append(work)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
        store.reloadFromDisk()
        scheduleNextChange(notBefore: 10)   // after the passes above
    }

    private func pass(_ index: Int, reason: String) {
        guard !appIsRunning else { return }
        store.reloadFromDisk()
        store.refreshDisplays()
        // Appearance may have changed while asleep or before login.
        if store.applyAppearance() { lastAppliedKeys = Set(store.displays.map(\.id)); return }
        guard !store.state.assignments.isEmpty else { return }
        let appKitKeys = Set(store.displays.map(\.id))
        let hardwareKeys = cgDisplayKeys()
        let missing = hardwareKeys.subtracting(appKitKeys)
        log("pass \(index + 1) (\(reason)): AppKit sees \(appKitKeys.count) display(s), hardware \(hardwareKeys.count)" +
            (missing.isEmpty ? "" : ", not yet visible: \(missing.count)"))
        guard appKitKeys != lastAppliedKeys else { return }   // nothing new since the last pass
        if store.adoptCurrentRenders() { store.reapplyLast() }   // instant when already rendered
        store.apply()         // render for new displays or resolutions
        lastAppliedKeys = appKitKeys
    }

    private func cgDisplayKeys() -> Set<String> {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        return Set(ids.prefix(Int(count)).compactMap { id -> String? in
            if CGDisplayIsInMirrorSet(id) != 0 && CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay { return nil }
            guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return "display-\(id)" }
            return CFUUIDCreateString(nil, uuid) as String
        })
    }

    // MARK: Log (~/Library/Logs/Wally/helper.log)

    private let logURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Wally")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("helper.log")
    }()

    private func log(_ message: String) {
        // Keep the log small: start over once it passes 256 KB.
        if let size = (try? FileManager.default.attributesOfItem(atPath: logURL.path))?[.size] as? Int, size > 256_000 {
            try? FileManager.default.removeItem(at: logURL)
        }
        let line = "\(ISO8601DateFormatter().string(from: Date()))  \(message)\n"
        if let h = try? FileHandle(forWritingTo: logURL) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? Data(line.utf8).write(to: logURL)
        }
    }
}

/// Installs the helper as a standard per-user LaunchAgent (~/Library/LaunchAgents/local.wally.helper.plist).
///
/// The helper lives in its own bundle (Wally.app/Contents/Library/LoginItems/WallyHelper.app) so macOS
/// doesn't mistake it for an already-open Wally. SMAppService can't launch that nested helper for a
/// locally signed app (its launch constraint pins a different code hash), so we use a classic LaunchAgent.
/// The plist is rewritten with the current path on every launch, so moving Wally.app keeps it working.
enum KeepAliveAgent {
    static let appBundleID = "local.wally.app"
    static let label = "local.wally.helper"
    private static let legacy = SMAppService.agent(plistName: "local.wally.agent.plist")

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var helperExecutable: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LoginItems/WallyHelper.app/Contents/MacOS/Wally")
    }

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    /// True when Wally was opened straight from a disk image, or macOS is running it from a temporary copy
    /// ("app translocation"). That location disappears, so the helper must not be tied to it.
    static func isTemporaryLocation(_ path: String) -> Bool {
        path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/")
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// In the helper: the Wally.app it lives in (Wally.app/Contents/Library/LoginItems/WallyHelper.app).
    static var appContainingHelper: URL? {
        guard Bundle.main.bundleIdentifier == label else { return nil }
        let app = (0..<4).reduce(Bundle.main.bundleURL) { url, _ in url.deletingLastPathComponent() }
        return app.pathExtension == "app" ? app : nil
    }

    /// Called by the helper itself. The startup file goes first, because bootout ends this process.
    static func uninstall() {
        try? FileManager.default.removeItem(at: plistURL)
        launchctl(["bootout", "gui/\(getuid())/\(label)"])
        exit(0)
    }

    static func install() throws {
        guard !isTemporaryLocation(Bundle.main.bundlePath) else { return }

        // Clean up the earlier SMAppService registration, if any.
        if legacy.status == .enabled || legacy.status == .requiresApproval { try? legacy.unregister() }

        let domain = "gui/\(getuid())"
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [helperExecutable.path, "--agent"],
            "RunAtLoad": true,
            "KeepAlive": true,
            "ProcessType": "Background",
            "LimitLoadToSessionType": "Aqua",
            // Lets System Settings › Login Items show the helper as part of Wally.
            "AssociatedBundleIdentifiers": appBundleID,
            // Changes with every version, so opening an updated Wally restarts the helper on the new code.
            "EnvironmentVariables": ["WALLY_VERSION": version],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let changed = (try? Data(contentsOf: plistURL)) != data
        let loaded = launchctl(["print", "\(domain)/\(label)"]) == 0
        guard changed || !loaded else { return }

        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: plistURL, options: .atomic)
        if loaded { launchctl(["bootout", "\(domain)/\(label)"]) }
        // bootout returns before the old helper is fully gone, and bootstrap fails until it is, so retry.
        for _ in 0..<10 {
            if launchctl(["bootstrap", domain, plistURL.path]) == 0 { break }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    @discardableResult
    private static func launchctl(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit(); return p.terminationStatus } catch { return -1 }
    }
}
