import SwiftUI
import UniformTypeIdentifiers

let panelSize = CGSize(width: 360, height: 580)

/// Shared layout values, chosen so corners stay concentric: inner radius = outer radius − gap.
enum Metrics {
    static let gridPadding: CGFloat = 12
    static let gridSpacing: CGFloat = 8
    static let thumbRadius: CGFloat = 10
    static let ringGap: CGFloat = 3
    static var ringRadius: CGFloat { thumbRadius + ringGap }
    static let stripRadius: CGFloat = 22
    static let stripHeight: CGFloat = 52
}

/// Motion that respects Reduce Motion: a critically damped spring normally, a short fade otherwise.
extension Animation {
    static func wally(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 1)
    }
}

struct PanelView: View {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch store.route {
            case .grid: GridScreen()
            case .crop(let id): CropEditor(id: id)
            case .settings: SettingsScreen()
            }
        }
        .frame(width: panelSize.width, height: panelSize.height)
        .animation(.wally(reduceMotion), value: store.route)
    }
}

// MARK: - Grid screen

struct GridScreen: View {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dropTargeted = false
    @State private var focusIndex: Int?
    @FocusState private var gridFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            UpdateNotice()
            if store.hasMultipleDisplays { DisplayBar() }
            content
        }
        .background(shortcuts)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            loadFileURLs(providers) { store.importURLs($0) }
            return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: Metrics.ringRadius + 4, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(Color.accentColor.opacity(0.08)
                        .clipShape(RoundedRectangle(cornerRadius: Metrics.ringRadius + 4, style: .continuous)))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 4) {
            Text("Wally")
                .font(.system(size: 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if store.busyImporting {
                ProgressView().controlSize(.small).padding(.leading, 4)
                    .accessibilityLabel("Importing images")
            }
            Spacer()
            HeaderButton(symbol: "plus", help: "Add images or folders") { addImages() }
                .accessibilityLabel("Add images or folders")
            Menu {
                Picker("Thumbnail Size", selection: Binding(get: { store.state.thumbSize }, set: { setThumb($0) })) {
                    Text("Small").tag(ThumbSize.small)
                    Text("Medium").tag(ThumbSize.medium)
                    Text("Large").tag(ThumbSize.large)
                }
                Button("Larger Thumbnails") { stepThumb(+1) }.keyboardShortcut("+", modifiers: .command)
                Button("Smaller Thumbnails") { stepThumb(-1) }.keyboardShortcut("-", modifiers: .command)
                Divider()
                Button("Settings…") { store.route = .settings }.keyboardShortcut(",", modifiers: .command)
                Button("Show Library in Finder") { NSWorkspace.shared.open(store.libraryDir) }
                Divider()
                // Updates is the first section in Settings, so the answer shows right there.
                Button("Check for Updates…") { store.route = .settings; UpdateChecker.shared.check() }
                Button("Quit Wally") { NSApp.terminate(nil) }.keyboardShortcut("q", modifiers: .command)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More")
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
    }

    /// Keyboard shortcuts that work while the panel is open (menu items only show them).
    private var shortcuts: some View {
        Group {
            Button("") { stepThumb(+1) }.keyboardShortcut("+", modifiers: .command)
            Button("") { stepThumb(+1) }.keyboardShortcut("=", modifiers: .command)
            Button("") { stepThumb(-1) }.keyboardShortcut("-", modifiers: .command)
            Button("") { store.route = .settings }.keyboardShortcut(",", modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func setThumb(_ size: ThumbSize) {
        withAnimation(.wally(reduceMotion)) { store.state.thumbSize = size }
        store.save()
    }

    /// +1 = larger thumbnails (fewer columns), −1 = smaller.
    private func stepThumb(_ delta: Int) {
        let order: [ThumbSize] = [.small, .medium, .large]
        let i = order.firstIndex(of: store.state.thumbSize) ?? 1
        setThumb(order[min(order.count - 1, max(0, i + delta))])
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if store.state.wallpapers.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "photo.on.rectangle.angled").font(.system(size: 34)).foregroundStyle(.secondary)
                Text("Drop images or folders here").font(.callout.weight(.medium))
                Text("or click + to add them").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
        } else {
            grid
        }
    }

    private var grid: some View {
        let wallpapers = store.state.wallpapers
        let columns = store.state.thumbSize.columns
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Metrics.gridSpacing), count: columns),
                          spacing: Metrics.gridSpacing) {
                    ForEach(Array(wallpapers.enumerated()), id: \.element.id) { i, w in
                        ThumbnailCell(wallpaper: w, keyboardFocused: gridFocused && focusIndex == i)
                            .id(w.id)
                            .onDrag {
                                store.dragging = w.id
                                return NSItemProvider(object: w.id.uuidString as NSString)
                            }
                            .onDrop(of: [.text, .fileURL], delegate: ReorderDropDelegate(target: w.id, store: store))
                    }
                }
                .padding(Metrics.gridPadding)
            }
            .modifier(SoftScrollEdges())
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ControlStrip().padding(.horizontal, 8).padding(.bottom, 8)
            }
            .focusable()
            .focused($gridFocused)
            .focusEffectDisabled()
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .return, .space]) { press in
                handleKey(press.key, count: wallpapers.count, columns: columns)
            }
            .onChange(of: focusIndex) { _, i in
                guard let i, wallpapers.indices.contains(i) else { return }
                withAnimation(.wally(reduceMotion)) { proxy.scrollTo(wallpapers[i].id) }
            }
            .onAppear { gridFocused = true }
        }
    }

    private func handleKey(_ key: KeyEquivalent, count: Int, columns: Int) -> KeyPress.Result {
        guard count > 0 else { return .ignored }
        let start = focusIndex ?? store.state.wallpapers.firstIndex { $0.id == store.currentID(for: store.activeKey) } ?? 0
        switch key {
        case .return, .space:
            let i = focusIndex ?? start
            guard store.state.wallpapers.indices.contains(i) else { return .ignored }
            store.select(store.state.wallpapers[i].id)
            focusIndex = i
            return .handled
        case .leftArrow: focusIndex = focusIndex == nil ? start : max(0, start - 1)
        case .rightArrow: focusIndex = focusIndex == nil ? start : min(count - 1, start + 1)
        case .upArrow: focusIndex = focusIndex == nil ? start : max(0, start - columns)
        case .downArrow: focusIndex = focusIndex == nil ? start : min(count - 1, start + columns)
        default: return .ignored
        }
        return .handled
    }

    private func addImages() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.image, .folder]
        panel.prompt = "Add"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK { store.importURLs(panel.urls) }
    }
}

/// Soft fade where the grid meets the header and the floating strip (macOS 26+), instead of hard dividers.
struct SoftScrollEdges: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            content
        }
    }
}

/// Plain icon button with a hover highlight that reacts on press, not release.
struct HeaderButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(hovering ? 0.08 : 0), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// Instant press feedback (on mouse-down), skipped under Reduce Motion.
struct PressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.9 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

func loadFileURLs(_ providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
    let group = DispatchGroup()
    var urls: [URL] = []
    let lock = NSLock()
    for p in providers where p.canLoadObject(ofClass: NSURL.self) {
        group.enter()
        _ = p.loadObject(ofClass: NSURL.self) { obj, _ in
            if let ns = obj as? NSURL, let u = ns as URL?, u.isFileURL {
                lock.lock(); urls.append(u); lock.unlock()
            }
            group.leave()
        }
    }
    group.notify(queue: .main) { completion(urls) }
}

struct ReorderDropDelegate: DropDelegate {
    let target: UUID
    let store: Store

    func validateDrop(info: DropInfo) -> Bool { true }

    func dropEntered(info: DropInfo) {
        guard let d = store.dragging, d != target else { return }
        withAnimation(.snappy(duration: 0.2)) { store.move(d, before: target) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: store.dragging != nil ? .move : .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
        if store.dragging != nil {
            store.dragging = nil
            store.save()
            return true
        }
        loadFileURLs(info.itemProviders(for: [.fileURL])) { store.importURLs($0) }
        return true
    }
}

// MARK: - Thumbnail

final class ThumbCache {
    static let shared = NSCache<NSString, NSImage>()
}

struct ThumbnailImage: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Color.primary.opacity(0.06)
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            }
        }
        .task(id: url) {
            if let cached = ThumbCache.shared.object(forKey: url.path as NSString) { image = cached; return }
            let u = url
            let loaded = await Task.detached(priority: .userInitiated) { NSImage(contentsOf: u) }.value
            if let loaded { ThumbCache.shared.setObject(loaded, forKey: u.path as NSString) }
            image = loaded
        }
    }
}

struct ThumbnailCell: View {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let wallpaper: Wallpaper
    var keyboardFocused = false
    @State private var hovering = false

    private var isCurrent: Bool { store.currentID(for: store.activeKey) == wallpaper.id }
    /// Other displays showing this picture (Each mode), for a subtle indicator.
    private var alsoOn: Int {
        guard store.mode == .each else { return 0 }
        return store.displays.filter { $0.id != store.targetDisplayKey && store.currentID(for: $0.id) == wallpaper.id }.count
    }

    var body: some View {
        let small = store.state.thumbSize == .small
        let shape = RoundedRectangle(cornerRadius: Metrics.thumbRadius, style: .continuous)
        Color.clear
            .aspectRatio(16.0 / 10.0, contentMode: .fit)
            .overlay(ThumbnailImage(url: store.thumbURL(wallpaper.id)))
            .overlay(alignment: .bottomLeading) {
                if !small {
                    Text(wallpaper.displayName)
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.1)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom))
                        .opacity(hovering || store.state.thumbSize == .large ? 1 : 0)
                }
            }
            .overlay(Color.white.opacity(hovering ? 0.06 : 0))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .shadow(color: .black.opacity(hovering ? 0.28 : 0.12), radius: hovering ? 8 : 2, y: hovering ? 4 : 1)
            .scaleEffect(hovering && !reduceMotion ? 1.025 : 1)
            .padding(Metrics.ringGap)
            .overlay {
                // Concentric selection ring: radius = thumbnail radius + gap.
                RoundedRectangle(cornerRadius: Metrics.ringRadius, style: .continuous)
                    .strokeBorder(isCurrent ? Color.accentColor : Color.primary.opacity(0.45),
                                  lineWidth: isCurrent ? 2.5 : 1.5)
                    .opacity(isCurrent || keyboardFocused ? 1 : 0)
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 4) {
                    if let mode = appearanceBadge {
                        Image(systemName: mode.symbol)
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 17, height: 17)
                            .background(.black.opacity(0.45), in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                            .help(mode.help)
                    }
                    if alsoOn > 0 {
                        Circle().fill(.white.opacity(0.9)).frame(width: 6, height: 6)
                            .shadow(radius: 1)
                            .help("Also on another display")
                    }
                }
                .padding(Metrics.ringGap + 5)
            }
            .overlay(alignment: .topTrailing) {
                if hovering {
                    Button { store.route = .crop(wallpaper.id) } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(.black.opacity(0.45), in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                    }
                    .buttonStyle(PressStyle())
                    .padding(Metrics.ringGap + 5)
                    .help("Adjust \(wallpaper.displayName)…")
                    .transition(.opacity)
                }
            }
            .contentShape(Rectangle())
            .onHover { h in withAnimation(.wally(reduceMotion)) { hovering = h } }
            .onTapGesture { store.select(wallpaper.id) }
            .contextMenu { contextMenu }
            .help(wallpaper.displayName)
            .animation(.wally(reduceMotion), value: isCurrent)
            .animation(.wally(reduceMotion), value: keyboardFocused)
            // VoiceOver: one element per wallpaper, named and actionable.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(wallpaper.displayName)
            .accessibilityValue([isCurrent ? "Current wallpaper" : nil, appearanceBadge?.help].compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { store.select(wallpaper.id) }
            .accessibilityAction(named: "Adjust") { store.route = .crop(wallpaper.id) }
    }

    /// Sun / moon marker when this wallpaper is part of the Light & Dark pair.
    private var appearanceBadge: (symbol: String, help: String)? {
        let a = store.state.appearance
        let light = a.light == wallpaper.id, dark = a.dark == wallpaper.id
        let suffix = a.enabled ? "" : " (switching is off)"
        switch (light, dark) {
        case (true, true): return ("circle.lefthalf.filled", "Used in Light and Dark mode" + suffix)
        case (true, false): return ("sun.max.fill", "Used in Light mode" + suffix)
        case (false, true): return ("moon.fill", "Used in Dark mode" + suffix)
        default: return nil
        }
    }

    @ViewBuilder private var contextMenu: some View {
        if store.mode == .each {
            ForEach(store.displays) { d in
                Button("Set on \(d.name)") { store.select(wallpaper.id, key: d.id) }
            }
            Button("Set on All Displays") {
                for d in store.displays { store.state.assignments[d.id] = wallpaper.id }
                store.select(wallpaper.id, key: store.targetDisplayKey)
            }
            Divider()
        } else {
            Button("Set as Wallpaper") { store.select(wallpaper.id) }
            Divider()
        }
        Toggle(isOn: Binding(get: { store.state.appearance.light == wallpaper.id },
                             set: { store.setAppearanceWallpaper($0 ? wallpaper.id : nil, dark: false) })) {
            Label("Use in Light Mode", systemImage: "sun.max")
        }
        Toggle(isOn: Binding(get: { store.state.appearance.dark == wallpaper.id },
                             set: { store.setAppearanceWallpaper($0 ? wallpaper.id : nil, dark: true) })) {
            Label("Use in Dark Mode", systemImage: "moon")
        }
        Divider()
        Button("Adjust…") { store.route = .crop(wallpaper.id) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.fileURL(wallpaper)]) }
        Divider()
        Button("Remove from Wally", role: .destructive) { store.remove(wallpaper.id) }
    }
}

// MARK: - Update notice

/// One quiet line above the wallpapers when a newer Wally is out. Closing it hides it until the next version.
struct UpdateNotice: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let updates = UpdateChecker.shared

    var body: some View {
        Group {
            if let version = updates.toAnnounce {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    Text("Wally \(version) is available").font(.system(size: 12, weight: .medium))
                    Spacer()
                    Button("Get It") { updates.openDownloadPage() }
                        .controlSize(.small)
                        .help("Open the download page in your browser")
                    Button { updates.dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                            .frame(width: 20, height: 20).contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .help("Hide until the next version")
                    .accessibilityLabel("Hide this notice")
                }
                .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 6)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 12).padding(.bottom, 8)
                .transition(.opacity)
            }
        }
        .animation(.wally(reduceMotion), value: updates.toAnnounce)
    }
}

// MARK: - Control strip

/// Floating glass strip: what's on screen now, plus three Control Center–style toggles.
struct ControlStrip: View {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var showDockGlass = false

    var body: some View {
        let current = store.wallpaper(store.currentID(for: store.activeKey))
        let primary = store.wallpaper(store.menuBarWallpaperID)
        let key = store.activeKey
        let slideshow = store.slideshow(key)
        let glassOn = store.dockGlassLevel > 0.05

        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(current?.displayName ?? "No wallpaper set")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                if let sub = subtitle(slideshow) {
                    Text(sub)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            if MenuBarBackground.isAvailable {
                StripButton(symbol: "rectangle.topthird.inset.filled",
                            isOn: store.menuBarBackgroundOn,
                            remembered: primary?.menuBarBackground != nil,
                            label: "Menu bar background",
                            value: store.menuBarBackgroundOn ? "On" : "Off",
                            help: help("Menu bar background", store.menuBarBackgroundOn ? "on" : "off",
                                       primary, primary?.menuBarBackground != nil)) {
                    store.setMenuBarBackground(!store.menuBarBackgroundOn)
                }
            }

            StripButton(symbol: "rectangle.bottomthird.inset.filled",
                        isOn: glassOn,
                        remembered: primary?.dockGlass != nil,
                        label: "Dock glass",
                        value: DockGlass.label(store.dockGlassLevel),
                        help: help("Dock glass", DockGlass.label(store.dockGlassLevel).lowercased(),
                                   primary, primary?.dockGlass != nil)) {
                showDockGlass.toggle()
            }
            .popover(isPresented: $showDockGlass, arrowEdge: .top) { DockGlassPopover() }

            StripButton(symbol: slideshow.enabled ? "pause.fill" : "play.fill",
                        isOn: slideshow.enabled,
                        remembered: false,
                        label: "Slideshow",
                        value: slideshow.enabled ? "On, every \(intervalLabel(slideshow.interval))" : "Off",
                        help: slideshow.enabled ? "Stop the slideshow. Right-click for timing and shuffle."
                                                : "Start a slideshow. Right-click for timing and shuffle.") {
                store.updateSlideshow(key) { $0.enabled.toggle() }
            }
            .contextMenu { slideshowMenu(key, slideshow) }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .frame(height: Metrics.stripHeight)
        .background { stripBackground }
        .overlay {
            if contrast == .increased {
                RoundedRectangle(cornerRadius: Metrics.stripRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.6), lineWidth: 1)
            }
        }
        .animation(.wally(false), value: slideshow.enabled)
    }

    @ViewBuilder private var stripBackground: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.stripRadius, style: .continuous)
        if reduceTransparency {
            shape.fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
        } else if #available(macOS 26, *) {
            // Frosted fill keeps text legible over busy thumbnails; the glass adds the lit edge and depth.
            frosted(shape).glassEffect(.regular, in: shape)
        } else {
            frosted(shape)
                .overlay(shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.2), radius: 10, y: 3)
        }
    }

    /// Tinted base under the frost, so the strip stays readable over any thumbnail.
    private func frosted(_ shape: RoundedRectangle) -> some View {
        ZStack {
            shape.fill(Color(nsColor: .windowBackgroundColor).opacity(0.78))
            shape.fill(.regularMaterial)
        }
    }

    private func subtitle(_ cfg: SlideshowConfig) -> String? {
        var parts: [String] = []
        if store.mode == .each, let d = store.displays.first(where: { $0.id == store.activeKey }) { parts.append(d.name) }
        let current = store.wallpaper(store.currentID(for: store.activeKey))
        let dynamic = current.flatMap { SourceInfo.of(store.fileURL($0)).dynamic }
        if dynamic?.changesWithTime == true { parts.append("Changes through the day") }
        if store.state.appearance.enabled || dynamic?.changesWithTime == false { parts.append("Follows Light & Dark") }
        if cfg.enabled { parts.append("Slideshow every \(intervalLabel(cfg.interval))" + (cfg.shuffle ? ", shuffled" : "")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func help(_ what: String, _ state: String, _ w: Wallpaper?, _ remembered: Bool) -> String {
        guard let w else { return "\(what) is \(state)." }
        return remembered
            ? "\(what) is \(state). Remembered for \(w.displayName)."
            : "\(what) is \(state). Change it and Wally remembers it for \(w.displayName)."
    }

    @ViewBuilder private func slideshowMenu(_ key: String, _ cfg: SlideshowConfig) -> some View {
        Toggle("Slideshow", isOn: Binding(get: { cfg.enabled }, set: { on in store.updateSlideshow(key) { $0.enabled = on } }))
        Toggle("Shuffle", isOn: Binding(get: { cfg.shuffle }, set: { on in store.updateSlideshow(key) { $0.shuffle = on } }))
        Divider()
        Picker("Change Every", selection: Binding(get: { cfg.interval }, set: { v in store.updateSlideshow(key) { $0.interval = v } })) {
            ForEach(slideshowIntervals, id: \.1) { item in Text(item.0).tag(item.1) }
        }
    }
}

/// Round toggle button in the strip; fills with the accent colour when on.
/// A small dot means the current wallpaper remembers this setting.
struct StripButton: View {
    let symbol: String
    let isOn: Bool
    let remembered: Bool
    let label: String
    let value: String
    let help: String
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isOn ? Color.white : Color.primary)
                .frame(width: 34, height: 34)
                .background {
                    Circle().fill(isOn ? Color.accentColor : Color.primary.opacity(hovering ? 0.13 : 0.08))
                }
                .overlay(alignment: .topTrailing) {
                    if remembered {
                        Circle()
                            .fill(isOn ? Color.white : Color.accentColor)
                            .frame(width: 7, height: 7)
                            .overlay(Circle().strokeBorder(isOn ? Color.accentColor : Color.clear, lineWidth: 1))
                            .offset(x: -1, y: 1)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .onHover { h in withAnimation(.wally(reduceMotion)) { hovering = h } }
        .animation(.wally(reduceMotion), value: isOn)
        .help(help)
        .accessibilityLabel(label)
        .accessibilityValue(value + (remembered ? ", remembered for this wallpaper" : ""))
    }
}

/// Dock glass choices, anchored to its strip button: three clear steps, plus fine control.
struct DockGlassPopover: View {
    @Environment(Store.self) private var store
    @State private var draft: Double?

    var body: some View {
        let value = draft ?? store.dockGlassLevel
        let nearest = DockGlass.presets.min(by: { abs($0.1 - value) < abs($1.1 - value) })!.1
        let primary = store.wallpaper(store.menuBarWallpaperID)

        VStack(alignment: .leading, spacing: 12) {
            Text("Dock Glass").font(.system(size: 13, weight: .semibold))

            Picker("Dock glass", selection: Binding(get: { nearest }, set: { store.setDockGlass($0) })) {
                ForEach(DockGlass.presets, id: \.1) { p in Text(p.0).tag(p.1) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 8) {
                Text("Clear").font(.caption2).foregroundStyle(.secondary)
                Slider(value: Binding(get: { value }, set: { draft = $0; DockGlass.set($0, duration: 0) }), in: 0...1) { editing in
                    if !editing, let d = draft { store.setDockGlass(d); draft = nil }
                }
                .controlSize(.small)
                .accessibilityLabel("Fine adjustment")
                Text("Frosted").font(.caption2).foregroundStyle(.secondary)
            }

            Text(primary.map { "Remembered for \($0.displayName). Other glass in macOS follows too." }
                 ?? "Other glass in macOS follows too.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 270)
    }
}

// MARK: - Display bar

struct DisplayBar: View {
    @Environment(Store.self) private var store

    var body: some View {
        VStack(spacing: 8) {
            Picker("", selection: Binding(get: { store.state.displayMode }, set: { store.setMode($0) })) {
                ForEach(DisplayMode.allCases) { m in Text(m.label).tag(m) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help(store.state.displayMode.help)

            if store.state.displayMode == .each {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(store.displays) { d in
                            let selected = store.targetDisplayKey == d.id
                            Button { store.setTarget(d.id) } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "display").font(.system(size: 10))
                                    Text(d.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                                }
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .foregroundStyle(selected ? Color.white : Color.primary)
                                .background(selected ? Color.accentColor : Color.primary.opacity(0.07), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else {
                Text(store.state.displayMode.help).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }
}

