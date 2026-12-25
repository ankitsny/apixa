import SwiftUI

/// A look applied automatically to new photos from a camera (e.g. Provia on every A6700 shot).
/// Applied once per photo: removing it from a photo doesn't bring it back. Edits stay editable as usual.
enum DefaultLooks {
    static let anyCamera = "*"
    private static let key = "cameraDefaultLooks"

    /// Camera model (or `anyCamera`) → look id.
    static func load() -> [String: String] { UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:] }
    static func save(_ m: [String: String]) { UserDefaults.standard.set(m, forKey: key) }
}

extension LibraryStore {
    /// Camera models in the open folder, most shots first.
    var cameraModels: [String] {
        var count: [String: Int] = [:]
        for a in assets { if let c = a.info?.camera { count[c, default: 0] += 1 } }
        return count.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
    }

    func defaultLook(for camera: String?) -> LookRecipe? {
        let rules = DefaultLooks.load()
        guard let id = camera.flatMap({ rules[$0] }) ?? rules[DefaultLooks.anyCamera] else { return nil }
        return allLooks.first { $0.id == id }
    }

    /// New photos (analysed, no look yet, never given their default) get their camera's default look.
    func applyDefaultLooks() {
        guard Self.persistSettings, !DefaultLooks.load().isEmpty else { return }
        var changed = false
        for a in assets where a.analyzed && !a.defaultLookDone && a.adjustments.look == nil {
            guard let look = defaultLook(for: a.info?.camera) else { continue }
            a.adjustments.look = look
            a.defaultLookDone = true
            changed = true
        }
        if changed { scheduleSave() }
    }

    /// Settings button: give every photo in the folder without a look its camera's default (one undo step).
    func applyDefaultLooksToAll() -> Int {
        let targets = assets.filter { $0.adjustments.look == nil && defaultLook(for: $0.info?.camera) != nil }
        change(targets, name: "Apply Default Looks") { a in
            a.adjustments.look = defaultLook(for: a.info?.camera)
            a.defaultLookDone = true
        }
        return targets.count
    }
}

/// Settings ▸ Looks: one row per camera seen in this folder, plus "Any camera".
struct DefaultLookSettings: View {
    @Environment(LibraryStore.self) private var store
    @ViewState private var rules = DefaultLooks.load()
    @ViewState private var applied: Int?

    var body: some View {
        let cameras = Array(Set(store.cameraModels + rules.keys.filter { $0 != DefaultLooks.anyCamera })).sorted()
        VStack(alignment: .leading, spacing: 10) {
            Text("Default look for new photos").font(.headline)
            Text("Applied once when a photo is first analysed. Remove it from a photo and it stays removed.")
                .font(.caption).foregroundStyle(.secondary)
            row(DefaultLooks.anyCamera, title: "Any camera")
            ForEach(cameras, id: \.self) { row($0, title: $0) }
            HStack {
                Button("Apply to Photos in This Folder Without a Look") {
                    applied = store.applyDefaultLooksToAll()
                }
                .disabled(rules.isEmpty || store.assets.isEmpty)
                if let applied { Text("Applied to \(applied) photo\(applied == 1 ? "" : "s"). ⌘Z undoes it.").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func row(_ key: String, title: String) -> some View {
        Picker(title, selection: Binding(get: { rules[key] ?? "" }, set: { v in
            if v.isEmpty { rules.removeValue(forKey: key) } else { rules[key] = v }
            DefaultLooks.save(rules)
            applied = nil
        })) {
            Text(key == DefaultLooks.anyCamera ? "None" : "Same as any camera").tag("")
            ForEach(store.lookSections.filter { $0.id != LookSection.favorites }) { sec in
                Section(sec.title) {
                    ForEach(sec.looks) { Text($0.displayName).tag($0.id) }
                }
            }
        }
    }
}

// MARK: - Versions (edit snapshots)

extension LibraryStore {
    func saveSnapshot(_ a: PhotoAsset, name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        change([a], name: "Save Version “\(n)”") { $0.snapshots.append(EditSnapshot(name: n, adjustments: $0.adjustments)) }
    }

    func restoreSnapshot(_ a: PhotoAsset, _ s: EditSnapshot) {
        change([a], name: "Switch to “\(s.name)”") { $0.adjustments = s.adjustments }
    }

    /// Replace a version's edits with the current ones.
    func updateSnapshot(_ a: PhotoAsset, _ s: EditSnapshot) {
        change([a], name: "Update “\(s.name)”") { x in
            if let i = x.snapshots.firstIndex(where: { $0.id == s.id }) { x.snapshots[i].adjustments = x.adjustments; x.snapshots[i].date = Date() }
        }
    }

    func deleteSnapshot(_ a: PhotoAsset, _ s: EditSnapshot) {
        change([a], name: "Delete Version “\(s.name)”") { $0.snapshots.removeAll { $0.id == s.id } }
    }
}

/// Adjust tab: saved versions of this photo's edits, one click to switch.
struct VersionsRow: View {
    @Environment(LibraryStore.self) private var store
    let asset: PhotoAsset
    @ViewState private var naming = false
    @ViewState private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Versions", systemImage: "square.on.square").font(.callout.weight(.semibold))
                Spacer()
                Button { name = suggestedName; naming = true; focused = true } label: { Label("Save Version", systemImage: "plus") }
                    .controlSize(.small)
                    .help("Save these edits as a version you can switch back to")
            }
            if naming {
                HStack {
                    TextField("Name, e.g. Colour or B&W", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .focused($focused)
                        .onChange(of: focused) { _, f in store.isEditingText = f }
                        .onSubmit(save)
                        .onExitCommand { naming = false }
                    Button("Save", action: save).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .controlSize(.small)
            }
            if !asset.snapshots.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(asset.snapshots) { s in
                            let current = s.adjustments == asset.adjustments
                            Button { store.restoreSnapshot(asset, s) } label: {
                                Label(s.name, systemImage: current ? "checkmark" : "circle.dashed").lineLimit(1)
                            }
                            .buttonStyle(.bordered)
                            .tint(current ? .accentColor : nil)
                            .controlSize(.small)
                            .help(current ? "Showing this version" : "Switch to this version (⌘Z goes back)")
                            .contextMenu {
                                Button("Update with Current Edits") { store.updateSnapshot(asset, s) }
                                Button("Delete Version", role: .destructive) { store.deleteSnapshot(asset, s) }
                            }
                        }
                    }
                }
            } else if !naming {
                Text("Save a version to keep these edits while you try another look.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var suggestedName: String {
        if let l = asset.adjustments.look { return l.displayName }
        return asset.snapshots.isEmpty ? "Version 1" : "Version \(asset.snapshots.count + 1)"
    }

    private func save() {
        store.saveSnapshot(asset, name: name)
        naming = false
        focused = false
    }
}
