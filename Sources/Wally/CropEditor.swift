import SwiftUI

struct CropEditor: View {
    @Environment(Store.self) private var store
    let id: UUID

    @State private var scope: String? = nil      // nil = all displays
    @State private var fit = FitSetting()
    @State private var name = ""
    @State private var preview: NSImage?
    @State private var dragStart: CGPoint?

    private var wallpaper: Wallpaper? { store.wallpaper(id) }

    private var canvas: CGSize {
        let ds = store.displays
        if store.mode == .span, let first = ds.first {
            return ds.dropFirst().reduce(first.frame) { $0.union($1.frame) }.size
        }
        if let s = scope, let d = ds.first(where: { $0.id == s }) { return d.frame.size }
        if let d = ds.first(where: { $0.id == store.targetDisplayKey }) ?? ds.first { return d.frame.size }
        return CGSize(width: 16, height: 10)
    }

    private var imageSize: CGSize {
        guard let p = preview else { return CGSize(width: 16, height: 10) }
        return p.size
    }

    private var resolved: ResolvedFit {
        Renderer.resolve(fit, defaultMode: store.state.defaultFit, imageSize: imageSize, canvas: canvas)
    }

    private var isFill: Bool { if case .fill = resolved { return true } else { return false } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HeaderButton(symbol: "chevron.left", help: "Back to wallpapers") { commitAndClose() }
                    .accessibilityLabel("Back")
                    .keyboardShortcut(.cancelAction)
                TextField("Name", text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, weight: .semibold))
                    .onSubmit { store.rename(id, to: name) }
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            Divider()

            VStack(alignment: .leading, spacing: 14) {
                if store.hasMultipleDisplays && store.mode != .span {
                    Picker("Applies to", selection: $scope) {
                        Text("All displays").tag(String?.none)
                        ForEach(store.displays) { d in Text(d.name).tag(String?.some(d.id)) }
                    }
                    .onChange(of: scope) { _, _ in loadFit() }
                }

                previewBox

                Picker("", selection: $fit.mode) {
                    ForEach(FitMode.allCases) { m in Text(m.label).tag(m) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: fit.mode) { _, _ in commit() }

                Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

                appearanceSection

                Spacer(minLength: 0)

                HStack {
                    if let s = scope, wallpaper?.displayFits[s] != nil {
                        Button("Use Shared Setting") {
                            store.clearDisplayFit(id, display: s)
                            loadFit()
                            store.apply()
                        }
                    }
                    Button("Reset") {
                        fit = FitSetting()
                        commit()
                    }
                    Spacer()
                    Button("Set as Wallpaper") { store.select(id) }
                    Button("Done") { commitAndClose() }.keyboardShortcut(.defaultAction)
                }
                .controlSize(.small)
            }
            .padding(14)
        }
        .onAppear {
            name = wallpaper?.name ?? ""
            if store.mode == .each { scope = nil }
            loadFit()
        }
        .task(id: id) {
            guard let w = wallpaper else { return }
            let url = store.fileURL(w)
            let img = await Task.detached(priority: .userInitiated) { () -> NSImage? in
                guard let cg = Renderer.loadImage(url, maxPixel: 1400) else { return nil }
                return NSImage(cgImage: cg, size: CGSize(width: cg.width, height: cg.height))
            }.value
            preview = img
        }
    }

    // MARK: When this wallpaper is on

    /// What Wally sets whenever this wallpaper comes on screen. "Leave as is" means no change.
    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("When this wallpaper is on")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                if MenuBarBackground.isAvailable {
                    GridRow {
                    Text("Menu bar").gridColumnAlignment(.trailing)
                        Picker("Menu bar background", selection: Binding(
                            get: { wallpaper?.menuBarBackground },
                            set: { store.setMenuBarPreference(id, $0) })) {
                            Text("As is").tag(Bool?.none)
                            Text("Background").tag(Bool?.some(true))
                            Text("Clear").tag(Bool?.some(false))
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                        .help("Show a background behind the menu bar while this wallpaper is on.")
                    }
                }
                GridRow {
                    Text("Dock glass")
                    Picker("Dock glass", selection: Binding(
                        get: { wallpaper?.dockGlass.map { v in DockGlass.presets.min(by: { abs($0.1 - v) < abs($1.1 - v) })!.1 } },
                        set: { store.setDockGlassPreference(id, $0) })) {
                        Text("As is").tag(Double?.none)
                        ForEach(DockGlass.presets, id: \.1) { p in Text(p.0).tag(Double?.some(p.1)) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                    .help("How frosted the Dock and other glass look while this wallpaper is on.")
                }
            }
            .font(.system(size: 12))
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: Metrics.thumbRadius + 2, style: .continuous))
        }
    }

    private var hint: String {
        switch fit.mode {
        case .auto: return "Wally picks the better fit for this picture's shape. Currently: \(isFill ? "Fill" : "Extend")."
        case .fill: return "Fill crops the picture to the screen. Drag the preview to choose what stays."
        case .extend: return "Extend shows the whole picture and continues its edges with a soft blur."
        }
    }

    private var previewBox: some View {
        let aspect = canvas.width / max(canvas.height, 1)
        return GeometryReader { geo in
            let fw = geo.size.width, fh = geo.size.height
            ZStack {
                Color.black
                if let img = preview {
                    let iw = imageSize.width, ih = imageSize.height
                    switch resolved {
                    case .fill:
                        let s = max(fw / iw, fh / ih)
                        let dw = iw * s, dh = ih * s
                        let left = (fw - dw) * fit.focalX
                        let top = (fh - dh) * fit.focalY
                        Image(nsImage: img).resizable()
                            .frame(width: dw, height: dh)
                            .position(x: left + dw / 2, y: top + dh / 2)
                            .gesture(
                                DragGesture()
                                    .onChanged { v in
                                        if dragStart == nil { dragStart = CGPoint(x: fit.focalX, y: fit.focalY) }
                                        guard let st = dragStart else { return }
                                        if abs(fw - dw) > 0.5 { fit.focalX = min(1, max(0, st.x + v.translation.width / (fw - dw))) }
                                        if abs(fh - dh) > 0.5 { fit.focalY = min(1, max(0, st.y + v.translation.height / (fh - dh))) }
                                    }
                                    .onEnded { _ in
                                        dragStart = nil
                                        if fit.mode == .auto { fit.mode = .fill }
                                        commit()
                                    }
                            )
                    case .extend:
                        Image(nsImage: img).resizable().scaledToFill()
                            .frame(width: fw * 1.1, height: fh * 1.1)
                            .blur(radius: 18)
                            .brightness(-0.06)
                        Image(nsImage: img).resizable().scaledToFit()
                            .frame(width: fw, height: fh)
                            .shadow(color: .black.opacity(0.35), radius: 10)
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: fw, height: fh)
            .clipped()
        }
        .aspectRatio(aspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.thumbRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Metrics.thumbRadius, style: .continuous).strokeBorder(.primary.opacity(0.12)))
        .frame(maxWidth: .infinity, maxHeight: 190)
        .overlay(alignment: .center) {
            if isFill && preview != nil && dragStart == nil {
                Image(systemName: "hand.draw").font(.system(size: 18)).foregroundStyle(.white.opacity(0.7))
                    .shadow(radius: 3).allowsHitTesting(false)
            }
        }
    }

    private func loadFit() {
        guard let w = wallpaper else { return }
        if let s = scope { fit = w.displayFits[s] ?? w.fit } else { fit = w.fit }
    }

    private func commit() {
        store.updateFit(id, display: scope, fit)
        if store.state.assignments.values.contains(id) { store.applySoon() }
    }

    private func commitAndClose() {
        store.rename(id, to: name)
        commit()
        store.route = .grid
    }
}
