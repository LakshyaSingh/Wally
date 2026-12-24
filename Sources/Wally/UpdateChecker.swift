import AppKit
import Observation

/// Asks GitHub once a day whether there is a newer Wally. It never downloads or installs anything:
/// "Get It" opens the release page in the browser. The request carries nothing about you or your Mac.
@Observable
final class UpdateChecker {
    static let shared = UpdateChecker()
    static let repo = "LakshyaSingh/Wally"
    static let interval: TimeInterval = 86400

    enum Status: Equatable { case idle, checking, upToDate, failed }

    private(set) var status: Status = .idle
    /// The newest release GitHub has told us about, e.g. "1.2".
    private(set) var latest: String?
    private(set) var dismissed: String?
    var automatic: Bool {
        didSet {
            defaults.set(automatic, forKey: "updates.automatic")
            if automatic { checkIfDue() }
        }
    }

    let current: String
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let endpoint: URL
    @ObservationIgnored private var timer: Timer?

    init(current: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
         defaults: UserDefaults = .standard,
         endpoint: URL = URL(string: "https://api.github.com/repos/\(UpdateChecker.repo)/releases/latest")!) {
        self.current = current
        self.defaults = defaults
        self.endpoint = endpoint
        automatic = defaults.object(forKey: "updates.automatic") as? Bool ?? true
        latest = defaults.string(forKey: "updates.latest")
        dismissed = defaults.string(forKey: "updates.dismissed")
    }

    /// The newer version, if there is one.
    var available: String? {
        guard let latest, UpdateChecker.isNewer(latest, than: current) else { return nil }
        return latest
    }

    /// The same, unless the notice for that version was closed.
    var toAnnounce: String? { available == dismissed ? nil : available }

    func start() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.checkIfDue() }
        // Hourly, so that a failed check (no internet) is tried again; a successful one is good for a day.
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.checkIfDue() }
        timer?.tolerance = 600
    }

    func checkIfDue() {
        guard automatic, current != "0" else { return }
        let age = Date().timeIntervalSince(defaults.object(forKey: "updates.checked") as? Date ?? .distantPast)
        if age >= UpdateChecker.interval || age < 0 { check() }
    }

    func check() {
        guard status != .checking else { return }
        status = .checking
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Wally", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)   // no cookies, nothing stored
        session.dataTask(with: request) { [weak self] data, response, _ in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            let version = ok ? data.flatMap(UpdateChecker.version(fromRelease:)) : nil
            DispatchQueue.main.async { self?.finish(version) }
        }.resume()
        session.finishTasksAndInvalidate()
    }

    private func finish(_ version: String?) {
        guard let version else { status = .failed; return }
        latest = version
        defaults.set(version, forKey: "updates.latest")
        defaults.set(Date(), forKey: "updates.checked")
        status = .upToDate
    }

    func dismiss() {
        dismissed = available
        defaults.set(dismissed, forKey: "updates.dismissed")
    }

    /// Always our own release page, built here and not taken from the reply.
    func openDownloadPage() {
        guard let version = available,
              let url = URL(string: "https://github.com/\(UpdateChecker.repo)/releases/tag/v\(version)") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Versions

    /// The version in GitHub's reply. Anything that isn't plain numbers and dots is ignored.
    static func version(fromRelease data: Data) -> String? {
        guard let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = reply["tag_name"] as? String else { return nil }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return version.range(of: "^[0-9]{1,5}(\\.[0-9]{1,5}){0,3}$", options: .regularExpression) == nil ? nil : version
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}
