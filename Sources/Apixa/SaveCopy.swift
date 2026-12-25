import SwiftUI
import AppKit
import Photos

enum SaveScope: String, CaseIterable, Identifiable {
    case photo = "This photo"
    case groups = "Selected groups"
    case keptInGroups = "Kept shots in selected groups"
    case allKept = "All kept shots"
    var id: String { rawValue }
}

enum SaveSize: Int, CaseIterable, Identifiable {
    case full = 0, px4096 = 4096, web = 2048, instagram = -1, px1024 = 1024
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .full: "Full size"
        case .web: "2048 px (web, WhatsApp HD)"
        case .instagram: "Instagram (1080 wide, up to 1350 tall)"
        default: "\(rawValue) px"
        }
    }

    /// Long side in pixels for a photo of this aspect (width / height), or nil for full size.
    func maxPixel(aspect: Double) -> Int? {
        switch self {
        case .full: return nil
        // Instagram shows 1080 px wide; portraits up to 4:5 (1350 tall).
        case .instagram: return aspect >= 1 ? 1080 : Int(min(1350, 1080 / max(0.1, aspect)).rounded())
        default: return rawValue
        }
    }
}

enum SaveDestination: String, CaseIterable, Identifiable {
    case nextToOriginals, exports, choose
    var id: String { rawValue }
}

enum AfterSave: String, CaseIterable, Identifiable {
    case reveal = "Show in Finder"
    case photos = "Add to Photos (album named after the folder)"
    case share = "Share (AirDrop, Messages, Mail…)"
    case nothing = "Nothing"
    var id: String { rawValue }
}

extension LibraryStore {
    func shots(in scope: SaveScope) -> [PhotoAsset] {
        switch scope {
        case .photo: return selectedAsset.map { [$0] } ?? []
        case .groups: return selectedGroupAssets
        case .keptInGroups: return selectedGroupAssets.filter { $0.decision == .keep }
        case .allKept: return assets.filter { $0.decision == .keep }
        }
    }

    /// `~/Pictures/Apixa Exports/<folder name>`.
    var exportsFolder: URL {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
        return pictures.appendingPathComponent("Apixa Exports", isDirectory: true)
            .appendingPathComponent(folder?.lastPathComponent ?? "Photos", isDirectory: true)
    }

    /// Writes new files only. `destination` nil = next to each original.
    func saveCopies(_ targets: [PhotoAsset], options: Develop.SaveOptions, size: SaveSize = .full, preferRaw: Bool,
                    destination: URL?, then after: AfterSave = .reveal) {
        let jobs = targets.map { a in
            let aspect = a.thumbnail.map { $0.size.width / max(1, $0.size.height) } ?? 1.5
            return (raw: a.rawURL, jpeg: a.jpegURL, useRaw: a.isRawOnly || (a.isPair && preferRaw),
                    adj: a.adjustments, loc: a.location, rating: a.userRating, base: a.baseName, folder: destination ?? a.folder,
                    maxPixel: size.maxPixel(aspect: aspect))
        }
        if let destination { try? FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true) }
        let album = folder?.lastPathComponent ?? "Apixa"
        statusMessage = "Saving \(jobs.count) cop\(jobs.count == 1 ? "y" : "ies")…"
        Task {
            var done = 0, failed = 0
            var written: [URL] = []
            for j in jobs {
                let dest = Self.uniqueURL(folder: j.folder, base: j.base + "-apixa", ext: options.format.ext)
                var o = options
                o.maxPixel = j.maxPixel
                do {
                    try await Develop.saveCopy(raw: j.raw, jpeg: j.jpeg, useRaw: j.useRaw, adjustments: j.adj,
                                               location: j.loc, rating: j.rating, options: o, to: dest)
                    done += 1
                    written.append(dest)
                } catch {
                    failed += 1
                }
                statusMessage = "Saving copies… \(done + failed)/\(jobs.count)"
            }
            let summary = "Saved \(done) cop\(done == 1 ? "y" : "ies")" + (failed > 0 ? " — \(failed) failed" : "")
            statusMessage = summary
            guard !written.isEmpty else { return }
            switch after {
            case .reveal:
                NSWorkspace.shared.activateFileViewerSelecting(written)
            case .photos:
                statusMessage = summary + " · adding to Photos…"
                do {
                    let n = try await PhotosExport.add(written, album: album)
                    statusMessage = summary + " · added \(n) to the Photos album “\(album)”"
                } catch {
                    statusMessage = summary + " · not added to Photos: \(error.localizedDescription)"
                    NSWorkspace.shared.activateFileViewerSelecting(written)
                }
            case .share:
                ShareSheet.show(written)
            case .nothing:
                break
            }
        }
    }

    /// `name.ext`, or `name-2.ext`, `name-3.ext`… — never an existing file.
    nonisolated static func uniqueURL(folder: URL, base: String, ext: String) -> URL {
        var url = folder.appendingPathComponent(base).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base)-\(n)").appendingPathExtension(ext)
            n += 1
        }
        return url
    }
}

/// Adds exported files to the Photos library, in an album (created if needed). The files are copied in.
enum PhotosExport {
    struct Denied: LocalizedError {
        var errorDescription: String? { "Apixa isn't allowed to add photos. Allow it in System Settings ▸ Privacy & Security ▸ Photos." }
    }

    static func add(_ files: [URL], album: String) async throws -> Int {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { throw Denied() }
        let opts = PHFetchOptions()
        opts.predicate = NSPredicate(format: "localizedTitle == %@", album)
        let existingID = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: opts).firstObject?.localIdentifier
        try await PHPhotoLibrary.shared().performChanges {
            let req: PHAssetCollectionChangeRequest?
            if let existingID, let c = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [existingID], options: nil).firstObject {
                req = PHAssetCollectionChangeRequest(for: c)
            } else {
                req = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: album)
            }
            let placeholders = files.compactMap { PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: $0)?.placeholderForCreatedAsset }
            req?.addAssets(placeholders as NSArray)
        }
        return files.count
    }
}

/// The system share menu (AirDrop, Messages, Mail…) for files, shown from the main window.
@MainActor
enum ShareSheet {
    static func show(_ files: [URL]) {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow, let view = window.contentView else { return }
        let picker = NSSharingServicePicker(items: files)
        let r = NSRect(x: view.bounds.midX - 1, y: view.bounds.maxY - 60, width: 2, height: 2)
        picker.show(relativeTo: r, of: view, preferredEdge: .minY)
    }
}

struct SaveCopySheet: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @ViewState private var scope: SaveScope = .photo
    @AppStorage("export.format") private var formatRaw = Develop.Format.jpeg.rawValue
    @AppStorage("export.quality") private var quality = 0.92
    @AppStorage("export.size") private var sizeRaw = SaveSize.full.rawValue
    @AppStorage("export.hdr") private var hdr = true
    @AppStorage("export.location") private var includeLocation = true
    @AppStorage("export.destination") private var destinationRaw = SaveDestination.nextToOriginals.rawValue
    @AppStorage("export.then") private var thenRaw = AfterSave.reveal.rawValue
    @ViewState private var preferRaw = true

    private var format: Binding<Develop.Format> {
        Binding(get: { Develop.Format(rawValue: formatRaw) ?? .jpeg }, set: { formatRaw = $0.rawValue })
    }
    private var size: Binding<SaveSize> {
        Binding(get: { SaveSize(rawValue: sizeRaw) ?? .full }, set: { sizeRaw = $0.rawValue })
    }
    private var destination: Binding<SaveDestination> {
        Binding(get: { SaveDestination(rawValue: destinationRaw) ?? .nextToOriginals }, set: { destinationRaw = $0.rawValue })
    }
    private var then: Binding<AfterSave> {
        Binding(get: { AfterSave(rawValue: thenRaw) ?? .reveal }, set: { thenRaw = $0.rawValue })
    }

    var body: some View {
        let targets = store.shots(in: scope)
        let f = format.wrappedValue
        VStack(alignment: .leading, spacing: 0) {
            Text("Save a Copy").font(.title2.bold()).padding([.horizontal, .top], 20)
            Text("Writes new files with your edits, look, location and rating. Your originals are left as they are.")
                .font(.callout).foregroundStyle(.secondary)
                .padding(.horizontal, 20).padding(.top, 4)
            Form {
                Section {
                    Picker("Shots", selection: $scope) {
                        ForEach(SaveScope.allCases) { s in Text("\(s.rawValue) (\(store.shots(in: s).count))").tag(s) }
                    }
                    Toggle("Use RAW when a RAW file is available", isOn: $preferRaw)
                }
                Section {
                    Picker("Format", selection: format) {
                        ForEach(Develop.Format.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if f != .tiff {
                        LabeledContent("Quality") {
                            HStack {
                                Slider(value: $quality, in: 0.5...1)
                                Text("\(Int(quality * 100))").monospacedDigit().frame(width: 30)
                            }
                        }
                    }
                    Picker("Size", selection: size) {
                        ForEach(SaveSize.allCases) { Text($0.label).tag($0) }
                    }
                    if f != .tiff {
                        Toggle(isOn: $hdr) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("HDR")
                                Text("Highlights glow on HDR screens (iPhone, Mac, Instagram, browsers); a normal photo everywhere else.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Toggle("Include location", isOn: $includeLocation)
                }
                Section {
                    Picker("Save to", selection: destination) {
                        Text("Next to the originals (name-apixa.\(f.ext))").tag(SaveDestination.nextToOriginals)
                        Text("Pictures ▸ Apixa Exports ▸ \(store.folder?.lastPathComponent ?? "folder")").tag(SaveDestination.exports)
                        Text("A folder I choose…").tag(SaveDestination.choose)
                    }
                    Picker("Then", selection: then) {
                        ForEach(AfterSave.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save \(targets.count) Cop\(targets.count == 1 ? "y" : "ies")") { save(targets) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(targets.isEmpty)
            }
            .padding(20)
        }
        .frame(width: 560)
        .onAppear {
            preferRaw = store.previewRaw || store.selectedAsset?.isRawOnly == true
            if store.selectedStackIDs.count > 1 { scope = .groups }
        }
    }

    private func save(_ targets: [PhotoAsset]) {
        var dest: URL?
        switch destination.wrappedValue {
        case .nextToOriginals: dest = nil
        case .exports: dest = store.exportsFolder
        case .choose:
            let p = NSOpenPanel()
            p.canChooseDirectories = true
            p.canChooseFiles = false
            p.canCreateDirectories = true
            p.prompt = "Save Here"
            p.message = "Choose where to save \(targets.count) cop\(targets.count == 1 ? "y" : "ies")"
            p.directoryURL = store.folder
            guard p.runModal() == .OK, let u = p.url else { return }
            dest = u
        }
        var opts = Develop.SaveOptions(format: format.wrappedValue, quality: quality, maxPixel: nil, includeLocation: includeLocation)
        opts.hdr = hdr && format.wrappedValue != .tiff
        store.saveCopies(targets, options: opts, size: size.wrappedValue, preferRaw: preferRaw, destination: dest, then: then.wrappedValue)
        dismiss()
    }
}
