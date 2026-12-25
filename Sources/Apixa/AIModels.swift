import Foundation
import CoreML
import CryptoKit

/// On-device AI models Apixa can download. Nothing is bundled with the app; each model is fetched on
/// first use from a pinned revision on Hugging Face, every file is checked against its SHA-256, and
/// the packages are compiled once into Application Support. Photos never leave the Mac.
enum AIModel: String, CaseIterable, Identifiable, Sendable {
    case samTiny = "sam21-tiny"
    case samBasePlus = "sam21-baseplus"
    case samLarge = "sam21-large"
    case lama
    case depthSmall = "depth-small"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .samTiny: "Segment Anything 2.1 · Tiny"
        case .samBasePlus: "Segment Anything 2.1 · Base+"
        case .samLarge: "Segment Anything 2.1 · Large"
        case .lama: "LaMa inpainting"
        case .depthSmall: "Depth Anything V2 · Small"
        }
    }

    var purpose: String {
        switch self {
        case .samTiny: "Click-to-select objects. Fastest."
        case .samBasePlus: "Click-to-select objects. Best balance (recommended)."
        case .samLarge: "Click-to-select objects. Cleanest edges, slowest."
        case .lama: "Magic Eraser fill for large objects and busy backgrounds."
        case .depthSmall: "Depth map for Lens Blur and depth-range masks."
        }
    }

    var credit: String {
        switch self {
        case .samTiny, .samBasePlus, .samLarge: "Meta AI · Apache-2.0 · Core ML conversion by Apple"
        case .lama: "Samsung AI · Apache-2.0 · Core ML conversion by john-rocky"
        case .depthSmall: "Depth Anything (HKU / TikTok) · Apache-2.0 · Core ML conversion by Apple"
        }
    }

    static let segmenters: [AIModel] = [.samTiny, .samBasePlus, .samLarge]
    var isSegmenter: Bool { Self.segmenters.contains(self) }

    struct ModelFile: Sendable { let path: String; let size: Int; let sha256: String }

    /// Hugging Face repo, pinned revision, and every file with its size and SHA-256.
    var source: (repo: String, revision: String, files: [ModelFile]) {
        switch self {
        case .samTiny:
            ("apple/coreml-sam2.1-tiny", "39ae0a8a83e5e6cd196e804bf7cccc5f8171f306", [
                ModelFile(path: "SAM2_1TinyImageEncoderFLOAT16.mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 154372, sha256: "6cbc50301ee3ff4a9366083f9647e1f06762759542d8dd0fac394ebc3682cce7"),
                ModelFile(path: "SAM2_1TinyImageEncoderFLOAT16.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 67069504, sha256: "eab96eb8ff35720c79eedc0cac2a4ef32d685f9c994c39736027078528c48a97"),
                ModelFile(path: "SAM2_1TinyImageEncoderFLOAT16.mlpackage/Manifest.json", size: 617, sha256: "dd72aa75e3f2f92d0653696bf4d8350d87690d92b116b34912fe640f2b116e08"),
                ModelFile(path: "SAM2_1TinyMaskDecoderFLOAT16.mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 75167, sha256: "4601f302d4c6936e15de3a22089c2afe1fa009ef703f82147ff829b4be677577"),
                ModelFile(path: "SAM2_1TinyMaskDecoderFLOAT16.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 10222400, sha256: "f5a8635981199fa1199007ed6798c61a326288548b74553b3c2ddb932fcdc8de"),
                ModelFile(path: "SAM2_1TinyMaskDecoderFLOAT16.mlpackage/Manifest.json", size: 617, sha256: "dc6121b61ac560498080d55f9d5fb293cdb305f942a85adb5b71dc8e9d14a8aa"),
                ModelFile(path: "SAM2_1TinyPromptEncoderFLOAT16.mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 20618, sha256: "3a83c167d8bd63e80f86349a78c2ab0527ce97eca1f848a4ce57fe5351241fa3"),
                ModelFile(path: "SAM2_1TinyPromptEncoderFLOAT16.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 2101056, sha256: "af466cf28ef8838f409c2bfd8cc0049b9efbf9db335d60a57dbfc5160af883f2"),
                ModelFile(path: "SAM2_1TinyPromptEncoderFLOAT16.mlpackage/Manifest.json", size: 617, sha256: "0c0f9b80f0445017dac52f81e93aeb50b9c2c9918708c882df4a65671fda2bd4"),
            ])
        case .samBasePlus:
            ("apple/coreml-sam2.1-baseplus", "e35bf3be34b401a1ac31d2bbe41b1d57bdfeba81", [
                ModelFile(path: "SAM2_1BasePlusImageEncoderFLOAT16.mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 298613, sha256: "be81ebd5fd3abee3b6db88723f0210791a12f3d4a408647fd0772b09129167d1"),
                ModelFile(path: "SAM2_1BasePlusImageEncoderFLOAT16.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 152949760, sha256: "809c1b82d3a4400f80c5bf88d2a3f98f2a0b183d1e89ff14c2a64b31f20ffe8d"),
                ModelFile(path: "SAM2_1BasePlusImageEncoderFLOAT16.mlpackage/Manifest.json", size: 617, sha256: "ab6fc6f514242857c10c8952249350c2c50b8f62951a2c7b1a1fd0f6aee65026"),
                ModelFile(path: "SAM2_1BasePlusMaskDecoderFLOAT16.mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 75167, sha256: "b450f1639ec27c8cd01f4c0617c9bf6b0c3f7cc26b556cb1939944d0251168fb"),
                ModelFile(path: "SAM2_1BasePlusMaskDecoderFLOAT16.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 10222400, sha256: "809bf07f9e80fca055faf92b536c3f5f8d244f2258d9e16303206c9ba124f1e5"),
                ModelFile(path: "SAM2_1BasePlusMaskDecoderFLOAT16.mlpackage/Manifest.json", size: 617, sha256: "4f0aaf97658a48a1459d85b4fd15d3bd0ba929c09cb7c145cf09dbce467781da"),
                ModelFile(path: "SAM2_1BasePlusPromptEncoderFLOAT16.mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 20618, sha256: "3a83c167d8bd63e80f86349a78c2ab0527ce97eca1f848a4ce57fe5351241fa3"),
                ModelFile(path: "SAM2_1BasePlusPromptEncoderFLOAT16.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 2101056, sha256: "ca8d97076ef4817ce3804c84398bd7fc1ac8f61008ff07eb4ca39727d394bbb6"),
                ModelFile(path: "SAM2_1BasePlusPromptEncoderFLOAT16.mlpackage/Manifest.json", size: 617, sha256: "c4cf018f9e6c58822047467c9ad57506ba8da50bc4514c979a57f507fb7ebd5c"),
            ])
        case .samLarge:
            ("apple/coreml-sam2.1-large", "e830c0874326be7ada2bdc9dff23b7073f884a83", [
                ModelFile(path: "SAM2_1LargeImageEncoderFLOAT16.mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 528540, sha256: "b382195d0c3e2a93798f39e36085a71e66b1525ebd679d23a1bc8466361028b8"),
                ModelFile(path: "SAM2_1LargeImageEncoderFLOAT16.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 444351360, sha256: "a2908ac87bd862d756a4966c0ea9e710297bbc38b37b8c0243fc33dac5ff51d0"),
                ModelFile(path: "SAM2_1LargeImageEncoderFLOAT16.mlpackage/Manifest.json", size: 617, sha256: "824ba98e9bf70d99139f69383284ca7a84b5666a5a54850b54a617c58fbecc63"),
                ModelFile(path: "SAM2_1LargeMaskDecoderFLOAT16.mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 75167, sha256: "71d343eb9464951bb6e7de6d8099c268b0dd2bdeb78e694e792b2562a5b55bea"),
                ModelFile(path: "SAM2_1LargeMaskDecoderFLOAT16.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 10222400, sha256: "d7ccf6fc95e4fe21dba407f0d97a5859c1abce0c31edf1befb14714cfac58a7f"),
                ModelFile(path: "SAM2_1LargeMaskDecoderFLOAT16.mlpackage/Manifest.json", size: 617, sha256: "9b88413746456ef5e562dadd5676c3f2b391f51867ebd24c69e374033cbe094c"),
                ModelFile(path: "SAM2_1LargePromptEncoderFLOAT16.mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 20618, sha256: "3a83c167d8bd63e80f86349a78c2ab0527ce97eca1f848a4ce57fe5351241fa3"),
                ModelFile(path: "SAM2_1LargePromptEncoderFLOAT16.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 2101056, sha256: "eadc79dd01eaf71001525a84bf835c8925d3a0463d1b34786bb6b734714fb0e7"),
                ModelFile(path: "SAM2_1LargePromptEncoderFLOAT16.mlpackage/Manifest.json", size: 617, sha256: "babfa641ed5d14501a8036258561fe5fbcee90223f6045d92f64ca0d42e2e895"),
            ])
        case .lama:
            ("mlboydaisuke/LaMa-CoreML", "5ed76e3799ab4cad31381750d29880c267477e18", [
                ModelFile(path: "LaMa.mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 1101809, sha256: "06a100ef99e0fd16326a3a8c4a687d13f7b26f544ea906a75338932d8554f953"),
                ModelFile(path: "LaMa.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 215544960, sha256: "d0541f6044a94cd4982bfdac074fc1ccfe11d8f1f590c299d6b5071b501fc184"),
                ModelFile(path: "LaMa.mlpackage/Manifest.json", size: 617, sha256: "c814fff3cedf827c044094545ef80b0280b6cb8dd0e5c0bcf69fd31921191e58"),
            ])
        case .depthSmall:
            ("apple/coreml-depth-anything-v2-small", "cfef6f6f2a70783dedc0bfae40cecbc2052285d3", [
                ModelFile(path: "DepthAnythingV2SmallF16.mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 399433, sha256: "44ac97a3efcfd52113183fb2862ff59cd0368e9ec2e30a90a54980dd11407042"),
                ModelFile(path: "DepthAnythingV2SmallF16.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 49419072, sha256: "fa60d9b6a155734f59029ebb882fd54e549bfaee3539c1a9cbd2cbbab64a0fed"),
                ModelFile(path: "DepthAnythingV2SmallF16.mlpackage/Manifest.json", size: 617, sha256: "2883ae290c48fe916dc5ececac03a7d847fa277165a49ef5652fa1d2b9cb55f7"),
            ])
        }
    }

    var downloadSize: Int { source.files.reduce(0) { $0 + $1.size } }

    /// The .mlpackage folders this model is made of.
    var packages: [String] { Array(Set(source.files.map { String($0.path.split(separator: "/")[0]) })).sorted() }

    /// Package name for one of SAM's three parts.
    func samPackage(_ part: String) -> String {
        let size = switch self { case .samTiny: "Tiny"; case .samLarge: "Large"; default: "BasePlus" }
        return "SAM2_1\(size)\(part)FLOAT16.mlpackage"
    }
}

/// Where models live and loading them (thread-safe, cached).
enum ModelStore {
    static let root: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Apixa/Models", isDirectory: true)
    }()

    static func directory(_ m: AIModel) -> URL { root.appendingPathComponent(m.rawValue, isDirectory: true) }

    static func compiledURL(_ m: AIModel, package: String) -> URL {
        directory(m).appendingPathComponent((package as NSString).deletingPathExtension + ".mlmodelc", isDirectory: true)
    }

    static func isInstalled(_ m: AIModel) -> Bool {
        let fm = FileManager.default
        return m.packages.allSatisfy { fm.fileExists(atPath: compiledURL(m, package: $0).path) }
            && fm.fileExists(atPath: directory(m).appendingPathComponent("installed.json").path)
    }

    /// MLModel prediction is thread-safe; the dictionary is guarded by the lock.
    private final class Loaded: @unchecked Sendable {
        let lock = NSLock()
        var models: [String: MLModel] = [:]
    }
    private static let loaded = Loaded()

    /// The compiled model, loaded once per launch. Nil if it isn't installed or fails to load.
    static func load(_ m: AIModel, package: String) -> MLModel? {
        let key = m.rawValue + "/" + package
        if let hit = loaded.lock.withLock({ loaded.models[key] }) { return hit }
        guard isInstalled(m) else { return nil }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all
        guard let model = try? MLModel(contentsOf: compiledURL(m, package: package), configuration: cfg) else { return nil }
        loaded.lock.withLock { loaded.models[key] = model }
        return model
    }

    static func unload(_ m: AIModel) {
        loaded.lock.withLock { for k in loaded.models.keys where k.hasPrefix(m.rawValue + "/") { loaded.models[k] = nil } }
    }
}

enum InstallState: Equatable, Sendable {
    case notInstalled
    case downloading(Double)
    case installing
    case installed
    case failed(String)
}

/// Downloads, verifies, installs and removes models, and holds the AI choices from Settings.
@MainActor @Observable
final class ModelManager {
    static let shared = ModelManager()

    private(set) var states: [AIModel: InstallState] = [:]
    @ObservationIgnored private var tasks: [AIModel: Task<Void, Never>] = [:]

    /// Model used for new click selections (Settings ▸ AI).
    var segmenter: AIModel {
        didSet { UserDefaults.standard.set(segmenter.rawValue, forKey: "aiSegmenter") }
    }
    /// Default fill for new erases.
    var fillEngine: FillEngine {
        didSet { UserDefaults.standard.set(fillEngine.rawValue, forKey: "aiFillEngine") }
    }

    private init() {
        segmenter = UserDefaults.standard.string(forKey: "aiSegmenter").flatMap(AIModel.init(rawValue:)) ?? .samBasePlus
        fillEngine = UserDefaults.standard.string(forKey: "aiFillEngine").flatMap(FillEngine.init(rawValue:)) ?? .auto
        refresh()
    }

    func refresh() {
        for m in AIModel.allCases where tasks[m] == nil {
            states[m] = ModelStore.isInstalled(m) ? .installed : .notInstalled
        }
    }

    func state(_ m: AIModel) -> InstallState { states[m] ?? .notInstalled }
    func isInstalled(_ m: AIModel) -> Bool { state(m) == .installed }
    func isBusy(_ m: AIModel) -> Bool { tasks[m] != nil }

    /// The segmenter to use now: the chosen one if installed, else any installed one.
    var activeSegmenter: AIModel? {
        isInstalled(segmenter) ? segmenter : AIModel.segmenters.first(where: isInstalled)
    }

    /// Click-to-select engine: Apple's built-in segmentation (default) or a Segment Anything model.
    var useAppleObjects: Bool = UserDefaults.standard.object(forKey: "aiAppleObjects") as? Bool ?? true {
        didSet { UserDefaults.standard.set(useAppleObjects, forKey: "aiAppleObjects") }
    }

    /// `ObjectPrompt.model` for a new selection.
    var objectModelID: String {
        if !useAppleObjects, let m = activeSegmenter { return m.rawValue }
        return AIMasks.apple
    }

    func install(_ m: AIModel) {
        guard tasks[m] == nil, !isInstalled(m) else { return }
        states[m] = .downloading(0)
        tasks[m] = Task {
            do {
                try await Installer.install(m) { p in
                    Task { @MainActor in if case .downloading = self.states[m] { self.states[m] = .downloading(p) } }
                } compiling: {
                    Task { @MainActor in self.states[m] = .installing }
                }
                self.states[m] = .installed
            } catch is CancellationError {
                self.states[m] = .notInstalled
            } catch {
                self.states[m] = .failed(error.localizedDescription)
            }
            self.tasks[m] = nil
        }
    }

    func cancel(_ m: AIModel) { tasks[m]?.cancel() }

    /// Moves the model's folder to the Trash (recoverable).
    func remove(_ m: AIModel) {
        guard tasks[m] == nil else { return }
        ModelStore.unload(m)
        let dir = ModelStore.directory(m)
        if FileManager.default.fileExists(atPath: dir.path) {
            do { try FileManager.default.trashItem(at: dir, resultingItemURL: nil) }
            catch { states[m] = .failed("Couldn't move it to the Trash: \(error.localizedDescription)"); return }
        }
        states[m] = .notInstalled
    }
}

/// The download → verify → compile → install steps (off the main actor).
enum Installer {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    static func install(_ m: AIModel, progress: @escaping @Sendable (Double) -> Void,
                        compiling: @escaping @Sendable () -> Void) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: ModelStore.root, withIntermediateDirectories: true)
        let src = m.source
        let total = Double(max(1, m.downloadSize))
        // Downloads go to a fresh folder in Caches; only verified, compiled models reach Models/.
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Apixa/Downloads", isDirectory: true)
        let staging = caches.appendingPathComponent("\(m.rawValue)-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }   // app-owned temporary download, never user files
        var done = 0.0
        for f in src.files {
            try Task.checkCancellation()
            let url = URL(string: "https://huggingface.co/\(src.repo)/resolve/\(src.revision)/\(f.path)")!
            let dest = staging.appendingPathComponent(f.path)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let base = done
            try await download(url, to: dest, expect: f) { n in progress(min(0.99, (base + Double(n)) / total)) }
            done += Double(f.size)
        }
        compiling()
        let out = caches.appendingPathComponent("\(m.rawValue)-compiled-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: out) }
        for pkg in m.packages {
            try Task.checkCancellation()
            let compiled = try await MLModel.compileModel(at: staging.appendingPathComponent(pkg))
            let target = out.appendingPathComponent((pkg as NSString).deletingPathExtension + ".mlmodelc")
            try fm.moveItem(at: compiled, to: target)
        }
        let info = ["model": m.rawValue, "repo": src.repo, "revision": src.revision,
                    "installed": ISO8601DateFormatter().string(from: Date())]
        try JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys])
            .write(to: out.appendingPathComponent("installed.json"))
        let dir = ModelStore.directory(m)
        if fm.fileExists(atPath: dir.path) { try fm.trashItem(at: dir, resultingItemURL: nil) }
        try fm.moveItem(at: out, to: dir)
    }

    /// Streams one file to disk, hashing as it goes; throws unless size and SHA-256 match.
    private static func download(_ url: URL, to dest: URL, expect: AIModel.ModelFile,
                                 progress: @Sendable (Int) -> Void) async throws {
        var req = URLRequest(url: url)
        req.timeoutInterval = 60
        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw Failure("Download failed (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)) for \(url.lastPathComponent).")
        }
        FileManager.default.createFile(atPath: dest.path, contents: nil)
        let handle = try FileHandle(forWritingTo: dest)
        defer { try? handle.close() }
        var hasher = SHA256()
        var buffer = [UInt8]()
        buffer.reserveCapacity(1 << 20)
        var count = 0
        for try await b in bytes {
            buffer.append(b)
            if buffer.count == 1 << 20 {
                try Task.checkCancellation()
                hasher.update(data: buffer)
                try handle.write(contentsOf: buffer)
                count += buffer.count
                buffer.removeAll(keepingCapacity: true)
                progress(count)
            }
        }
        if !buffer.isEmpty {
            hasher.update(data: buffer)
            try handle.write(contentsOf: buffer)
            count += buffer.count
        }
        progress(count)
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard count == expect.size, hex == expect.sha256 else {
            throw Failure("\(url.lastPathComponent) didn't match its checksum; nothing was installed.")
        }
    }
}
