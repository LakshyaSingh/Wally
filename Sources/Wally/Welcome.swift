import AppKit
import ServiceManagement
import SwiftUI

/// Wally at login, shared by Settings and the welcome window.
enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    /// Returns a message if macOS refused.
    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch {
            return "Couldn't change login item: \(error.localizedDescription)"
        }
    }
}

/// Lets you choose pictures and folders. Empty if you cancel.
func pickImages() -> [URL] {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = true
    panel.canChooseFiles = true
    panel.allowedContentTypes = [.image, .folder]
    panel.prompt = "Add"
    NSApp.activate(ignoringOtherApps: true)
    return panel.runModal() == .OK ? panel.urls : []
}

/// The window a new user sees once. Wally has no Dock icon, so without it a first launch looks like nothing happened.
final class WelcomeWindow: NSObject, NSWindowDelegate {
    enum Page { case welcome, moveToApplications }

    private static let doneKey = "welcome.done"
    private var window: NSWindow?

    /// Which page to show at launch, if any.
    static func page(hasWallpapers: Bool, bundlePath: String = Bundle.main.bundlePath,
                     defaults: UserDefaults = .standard) -> Page? {
        // Opened inside the disk image: Wally would vanish when it's ejected.
        if KeepAliveAgent.isTemporaryLocation(bundlePath) { return .moveToApplications }
        return hasWallpapers || defaults.bool(forKey: doneKey) ? nil : .welcome
    }

    /// `finish` gets the pictures to add (maybe none) once the window has closed.
    func show(_ page: Page, finish: @escaping ([URL]) -> Void) {
        let content: AnyView
        switch page {
        case .welcome:
            content = AnyView(WelcomeView { [weak self] urls in
                self?.window?.close()
                finish(urls)
            })
        case .moveToApplications:
            content = AnyView(MoveToApplicationsView())
        }
        let w = NSWindow(contentViewController: NSHostingController(rootView: content))
        w.styleMask = [.titled, .closable, .fullSizeContentView]
        w.title = "Welcome to Wally"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.delegate = page == .welcome ? self : nil
        window = w
        w.center()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    var isOpen: Bool { window?.isVisible ?? false }
    func bringToFront() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        UserDefaults.standard.set(true, forKey: WelcomeWindow.doneKey)
    }
}

struct WelcomeView: View {
    let finish: ([URL]) -> Void
    @State private var openAtLogin = LoginItem.isOn
    @State private var loginError: String?
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 96, height: 96)
                .accessibilityHidden(true)
            Text("Welcome to Wally")
                .font(.system(size: 26, weight: .bold))
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 10)
            Text("Your wallpapers, one click away.")
                .font(.system(size: 14)).foregroundStyle(.secondary)
                .padding(.top, 4)

            VStack(alignment: .leading, spacing: 20) {
                step("photo.stack", "Find Wally in the menu bar",
                     "Look for this icon at the top right of your screen. Wally has no Dock icon.")
                step("photo.badge.plus", "Add your pictures",
                     "Choose some now, or drop pictures and folders on this window or the menu bar icon.")
                step("power", "Open Wally at login",
                     "Your wallpaper stays either way. This keeps the menu bar icon and shortcuts handy.") {
                    Toggle("Open Wally at login", isOn: $openAtLogin)
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .onChange(of: openAtLogin) { _, on in
                            guard on != LoginItem.isOn else { return }
                            loginError = LoginItem.set(on)
                            if loginError != nil { openAtLogin = LoginItem.isOn }
                        }
                }
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
            }
            .padding(.top, 28)

            Spacer(minLength: 24)

            VStack(spacing: 10) {
                Button {
                    let urls = pickImages()
                    if !urls.isEmpty { finish(urls) }
                } label: {
                    Text("Add Pictures…").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                Button("Not Now") { finish([]) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
            }
            .frame(width: 240)
        }
        .padding(.horizontal, 44).padding(.top, 44).padding(.bottom, 24)
        .frame(width: 460, height: 560)
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(8).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            loadFileURLs(providers) { if !$0.isEmpty { finish($0) } }
            return true
        }
        .ignoresSafeArea()
    }

    private func step(_ symbol: String, _ title: String, _ text: String) -> some View {
        step(symbol, title, text) { EmptyView() }
    }

    private func step(_ symbol: String, _ title: String, _ text: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 22)).foregroundStyle(Color.accentColor)
                .frame(width: 34).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control()
        }
    }
}

/// Shown instead when Wally was opened without being installed.
struct MoveToApplicationsView: View {
    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 80, height: 80).accessibilityHidden(true)
            Text("Move Wally to Applications first").font(.system(size: 19, weight: .bold)).padding(.top, 10)
            Text("Quit Wally, drag it onto the Applications folder, then open it from there. Otherwise it stops working when the disk image is ejected.")
                .font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            Spacer(minLength: 20)
            Button { NSApp.terminate(nil) } label: { Text("Quit Wally").frame(width: 160) }
                .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 40).padding(.top, 40).padding(.bottom, 28)
        .frame(width: 420, height: 320)
        .ignoresSafeArea()
    }
}
