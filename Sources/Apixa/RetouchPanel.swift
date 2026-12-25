import SwiftUI

/// Right panel ▸ Masks (masks + Lens Blur), Erase (Magic Eraser) or History.
struct RetouchPanel: View {
    @Environment(LibraryStore.self) private var store
    @Bindable var asset: PhotoAsset
    var section: InspectorTab = .masks
    @ViewState private var models = ModelManager.shared
    /// Adjustments when a slider drag began (one undo step per drag).
    @ViewState private var dragStart: Adjustments?
    @ViewState private var people: [AIMasks.Found] = []
    @ViewState private var suggestions: [AIMasks.Found] = []
    @ViewState private var finding = false
    @ViewState private var renaming: UUID?
    @ViewState private var newName = ""

    private var source: MaskSource? { LibraryStore.maskSource(asset, previewRaw: store.previewRaw) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                switch section {
                case .erase: eraserSection
                case .history: HistoryList()
                default:
                    masksSection
                    Divider()
                    lensBlurSection
                }
            }
            .padding(16)
        }
        .scrollIndicators(.visible, axes: .vertical)
        .task(id: asset.id) {
            people = []; suggestions = []
            if let src = source { people = await Blocking.run { AIMasks.instances(src, people: true) } }
        }
    }

    // MARK: Masks

    private var masksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Masks").font(.headline)
                Spacer()
                Toggle(isOn: Binding(get: { store.showMaskOverlay }, set: { store.showMaskOverlay = $0 })) {
                    Image(systemName: "eye.circle")
                }
                .toggleStyle(.button).controlSize(.small)
                .help("Show the selected mask as a red overlay (O)")
                presetsMenu
                addMaskMenu
            }
            if asset.adjustments.masks.isEmpty {
                Text("What do you want to change? Tap one, then move its sliders.")
                    .font(.callout).foregroundStyle(.secondary)
                maskTiles
                Text("One-tap fixes").font(.caption.bold()).foregroundStyle(.secondary).padding(.top, 4)
                presetTiles
            }
            ForEach(asset.adjustments.masks) { m in
                maskRow(m)
                if store.selectedMaskID == m.id { maskDetail(m) }
            }
        }
    }

    // MARK: Tiles (empty state: big, labelled, one tap)

    private static let tileColumns = [GridItem(.adaptive(minimum: 84), spacing: 8)]

    private var maskTiles: some View {
        LazyVGrid(columns: Self.tileColumns, spacing: 8) {
            Tile("Subject", "person.and.background.dotted") { store.addMask(asset, .subject(nil)) }
            Tile("Background", "photo") { store.addMask(asset, .subject(nil), invert: true, name: "Background") }
            Tile("People", "person.2") { store.addMask(asset, .person(nil)) }
            Tile("Tap a Thing", "hand.tap") {
                store.addMask(asset, .object(ObjectPrompt(points: [], positive: [], model: models.objectModelID, choice: nil)))
            }
            Tile("Paint", "paintbrush.pointed") { store.addMask(asset, .brush([])) }
            Tile("Fade", "square.split.1x2") {
                store.addMask(asset, .linear(LinearShape(start: NPoint(0.5, 0), end: NPoint(0.5, 0.5))))
            }
            Tile("Circle", "circle.dashed") {
                store.addMask(asset, .radial(RadialShape(center: NPoint(0.5, 0.5), rx: 0.25, ry: 0.25, angle: asset.adjustments.angle, feather: 0.5)))
            }
            Tile("A Colour", "eyedropper") {
                store.addMask(asset, .color(ColorRangeShape(sample: NPoint(0.5, 0.5), lab: [50, 0, 0], range: 0.3)))
            }
            Tile("Bright Parts", "sun.max") {
                store.addMask(asset, .luminance(RangeShape(low: 0.7, high: 1, smooth: 0.15)), name: "Highlights")
            }
        }
    }

    private var presetTiles: some View {
        LazyVGrid(columns: Self.tileColumns, spacing: 8) {
            ForEach(MaskPreset.allCases) { p in
                Tile(p.rawValue, p.symbol) { Task { await store.applyPreset(p, to: [asset]) } }
            }
        }
    }

    private var eraseTiles: some View {
        LazyVGrid(columns: Self.tileColumns, spacing: 8) {
            Tile("Tap a Thing", "hand.tap") {
                store.addErase(asset, .object(ObjectPrompt(points: [], positive: [], model: models.objectModelID, choice: nil)))
            }
            Tile("Paint Over It", "paintbrush.pointed") { store.addErase(asset, .brush([])) }
            ForEach(Array(people.enumerated()), id: \.offset) { i, f in
                Tile("Person \(i + 1) (\(position(f.box)))", "person.crop.circle.badge.minus") {
                    store.addErase(asset, .person(f.point), name: "Person \(i + 1)")
                }
            }
        }
    }

    private var presetsMenu: some View {
        Menu {
            Section("This photo") {
                ForEach(MaskPreset.allCases) { p in
                    Button { Task { await store.applyPreset(p, to: [asset]) } } label: { Label(p.rawValue, systemImage: p.symbol) }
                }
            }
            if store.selectedGroupAssets.count > 1 {
                Section("All selected (\(store.selectedGroupAssets.count))") {
                    ForEach(MaskPreset.allCases) { p in
                        Button(p.rawValue) { Task { await store.applyPreset(p, to: store.selectedGroupAssets) } }
                    }
                }
            }
        } label: { Label("Presets", systemImage: "wand.and.rays") }
        .menuStyle(.borderlessButton).fixedSize()
        .help("One-click masks. Subject, people and sky are found again on every photo.")
    }

    private var addMaskMenu: some View {
        Menu {
            shapeItems { shape, invert, name in store.addMask(asset, shape, invert: invert, name: name) }
        } label: { Image(systemName: "plus") }
        .menuStyle(.borderlessButton).fixedSize()
        .help("Add a mask")
    }

    /// The ways to start a selection; shared by masks, mask parts and erases.
    @ViewBuilder
    private func shapeItems(background: Bool = true, _ make: @escaping (MaskShape, Bool, String?) -> Void) -> some View {
        Section("AI") {
            Button { make(.subject(nil), false, nil) } label: { Label("Subject", systemImage: "person.and.background.dotted") }
            if background {
                Button { make(.subject(nil), true, "Background") } label: { Label("Background", systemImage: "photo") }
            }
            Button { make(.person(nil), false, nil) } label: { Label("All People", systemImage: "person.2") }
            if people.count > 1 {
                Menu("One Person") {
                    ForEach(Array(people.enumerated()), id: \.offset) { i, f in
                        Button("Person \(i + 1) (\(position(f.box)))") { make(.person(f.point), false, "Person \(i + 1)") }
                    }
                }
            }
            Button { make(.object(ObjectPrompt(points: [], positive: [], model: models.objectModelID, choice: nil)), false, nil) } label: {
                Label("Select Object…", systemImage: "cursorarrow.click.2")
            }
            Button { make(.depth(RangeShape(low: 0.5, high: 1, smooth: 0.2)), false, "Near") } label: {
                Label(models.isInstalled(.depthSmall) ? "Depth Range" : "Depth Range (needs Depth Anything)", systemImage: "square.3.layers.3d.down.right")
            }
            .disabled(!models.isInstalled(.depthSmall))
        }
        Section("Draw") {
            Button { make(.brush([]), false, nil) } label: { Label("Brush", systemImage: "paintbrush.pointed") }
            Button { make(.linear(LinearShape(start: NPoint(0.5, 0), end: NPoint(0.5, 0.5))), false, nil) } label: { Label("Linear Gradient", systemImage: "square.split.1x2") }
            Button { make(.radial(RadialShape(center: NPoint(0.5, 0.5), rx: 0.25, ry: 0.25, angle: asset.adjustments.angle, feather: 0.5)), false, nil) } label: { Label("Radial Gradient", systemImage: "circle.dashed") }
        }
        Section("Range") {
            Button { make(.color(ColorRangeShape(sample: NPoint(0.5, 0.5), lab: [50, 0, 0], range: 0.3)), false, nil) } label: { Label("Color Range", systemImage: "eyedropper") }
            Button { make(.luminance(RangeShape(low: 0.7, high: 1, smooth: 0.15)), false, "Highlights") } label: { Label("Luminance Range", systemImage: "sun.max") }
        }
    }

    private func position(_ box: CGRect) -> String {
        let x = box.midX
        return x < 0.33 ? "left" : x > 0.67 ? "right" : "centre"
    }

    private func maskRow(_ m: Mask) -> some View {
        let selected = store.selectedMaskID == m.id
        return HStack(spacing: 8) {
            Toggle("", isOn: Binding(get: { m.enabled }, set: { v in store.updateMask(asset, m.id, v ? "Show Mask" : "Hide Mask") { $0.enabled = v } }))
                .toggleStyle(.checkbox).labelsHidden()
                .help("Turn this mask on or off")
            Image(systemName: m.parts.first?.shape.symbol ?? "circle.dashed").foregroundStyle(.secondary).frame(width: 18)
            if renaming == m.id {
                TextField("Name", text: $newName, onCommit: {
                    let n = newName.trimmingCharacters(in: .whitespaces)
                    if !n.isEmpty { store.updateMask(asset, m.id, "Rename Mask") { $0.name = n } }
                    renaming = nil
                })
                .textFieldStyle(.roundedBorder)
            } else {
                Text(m.name).lineLimit(1).foregroundStyle(m.enabled ? .primary : .secondary)
            }
            Spacer()
            if !m.adjust.isIdentity { Circle().fill(Color.accentColor).frame(width: 6, height: 6).help("Has adjustments") }
            Menu {
                Button("Rename") { newName = m.name; renaming = m.id }
                Button("Duplicate") { store.duplicateMask(asset, m.id) }
                Button(m.invert ? "Don't Invert" : "Invert") { store.updateMask(asset, m.id, "Invert Mask") { $0.invert.toggle() } }
                Button("Reset Sliders") { store.updateMask(asset, m.id, "Reset Mask Sliders") { $0.adjust = LocalAdjustments() } }
                    .disabled(m.adjust.isIdentity)
                Divider()
                Button("Delete Mask", role: .destructive) { store.deleteMask(asset, m.id) }
            } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).fixedSize()
        }
        .padding(.vertical, 5).padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08)))
        .contentShape(Rectangle())
        .onTapGesture {
            store.selectedMaskID = selected ? nil : m.id
            store.selectedEraseID = nil
            if store.retouch != nil { store.retouch = nil }
        }
    }

    @ViewBuilder
    private func maskDetail(_ m: Mask) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(m.parts.enumerated()), id: \.element.id) { i, p in
                partRow(p, index: i, in: .mask(m.id),
                        delete: m.parts.count > 1 ? { store.deletePart(asset, mask: m.id, part: p.id) } : nil)
            }
            HStack {
                ForEach(PartMode.allCases) { mode in
                    Menu {
                        shapeItems(background: false) { shape, invert, _ in
                            store.addPart(asset, mask: m.id, shape, mode: mode)
                            if invert { store.updateMask(asset, m.id, "Invert Part") { mm in if !mm.parts.isEmpty { mm.parts[mm.parts.count - 1].invert = true } } }
                        }
                    } label: { Label(mode.rawValue, systemImage: mode.symbol).font(.caption) }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help(mode == .add ? "Add more area" : mode == .subtract ? "Remove an area from this mask" : "Keep only where both overlap")
                }
            }
            maskSlider("Amount", m, \.amount, 0...1, format: "%.0f%%", scale: 100)
            maskSlider("Feather", m, \.feather, 0...1, format: "%.0f%%", scale: 100)
            Divider()
            localGroup("Light", m, [("Exposure", \.exposure, -4...4), ("Contrast", \.contrast, -1...1),
                                    ("Highlights", \.highlights, -1...1), ("Shadows", \.shadows, -1...1),
                                    ("Whites", \.whites, -1...1), ("Blacks", \.blacks, -1...1)])
            localGroup("Color", m, [("Temperature", \.temperature, -3000...3000), ("Tint", \.tint, -100...100),
                                    ("Hue", \.hue, -180...180), ("Saturation", \.saturation, -1...1), ("Vibrance", \.vibrance, -1...1)])
            localGroup("Effects", m, [("Texture", \.texture, -1...1), ("Clarity", \.clarity, -1...1), ("Dehaze", \.dehaze, -1...1),
                                      ("Sharpness", \.sharpness, -1...1), ("Noise reduction", \.noise, 0...1)])
        }
        .padding(.leading, 10)
    }

    /// Changes one part inside a mask or erase.
    private static func withPart(_ a: inout Adjustments, _ t: RetouchSession.Target, _ pid: UUID, _ f: (inout MaskPart) -> Void) {
        switch t {
        case .mask(let id):
            if let i = a.masks.firstIndex(where: { $0.id == id }), let j = a.masks[i].parts.firstIndex(where: { $0.id == pid }) { f(&a.masks[i].parts[j]) }
        case .erase(let id):
            if let i = a.erases.firstIndex(where: { $0.id == id }), let j = a.erases[i].parts.firstIndex(where: { $0.id == pid }) { f(&a.erases[i].parts[j]) }
        case .lensFocus:
            break
        }
    }

    private func partRow(_ p: MaskPart, index: Int, in target: RetouchSession.Target, delete: (() -> Void)?) -> some View {
        let pid = p.id
        let editing = store.retouch?.partID == pid
        let edit = { if let t = LibraryStore.tool(for: p.shape) { store.retouch = RetouchSession(target: target, tool: t, partID: pid, mode: p.mode) } }
        // One undo step for a click…
        let update: (String, (inout MaskPart) -> Void) -> Void = { name, f in store.edit(asset, name) { Self.withPart(&$0, target, pid, f) } }
        // …and live while a slider drags (committed on release).
        let slide: (String, @escaping (inout MaskPart, Double) -> Void) -> (Double) -> Void = { name, f in
            live(name) { a, v in Self.withPart(&a, target, pid) { f(&$0, v) } }
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: index == 0 ? "circle.fill" : p.mode.symbol).font(.caption).foregroundStyle(.secondary)
                Text(p.shape.title + (p.invert ? " (inverted)" : "")).font(.callout)
                if p.shape.isAI, !aiReady(p.shape) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help("Its model isn't installed (Settings ▸ AI)")
                }
                Spacer()
                if LibraryStore.tool(for: p.shape) != nil {
                    Button(editing ? "Editing" : "Edit", action: edit).controlSize(.small).disabled(editing)
                }
                Button { update("Invert Part") { $0.invert.toggle() } } label: { Image(systemName: "circle.lefthalf.filled") }
                    .buttonStyle(.borderless).help("Invert this part")
                if let delete { Button(action: delete) { Image(systemName: "xmark.circle") }.buttonStyle(.borderless).help("Remove this part") }
            }
            switch p.shape {
            case .radial(let g):
                sliderRow("Feather", value: g.feather, range: 0...1, format: "%.0f%%", scale: 100, reset: 0.5,
                          set: slide("Radial Feather") { p, v in if case .radial(var r) = p.shape { r.feather = v; p.shape = .radial(r) } })
            case .color(let c):
                sliderRow("Range", value: c.range, range: 0.05...1, format: "%.2f", reset: 0.3,
                          set: slide("Color Range") { p, v in if case .color(var r) = p.shape { r.range = v; p.shape = .color(r) } })
            case .luminance(let r), .depth(let r):
                let isDepth: Bool = { if case .depth = p.shape { return true }; return false }()
                sliderRow(isDepth ? "Far" : "From", value: r.low, range: 0...1, format: "%.2f", reset: r.low,
                          set: slide("Range") { p, v in Self.setRange(&p, low: v) })
                sliderRow(isDepth ? "Near" : "To", value: r.high, range: 0...1, format: "%.2f", reset: r.high,
                          set: slide("Range") { p, v in Self.setRange(&p, high: v) })
                sliderRow("Smoothness", value: r.smooth, range: 0...0.5, format: "%.2f", reset: r.smooth,
                          set: slide("Range") { p, v in Self.setRange(&p, smooth: v) })
            case .object(let o):
                if let model = AIModel(rawValue: o.model) { Text(model.title).font(.caption2).foregroundStyle(.secondary) }
            default:
                EmptyView()
            }
        }
    }

    private static func setRange(_ p: inout MaskPart, low: Double? = nil, high: Double? = nil, smooth: Double? = nil) {
        func f(_ r: inout RangeShape) {
            if let low { r.low = min(low, r.high) }
            if let high { r.high = max(high, r.low) }
            if let smooth { r.smooth = smooth }
        }
        switch p.shape {
        case .luminance(var r): f(&r); p.shape = .luminance(r)
        case .depth(var r): f(&r); p.shape = .depth(r)
        default: break
        }
    }

    private func aiReady(_ s: MaskShape) -> Bool {
        switch s {
        case .object(let o): return AIMasks.resolvedSegmenter(o.model) != nil
        case .depth: return models.isInstalled(.depthSmall)
        default: return true
        }
    }

    // MARK: Sliders (live while dragging, one undo step per drag)

    private func began() { if dragStart == nil { dragStart = asset.adjustments } }
    private func ended(_ name: String) {
        if let old = dragStart { store.commitAdjustments(asset, from: old, name: name) }
        dragStart = nil
    }

    private func live(_ name: String, _ set: @escaping (inout Adjustments, Double) -> Void) -> (Double) -> Void {
        { v in var a = asset.adjustments; set(&a, v); asset.adjustments = a }
    }

    private func sliderRow(_ title: String, value: Double, range: ClosedRange<Double>, format: String, scale: Double = 1,
                           reset: Double = 0, set: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.callout)
                Spacer()
                Text(String(format: format, value * scale)).font(.caption.monospacedDigit())
                    .foregroundStyle(value == reset ? .secondary : .primary)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { began(); set(reset); ended("Reset \(title)") }
            Slider(value: Binding(get: { value }, set: set), in: range) { editing in
                if editing { began() } else { ended(title) }
            }
            .controlSize(.small)
        }
        .help("Double-click to reset.")
    }

    private func maskSlider(_ title: String, _ m: Mask, _ kp: WritableKeyPath<Mask, Double>, _ range: ClosedRange<Double>,
                            format: String, scale: Double = 1) -> some View {
        let id = m.id
        return sliderRow(title, value: m[keyPath: kp], range: range, format: format, scale: scale,
                         reset: kp == \Mask.amount ? 1 : 0,
                         set: live(title) { a, v in if let i = a.masks.firstIndex(where: { $0.id == id }) { a.masks[i][keyPath: kp] = v } })
    }

    private func localGroup(_ title: String, _ m: Mask, _ rows: [(String, WritableKeyPath<LocalAdjustments, Double>, ClosedRange<Double>)]) -> some View {
        let id = m.id
        return CollapsibleSection(title: "Mask · " + title) {
            ForEach(rows, id: \.0) { row in
                let fmt = row.1 == \LocalAdjustments.temperature ? "%+.0f K" : row.1 == \LocalAdjustments.hue ? "%+.0f°" : row.1 == \LocalAdjustments.tint ? "%+.0f" : "%+.2f"
                sliderRow(row.0, value: m.adjust[keyPath: row.1], range: row.2, format: fmt,
                          set: live(row.0) { a, v in if let i = a.masks.firstIndex(where: { $0.id == id }) { a.masks[i].adjust[keyPath: row.1] = v } })
            }
        }
    }

    // MARK: Magic Eraser

    private var eraserSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Magic Eraser").font(.headline)
                Spacer()
                Menu {
                    Button { store.addErase(asset, .brush([])) } label: { Label("Brush Over It", systemImage: "paintbrush.pointed") }
                    Button { store.addErase(asset, .object(ObjectPrompt(points: [], positive: [], model: models.objectModelID, choice: nil))) } label: {
                        Label("Click the Object", systemImage: "cursorarrow.click.2")
                    }
                    if people.count > 1 {
                        Menu("Remove a Person") {
                            ForEach(Array(people.enumerated()), id: \.offset) { i, f in
                                Button("Person \(i + 1) (\(position(f.box)))") { store.addErase(asset, .person(f.point), name: "Person \(i + 1)") }
                            }
                        }
                    }
                } label: { Image(systemName: "plus") }
                .menuStyle(.borderlessButton).fixedSize()
            }
            if !models.isInstalled(.lama) {
                HStack(alignment: .top) {
                    Image(systemName: "sparkles").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Erasing works now with the built-in fill. The LaMa AI model (\(ByteCountFormatter.string(fromByteCount: Int64(AIModel.lama.downloadSize), countStyle: .file))) fills large objects far better.")
                            .font(.caption).foregroundStyle(.secondary)
                        installButton(.lama)
                    }
                }
            }
            HStack {
                Button {
                    guard let src = source else { return }
                    finding = true
                    Task {
                        suggestions = await Blocking.run { Self.distractions(src) }
                        finding = false
                        if suggestions.isEmpty { store.statusMessage = "No distractions found" }
                    }
                } label: { Label(finding ? "Looking…" : "Find Distractions", systemImage: "sparkle.magnifyingglass") }
                .disabled(finding || source == nil)
                .help("Finds smaller people and objects that pull attention from the main subject")
                Spacer()
            }
            if !suggestions.isEmpty {
                Text("Suggestions").font(.caption.bold()).foregroundStyle(.secondary)
                ForEach(Array(suggestions.enumerated()), id: \.offset) { i, f in
                    HStack {
                        Text("Object \(i + 1) · \(position(f.box)) · \(String(format: "%.1f", f.area * 100))% of frame").font(.callout)
                        Spacer()
                        Button("Erase") {
                            store.addErase(asset, f.box.width * f.box.height > 0 && isPerson(f) ? .person(f.point) : .subject(f.point), name: "Distraction \(i + 1)")
                            store.retouch = nil
                            suggestions.remove(at: i)
                        }
                        .controlSize(.small)
                    }
                }
            }
            Text("What should disappear? Tap one, then point at it on the photo.")
                .font(.callout).foregroundStyle(.secondary)
            eraseTiles
            ForEach(asset.adjustments.erases) { e in
                eraseRow(e)
                if store.selectedEraseID == e.id { eraseDetail(e) }
            }
        }
    }

    private func isPerson(_ f: AIMasks.Found) -> Bool { people.contains { $0.point == f.point } }

    /// Every instance except the largest (the main subject), people first. Tiny specks are left out.
    nonisolated static func distractions(_ src: MaskSource) -> [AIMasks.Found] {
        let ppl = AIMasks.instances(src, people: true)
        let objs = AIMasks.instances(src, people: false)
        let main = (ppl + objs).max { $0.area < $1.area }
        var out: [AIMasks.Found] = []
        for f in ppl + objs where f != main && f.area > 0.0005 && f.area < 0.25 {
            // Same thing found twice (a person is also a foreground object).
            if out.contains(where: { $0.box.intersection(f.box).width * $0.box.intersection(f.box).height > 0.6 * f.box.width * f.box.height }) { continue }
            out.append(f)
        }
        return Array(out.prefix(8))
    }

    private func eraseRow(_ e: EraseOp) -> some View {
        let selected = store.selectedEraseID == e.id
        return HStack(spacing: 8) {
            Toggle("", isOn: Binding(get: { e.enabled }, set: { v in store.updateErase(asset, e.id, v ? "Show Erase" : "Hide Erase") { $0.enabled = v } }))
                .toggleStyle(.checkbox).labelsHidden()
            Image(systemName: "eraser").foregroundStyle(.secondary)
            Text(e.name).lineLimit(1).foregroundStyle(e.enabled ? .primary : .secondary)
            Spacer()
            Text(e.engine.rawValue).font(.caption2).foregroundStyle(.secondary)
            Button { store.deleteErase(asset, e.id) } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless).help("Delete this erase")
        }
        .padding(.vertical, 5).padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08)))
        .contentShape(Rectangle())
        .onTapGesture {
            store.selectedEraseID = selected ? nil : e.id
            store.selectedMaskID = nil
            if store.retouch != nil { store.retouch = nil }
        }
    }

    @ViewBuilder
    private func eraseDetail(_ e: EraseOp) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(e.parts.enumerated()), id: \.element.id) { i, p in
                partRow(p, index: i, in: .erase(e.id),
                        delete: e.parts.count > 1 ? { store.updateErase(asset, e.id, "Remove Part") { $0.parts.removeAll { $0.id == p.id } } } : nil)
            }
            HStack {
                Button { store.addErasePart(asset, erase: e.id, .brush([]), mode: .add) } label: { Label("Brush More", systemImage: "plus.circle").font(.caption) }
                Button { store.addErasePart(asset, erase: e.id, .brush([]), mode: .subtract) } label: { Label("Brush Less", systemImage: "minus.circle").font(.caption) }
                    Button { store.addErasePart(asset, erase: e.id, .object(ObjectPrompt(points: [], positive: [], model: models.objectModelID, choice: nil)), mode: .add) } label: { Label("Object", systemImage: "cursorarrow.click.2").font(.caption) }
            }
            .buttonStyle(.borderless)
            sliderRow("Grow selection", value: e.grow, range: 0...1, format: "%.0f%%", scale: 100, reset: 0.3,
                      set: live("Grow") { a, v in if let i = a.erases.firstIndex(where: { $0.id == e.id }) { a.erases[i].grow = v } })
            Picker("Fill", selection: Binding(get: { e.engine }, set: { v in store.updateErase(asset, e.id, "Fill Engine") { $0.engine = v } })) {
                ForEach(FillEngine.allCases) { Text($0.rawValue).tag($0) }
            }
            .controlSize(.small)
            if e.engine != .builtIn && !models.isInstalled(.lama) {
                Text("LaMa isn't installed, so the built-in fill is used.").font(.caption).foregroundStyle(.secondary)
            }
            Text("The fill is made once (a few seconds) and kept, so later edits stay fast.").font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.leading, 10)
    }

    // MARK: Lens blur

    private var lensBlurSection: some View {
        let b = asset.adjustments.lensBlur
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Lens Blur").font(.headline)
                Spacer()
                Toggle("", isOn: Binding(get: { b?.enabled ?? false }, set: { v in store.setLensBlur(asset, v ? "Lens Blur On" : "Lens Blur Off") { $0.enabled = v } }))
                    .toggleStyle(.switch).labelsHidden().controlSize(.small)
                    .disabled(!models.isInstalled(.depthSmall))
            }
            if !models.isInstalled(.depthSmall) {
                Text("Blurs the background by distance, like a wide-open lens. Needs Depth Anything (\(ByteCountFormatter.string(fromByteCount: Int64(AIModel.depthSmall.downloadSize), countStyle: .file))).")
                    .font(.caption).foregroundStyle(.secondary)
                installButton(.depthSmall)
            } else if let b, b.enabled {
                sliderRow("Blur", value: b.amount, range: 0...1, format: "%.0f%%", scale: 100, reset: 0.5,
                          set: live("Lens Blur") { a, v in a.lensBlur?.amount = v })
                sliderRow("Depth in focus", value: b.range, range: 0.01...0.5, format: "%.2f", reset: 0.12,
                          set: live("Focus Range") { a, v in a.lensBlur?.range = v })
                Toggle("Keep subject sharp", isOn: Binding(get: { b.protectSubject }, set: { v in store.setLensBlur(asset, "Keep Subject Sharp") { $0.protectSubject = v } }))
                HStack {
                    Button { store.retouch = RetouchSession(target: .lensFocus, tool: .focus) } label: { Label("Pick Focus", systemImage: "scope") }
                    if b.focus != nil {
                        Button("Focus on Subject") { store.setLensBlur(asset, "Focus on Subject") { $0.focus = nil } }
                    }
                }
                .controlSize(.small)
            }
        }
    }

    private func installButton(_ m: AIModel) -> some View {
        Group {
            switch models.state(m) {
            case .downloading(let p):
                HStack { ProgressView(value: p).frame(width: 120); Button("Cancel") { models.cancel(m) }.controlSize(.small) }
            case .installing:
                HStack { ProgressView().controlSize(.small); Text("Installing…").font(.caption) }
            case .failed(let msg):
                VStack(alignment: .leading) {
                    Text(msg).font(.caption).foregroundStyle(.red)
                    Button("Try Again") { models.install(m) }.controlSize(.small)
                }
            case .installed:
                EmptyView()
            case .notInstalled:
                Button("Download \(m.title)") { models.install(m) }.controlSize(.small)
            }
        }
    }
}

/// Every step you can undo, most recent first; click one to go back to it.
/// A big square button: icon on top, words below.
struct Tile: View {
    let title: String, symbol: String, action: () -> Void
    init(_ title: String, _ symbol: String, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.action = action
    }

    @ViewState private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 22)).frame(height: 26)
                Text(title).font(.caption.weight(.medium)).multilineTextAlignment(.center).lineLimit(2)
            }
            .frame(maxWidth: .infinity, minHeight: 72)
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(hover ? 0.14 : 0.07)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(hover ? 0.25 : 0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(title)
    }
}

struct HistoryList: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        CollapsibleSection(title: "History") {
            let undo = store.undoNames, redo = store.redoNames
            if undo.isEmpty && redo.isEmpty {
                Text("Nothing yet.").font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                // Redo steps (greyed) above the current state, undo steps below.
                ForEach(Array(redo.enumerated()), id: \.offset) { i, name in
                    row(name, current: false, future: true) { store.step(-(redo.count - i)) }
                }
                ForEach(Array(undo.prefix(40).enumerated()), id: \.offset) { i, name in
                    row(name, current: i == 0, future: false) { store.step(i) }
                }
                if !undo.isEmpty {
                    row("Before these edits", current: false, future: false) { store.step(undo.count) }
                }
            }
        }
    }

    private func row(_ name: String, current: Bool, future: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Image(systemName: current ? "arrowtriangle.right.fill" : "circle.fill")
                    .font(.system(size: current ? 8 : 4)).frame(width: 10)
                Text(name).lineLimit(1)
                Spacer()
            }
            .font(.callout)
            .foregroundStyle(future ? .tertiary : current ? .primary : .secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(current)
    }
}

/// Settings ▸ AI: which models are installed, which ones to use.
struct AISettings: View {
    @ViewState private var models = ModelManager.shared

    var body: some View {
        Form {
            Section {
                Picker("Select objects with", selection: Binding(get: { models.useAppleObjects ? "apple" : models.segmenter.rawValue },
                                                                 set: { v in
                                                                     if v == "apple" { models.useAppleObjects = true }
                                                                     else if let m = AIModel(rawValue: v) { models.useAppleObjects = false; models.segmenter = m }
                                                                 })) {
                    Text("Apple (built-in, recommended)").tag("apple")
                    ForEach(AIModel.segmenters) { Text($0.title + (models.isInstalled($0) ? "" : " (not installed)")).tag($0.rawValue) }
                }
                Picker("Magic Eraser fill", selection: Binding(get: { models.fillEngine }, set: { models.fillEngine = $0 })) {
                    Text("Automatic (LaMa for large areas)").tag(FillEngine.auto)
                    Text("LaMa (AI)").tag(FillEngine.ai)
                    Text("Built-in").tag(FillEngine.builtIn)
                }
            } footer: {
                Text("Subject, Background, People and object masks use Apple's built-in segmentation (macOS downloads it once). Everything runs on this Mac; photos are never uploaded.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Models") {
                ForEach(AIModel.allCases) { m in row(m) }
            }
            Section {
                Button("Show Models Folder in Finder") {
                    try? FileManager.default.createDirectory(at: ModelStore.root, withIntermediateDirectories: true)
                    NSWorkspace.shared.activateFileViewerSelecting([ModelStore.root])
                }
            } footer: {
                Text("Models download once from Hugging Face at a pinned version and are checked against their SHA-256 before use. Removing one moves it to the Trash.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { models.refresh() }
    }

    private func row(_ m: AIModel) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(m.title)
                Text(m.purpose).font(.caption).foregroundStyle(.secondary)
                Text(m.credit).font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text(ByteCountFormatter.string(fromByteCount: Int64(m.downloadSize), countStyle: .file))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                switch models.state(m) {
                case .notInstalled:
                    Button("Download") { models.install(m) }.controlSize(.small)
                case .downloading(let p):
                    HStack {
                        ProgressView(value: p).frame(width: 80)
                        Button("Cancel") { models.cancel(m) }.controlSize(.small)
                    }
                case .installing:
                    ProgressView().controlSize(.small)
                case .installed:
                    Button("Remove") { models.remove(m) }.controlSize(.small)
                case .failed(let msg):
                    Button("Try Again") { models.install(m) }.controlSize(.small).help(msg)
                    Text(msg).font(.caption2).foregroundStyle(.red).frame(maxWidth: 180, alignment: .trailing)
                }
            }
        }
    }
}
