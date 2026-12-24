import SwiftUI
import ServiceManagement

struct SettingsScreen: View {
    @Environment(Store.self) private var store
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    private let updates = UpdateChecker.shared

    var body: some View {
        @Bindable var store = store
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HeaderButton(symbol: "chevron.left", help: "Back to wallpapers") { store.route = .grid }
                    .accessibilityLabel("Back")
                    .keyboardShortcut(.cancelAction)
                Text("Settings").font(.system(size: 14, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            Divider()

            Form {
                Section {
                    Toggle("Open at login", isOn: $openAtLogin)
                        .onChange(of: openAtLogin) { _, on in setLogin(on) }
                    if let loginError {
                        Text(loginError).font(.caption).foregroundStyle(.red)
                    }
                }

                Section {
                    Toggle("Match Light and Dark mode", isOn: Binding(
                        get: { store.state.appearance.enabled },
                        set: { store.setAppearanceEnabled($0) }))
                        .disabled(store.state.appearance.light == nil || store.state.appearance.dark == nil)
                    appearancePicker("Light mode", symbol: "sun.max", dark: false)
                    appearancePicker("Dark mode", symbol: "moon", dark: true)
                } header: {
                    Text("Light & Dark")
                } footer: {
                    Text("Wally switches when macOS does, including Auto. You can also right-click any wallpaper to choose it.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("Fit") {
                    Picker("Default fit", selection: $store.state.defaultFit) {
                        ForEach(FitMode.allCases) { m in Text(m.label).tag(m) }
                    }
                    .onChange(of: store.state.defaultFit) { _, _ in store.save(); store.applySoon() }
                }

                Section {
                    ForEach(HotKeyAction.allCases) { action in
                        LabeledContent(action.label) {
                            ShortcutRecorder(action: action)
                        }
                    }
                } header: {
                    Text("Shortcuts")
                } footer: {
                    Text(store.hasMultipleDisplays
                         ? "In Each mode a shortcut changes the display under your pointer."
                         : "Shortcuts work from any app.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    LabeledContent("Library") {
                        Button("Show in Finder") { NSWorkspace.shared.open(store.libraryDir) }
                    }
                    LabeledContent("Wallpapers", value: "\(store.state.wallpapers.count)")
                }

                Section {
                    LabeledContent {
                        if updates.available != nil {
                            Button("Get It") { updates.openDownloadPage() }
                        } else {
                            Button("Check Now") { updates.check() }.disabled(updates.status == .checking)
                        }
                    } label: {
                        Text("Wally \(updates.current)")
                        Text(updateStatus)
                    }
                    Toggle("Check for updates", isOn: Binding(get: { updates.automatic }, set: { updates.automatic = $0 }))
                } header: {
                    Text("Updates")
                } footer: {
                    Text("Asks GitHub once a day. Nothing about you or your Mac is sent.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Button("Quit Wally", role: .destructive) { NSApp.terminate(nil) }
                }
            }
            .formStyle(.grouped)
            .controlSize(.small)
        }
    }

    private var updateStatus: String {
        if let version = updates.available { return "Version \(version) is available" }
        switch updates.status {
        case .checking: return "Checking…"
        case .failed: return "Couldn't check. Try again later."
        case .upToDate: return "Up to date"
        case .idle: return updates.latest == nil ? "Not checked yet" : "Up to date"
        }
    }

    /// One row per appearance: a preview of the chosen wallpaper, and a menu of thumbnails to pick from.
    private func appearancePicker(_ title: String, symbol: String, dark: Bool) -> some View {
        let selected = dark ? store.state.appearance.dark : store.state.appearance.light
        return LabeledContent {
            HStack(spacing: 8) {
                ZStack {
                    if let id = selected {
                        ThumbnailImage(url: store.thumbURL(id))
                    } else {
                        Color.primary.opacity(0.06)
                        Image(systemName: "photo").font(.system(size: 10)).foregroundStyle(.tertiary)
                    }
                }
                .frame(width: 40, height: 25)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
                .accessibilityHidden(true)

                Menu {
                    Button("None") { store.setAppearanceWallpaper(nil, dark: dark) }
                    Divider()
                    ForEach(store.state.wallpapers) { w in
                        Button { store.setAppearanceWallpaper(w.id, dark: dark) } label: {
                            Label { Text(w.displayName) } icon: { Image(nsImage: MenuThumb.image(store.thumbURL(w.id))) }
                        }
                    }
                } label: {
                    Text(store.wallpaper(selected)?.displayName ?? "Choose…")
                        .lineLimit(1).truncationMode(.middle)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 104, alignment: .trailing)
                .help(store.wallpaper(selected)?.displayName ?? "Choose a wallpaper")
            }
        } label: {
            Label(title, systemImage: symbol)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) wallpaper")
        .accessibilityValue(store.wallpaper(selected)?.displayName ?? "None")
    }

    private func setLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "Couldn't change login item: \(error.localizedDescription)"
            openAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

struct ShortcutRecorder: View {
    @Environment(Store.self) private var store
    let action: HotKeyAction
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 4) {
            Button {
                recording ? stop() : start()
            } label: {
                Text(recording ? "Type shortcut…" : (store.state.hotkeys[action.rawValue]?.display ?? "Record"))
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .frame(minWidth: 86)
            }
            .buttonStyle(.bordered)
            .tint(recording ? .accentColor : nil)

            if store.state.hotkeys[action.rawValue] != nil && !recording {
                Button {
                    store.state.hotkeys.removeValue(forKey: action.rawValue)
                    store.save()
                    NotificationCenter.default.post(name: .wallyHotkeysChanged, object: nil)
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear shortcut")
            }
        }
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        HotKeyCenter.shared.suspended = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil }  // Esc cancels
            if let key = HotKey(event: event) {
                store.state.hotkeys[action.rawValue] = key
                store.save()
                NotificationCenter.default.post(name: .wallyHotkeysChanged, object: nil)
                stop()
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func stop() {
        recording = false
        HotKeyCenter.shared.suspended = false
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
    }
}

extension Notification.Name {
    static let wallyHotkeysChanged = Notification.Name("wallyHotkeysChanged")
}

/// Small rounded thumbnails for menu items (menus need a ready-made image).
enum MenuThumb {
    private static let cache = NSCache<NSString, NSImage>()

    static func image(_ url: URL) -> NSImage {
        if let c = cache.object(forKey: url.path as NSString) { return c }
        let size = NSSize(width: 32, height: 20)
        let out = NSImage(size: size, flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).addClip()
            NSColor.quaternaryLabelColor.setFill(); rect.fill()
            if let src = NSImage(contentsOf: url) {
                let s = src.size, scale = max(rect.width / s.width, rect.height / s.height)
                let w = s.width * scale, h = s.height * scale
                src.draw(in: NSRect(x: (rect.width - w) / 2, y: (rect.height - h) / 2, width: w, height: h))
            }
            return true
        }
        cache.setObject(out, forKey: url.path as NSString)
        return out
    }
}
