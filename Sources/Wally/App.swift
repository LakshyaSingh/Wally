import AppKit
import SwiftUI

@main
enum Main {
    static let delegate = AppDelegate()
    static var agentDelegate: AgentDelegate?

    static func main() {
        let app = NSApplication.shared
        if CommandLine.arguments.contains("--agent") {
            agentDelegate = AgentDelegate()
            app.delegate = agentDelegate
            app.setActivationPolicy(.accessory)   // .prohibited apps get a stale screen list
            app.run()
            return
        }
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let store = Store()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var observers: [NSObjectProtocol] = []
    private var appearanceWatcher: AppearanceWatcher?
    private var quiet: QuietTime?
    private let welcome = WelcomeWindow()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let img = NSImage(systemSymbolName: "photo.stack", accessibilityDescription: "Wally")
            img?.isTemplate = true
            button.image = img
            // Transparent overlay that accepts dropped images/folders and forwards clicks.
            let drop = StatusDropView(frame: button.bounds)
            drop.autoresizingMask = [.width, .height]
            drop.onClick = { [weak self] in self?.togglePopover() }
            drop.onDrop = { [weak self] urls in
                self?.store.importURLs(urls)
                self?.showPopover()
            }
            button.addSubview(drop)
        }

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentSize = panelSize
        popover.contentViewController = NSHostingController(rootView: PanelView().environment(store))

        registerHotkeys()
        store.startTicker()

        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.store.reapplyLastSoon()
        })
        observers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.store.tick()
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.store.refreshDisplays()
            self?.store.applySoon()
        })
        observers.append(NotificationCenter.default.addObserver(forName: .wallyHotkeysChanged, object: nil, queue: .main) { [weak self] _ in
            self?.registerHotkeys()
        })

        // Background helper that keeps wallpapers applied after Wally quits, and cleans up old Spaces.
        do { try KeepAliveAgent.install() } catch { NSLog("Wally: couldn't install the background helper: \(error)") }

        appearanceWatcher = AppearanceWatcher { [weak self] _ in
            guard let self else { return }
            if !self.store.applyAppearance() { self.store.refreshDynamic() }
        }
        UpdateChecker.shared.willShowWindow = { [weak self] in self?.popover.performClose(nil) }
        UpdateChecker.shared.start()
        // The helper tidies macOS's wallpaper store when it's installed; otherwise the app does.
        quiet = QuietTime(beforeSleep: { [weak self] in
            guard let self, !KeepAliveAgent.isInstalled else { return }
            self.store.tidyWallpaperStoreBeforeSleep()
        }) { [weak self] in
            guard let self, !KeepAliveAgent.isInstalled else { return }
            self.store.tidyWallpaperStore()
        }

        // Re-render for the current displays on launch (resolution may have changed while quit).
        if !store.applyAppearance(), !store.state.assignments.isEmpty { store.apply() }

        showWelcomeIfNeeded()
    }

    private func showWelcomeIfNeeded() {
        guard let page = WelcomeWindow.page(hasWallpapers: !store.state.wallpapers.isEmpty) else { return }
        welcome.show(page) { [weak self] urls in
            if !urls.isEmpty { self?.store.importURLs(urls) }
            // Opening the panel also shows where Wally lives.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.showPopover() }
        }
    }

    /// Wally was opened again while running (from Applications or Spotlight): show the panel, not nothing.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        welcome.isOpen ? welcome.bringToFront() : showPopover()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) { store.saveNow() }

    private func registerHotkeys() {
        var list: [(HotKey, () -> Void)] = []
        for action in HotKeyAction.allCases {
            if let key = store.state.hotkeys[action.rawValue] {
                list.append((key, { [weak self] in self?.store.hotkey(action) }))
            }
        }
        HotKeyCenter.shared.register(list)
    }

    func togglePopover() {
        popover.isShown ? popover.performClose(nil) : showPopover()
    }

    func showPopover() {
        guard let button = statusItem.button, !popover.isShown else { return }
        store.refreshDisplays()
        store.refreshMenuBarBackground()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        if store.route != .grid { store.route = .grid }
    }
}

final class StatusDropView: NSView {
    var onClick: (() -> Void)?
    var onDrop: (([URL]) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        (superview as? NSButton)?.highlight(true)
    }
    override func mouseUp(with event: NSEvent) {
        (superview as? NSButton)?.highlight(false)
        onClick?()
    }
    override func rightMouseUp(with event: NSEvent) { onClick?() }

    private func urls(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !urls(sender).isEmpty else { return [] }
        (superview as? NSButton)?.highlight(true)
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { (superview as? NSButton)?.highlight(false) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        (superview as? NSButton)?.highlight(false)
        let list = urls(sender)
        guard !list.isEmpty else { return false }
        onDrop?(list)
        return true
    }
}
