import AppKit
import Observation
import Sparkle

/// Updates, done by Sparkle: it checks once a day, and when you say so it downloads the new version, checks
/// that it was signed with Wally's update key, replaces the app and opens it again.
///
/// A daily check never interrupts. It only fills in `available`, which shows as one line in the panel;
/// Sparkle's own window appears when you click that line or choose Check for Updates.
@Observable
final class UpdateChecker: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    static let shared = UpdateChecker()

    /// The newest version found so far, e.g. "1.4". Remembered, so the line is still there after a restart.
    private(set) var latest: String? { didSet { defaults.set(latest, forKey: "updates.latest") } }
    private(set) var dismissed: String? { didSet { defaults.set(dismissed, forKey: "updates.dismissed") } }
    private(set) var lastChecked: Date?
    var automatic = true {
        didSet { if let updater, updater.automaticallyChecksForUpdates != automatic { updater.automaticallyChecksForUpdates = automatic } }
    }

    let current: String
    /// Closes the panel, so it doesn't sit in front of Sparkle's window.
    @ObservationIgnored var willShowWindow: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    private var updater: SPUUpdater? { controller?.updater }

    init(current: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
         defaults: UserDefaults = .standard) {
        self.current = current
        self.defaults = defaults
        latest = defaults.string(forKey: "updates.latest")
        dismissed = defaults.string(forKey: "updates.dismissed")
        super.init()
    }

    /// The newer version, if there is one.
    var available: String? {
        guard let latest, UpdateChecker.isNewer(latest, than: current) else { return nil }
        return latest
    }

    /// The same, unless the notice for that version was closed.
    var toAnnounce: String? { available == dismissed ? nil : available }

    func start() {
        // Opened from the disk image there is nothing to update, and a bare binary has no update settings.
        guard controller == nil, Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil,
              !KeepAliveAgent.isTemporaryLocation(Bundle.main.bundlePath) else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        let updater = controller.updater
        updater.userAgentString = "Wally"   // Sparkle would add version numbers
        // Versions before 1.3 kept this choice themselves.
        if let old = defaults.object(forKey: "updates.automatic") as? Bool {
            updater.automaticallyChecksForUpdates = old
            defaults.removeObject(forKey: "updates.automatic")
        }
        do { try updater.start() } catch { NSLog("Wally: updates are off: \(error)") }
        automatic = updater.automaticallyChecksForUpdates
        lastChecked = updater.lastUpdateCheckDate
    }

    /// Opens Sparkle's window: the new version and its notes, or "You're up to date".
    func check() {
        guard let updater else { return }
        willShowWindow?()
        updater.checkForUpdates()
    }

    func dismiss() { dismissed = available }

    // MARK: Sparkle

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) { latest = item.displayVersionString }
    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) { latest = nil }
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        lastChecked = updater.lastUpdateCheckDate
    }
    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate item: SUAppcastItem, state: SPUUserUpdateState) {
        if choice == .skip { dismissed = item.displayVersionString }
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }
    /// Daily checks: no window, the line in the panel is the reminder.
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool { false }

    // MARK: Versions

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}
