import Foundation
import CoreGraphics
import CoreImage
import CoreML
import CoreVideo
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import Vision

/// The picture the models look at: the same file and decoder the render uses, oriented the same
/// way, longest side `AISource.side`. Positions are normalized, so this size never shows up in edits.
enum AISource {
    static let side = 1536
    nonisolated(unsafe) private static let cache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>(); c.countLimit = 6; return c
    }()

    static func image(_ src: MaskSource, side: Int = side) -> CGImage? {
        let key = "\(src.url.path)|\(src.raw)|\(side)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        var img: CGImage?
        if src.raw {
            img = RAWDecoder.renderSync(src.url, maxPixel: side, draft: true,
                                        colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        } else if let s = CGImageSourceCreateWithURL(src.url as CFURL, nil) {
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceThumbnailMaxPixelSize: side]
            img = CGImageSourceCreateThumbnailAtIndex(s, 0, opts as CFDictionary)
        }
        if let img { cache.setObject(img, forKey: key) }
        return img
    }

    /// Changes whenever the file does, so cached masks are never stale.
    static func stamp(_ url: URL) -> String {
        let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return "\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)-\(v?.fileSize ?? 0)"
    }
}

/// A single-channel float image, row 0 at the top.
struct Plane {
    var w: Int, h: Int
    var px: [Float]

    init(w: Int, h: Int, fill: Float = 0) { self.w = w; self.h = h; px = [Float](repeating: fill, count: w * h) }
    init(w: Int, h: Int, px: [Float]) { self.w = w; self.h = h; self.px = px }

    /// Luma (0…1) of an image drawn at `w`×`h`.
    init?(luma cg: CGImage, w: Int, h: Int) {
        var bytes = [UInt8](repeating: 0, count: w * h)
        let ok = bytes.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        self.init(w: w, h: h, px: bytes.map { Float($0) / 255 })
    }

    /// Reads a grey bitmap (row 0 = top), values taken as-is.
    init?(gray cg: CGImage) {
        let w = cg.width, h = cg.height
        var bytes = [UInt8](repeating: 0, count: w * h)
        let ok = bytes.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        self.init(w: w, h: h, px: bytes.map { Float($0) / 255 })
    }

    /// Bilinear sample at continuous pixel coordinates.
    func sample(_ x: Double, _ y: Double) -> Float {
        let fx = min(Double(w - 1), max(0, x)), fy = min(Double(h - 1), max(0, y))
        let x0 = Int(fx), y0 = Int(fy), x1 = min(w - 1, x0 + 1), y1 = min(h - 1, y0 + 1)
        let tx = Float(fx - Double(x0)), ty = Float(fy - Double(y0))
        let a = px[y0 * w + x0] * (1 - tx) + px[y0 * w + x1] * tx
        let b = px[y1 * w + x0] * (1 - tx) + px[y1 * w + x1] * tx
        return a * (1 - ty) + b * ty
    }

    func resized(w nw: Int, h nh: Int) -> Plane {
        var out = Plane(w: nw, h: nh)
        let sx = Double(w) / Double(nw), sy = Double(h) / Double(nh)
        for y in 0..<nh {
            for x in 0..<nw { out.px[y * nw + x] = sample((Double(x) + 0.5) * sx - 0.5, (Double(y) + 0.5) * sy - 0.5) }
        }
        return out
    }

    var cgImage: CGImage? {
        let bytes = px.map { UInt8(min(255, max(0, ($0 * 255).rounded()))) }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Mean over a (2r+1)² window (clipped at the borders), O(1) per pixel.
    func box(_ r: Int) -> Plane {
        var tmp = [Float](repeating: 0, count: w * h)
        var out = [Float](repeating: 0, count: w * h)
        let W = w, H = h
        px.withUnsafeBufferPointer { s in
            tmp.withUnsafeMutableBufferPointer { t in
                for y in 0..<H {
                    let row = y * W
                    var sum: Float = 0
                    for x in 0...min(r, W - 1) { sum += s[row + x] }
                    for x in 0..<W {
                        let lo = x - r, hi = x + r
                        t[row + x] = sum / Float(min(hi, W - 1) - max(lo, 0) + 1)
                        if hi + 1 < W { sum += s[row + hi + 1] }
                        if lo >= 0 { sum -= s[row + lo] }
                    }
                }
            }
        }
        tmp.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { o in
                for x in 0..<W {
                    var sum: Float = 0
                    for y in 0...min(r, H - 1) { sum += s[y * W + x] }
                    for y in 0..<H {
                        let lo = y - r, hi = y + r
                        o[y * W + x] = sum / Float(min(hi, H - 1) - max(lo, 0) + 1)
                        if hi + 1 < H { sum += s[(hi + 1) * W + x] }
                        if lo >= 0 { sum -= s[lo * W + x] }
                    }
                }
            }
        }
        return Plane(w: w, h: h, px: out)
    }

    /// Guided filter (He et al.): snaps a soft mask's edges to the photo's edges (hair, fur, leaves).
    func guided(by I: Plane, r: Int, eps: Float) -> Plane {
        precondition(I.w == w && I.h == h)
        let n = w * h
        let meanI = I.box(r), meanP = box(r)
        var ii = [Float](repeating: 0, count: n), ip = [Float](repeating: 0, count: n)
        for i in 0..<n { ii[i] = I.px[i] * I.px[i]; ip[i] = I.px[i] * px[i] }
        let corrI = Plane(w: w, h: h, px: ii).box(r), corrIP = Plane(w: w, h: h, px: ip).box(r)
        var a = [Float](repeating: 0, count: n), b = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let varI = corrI.px[i] - meanI.px[i] * meanI.px[i]
            let cov = corrIP.px[i] - meanI.px[i] * meanP.px[i]
            a[i] = cov / (varI + eps)
            b[i] = meanP.px[i] - a[i] * meanI.px[i]
        }
        let ma = Plane(w: w, h: h, px: a).box(r), mb = Plane(w: w, h: h, px: b).box(r)
        var q = [Float](repeating: 0, count: n)
        for i in 0..<n { q[i] = min(1, max(0, ma.px[i] * I.px[i] + mb.px[i])) }
        return Plane(w: w, h: h, px: q)
    }
}

/// Runs the segmentation and depth models and caches what they make (memory + ~/Library/Caches).
enum AIMasks {
    nonisolated(unsafe) private static let memory: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>(); c.countLimit = 48; return c
    }()
    /// Models are big; two at a time is plenty and keeps Vision/Core ML from contending.
    private static let gate = DispatchSemaphore(value: 2)
    private static let locks = NamedLocks()

    static let cacheDir: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Apixa/AI", isDirectory: true)

    private static func key(_ what: String, _ src: MaskSource) -> String {
        let raw = "v8|\(src.url.path)|\(src.raw)|\(AISource.stamp(src.url))|\(what)"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func shapeKey(_ s: MaskShape) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        var s = s
        // The model a click selection was made with is part of what it is, but if that model was
        // removed the installed one stands in, and that's a different mask.
        if case .object(var p) = s { p.model = resolvedSegmenter(p.model)?.rawValue ?? p.model; s = .object(p) }
        return (try? enc.encode(s)).map { String(decoding: $0, as: UTF8.self) } ?? "\(s)"
    }

    /// The AI mask for a subject / person / object part, soft grey at `AISource.side`.
    static func mask(_ shape: MaskShape, _ src: MaskSource, allowCompute: Bool) -> CGImage? {
        cached(key(shapeKey(shape), src), allowCompute: allowCompute) { compute(shape, src) }
    }

    /// Relative depth (1 = near … 0 = far), edge-aligned to the photo.
    static func depth(_ src: MaskSource, allowCompute: Bool) -> CGImage? {
        guard ModelStore.isInstalled(.depthSmall) else { return nil }
        return cached(key("depth|\(AIModel.depthSmall.rawValue)", src), allowCompute: allowCompute) { computeDepth(src) }
    }

    private static func cached(_ k: String, allowCompute: Bool, _ make: () -> Plane?) -> CGImage? {
        if let hit = memory.object(forKey: k as NSString) { return hit }
        let file = cacheDir.appendingPathComponent(k + ".png")
        if let s = CGImageSourceCreateWithURL(file as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(s, 0, nil) {
            memory.setObject(img, forKey: k as NSString)
            return img
        }
        guard allowCompute else { return nil }
        let lock = locks.lock(k)
        lock.lock(); defer { lock.unlock() }
        if let hit = memory.object(forKey: k as NSString) { return hit }   // made while we waited
        gate.wait(); defer { gate.signal() }
        guard let plane = make(), let img = plane.cgImage else { return nil }
        memory.setObject(img, forKey: k as NSString)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        if let d = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(d, img, nil)
            CGImageDestinationFinalize(d)
        }
        return img
    }

    // MARK: Compute

    private static func compute(_ shape: MaskShape, _ src: MaskSource) -> Plane? {
        // Apple's iterative segmentation at high resolution: hair-accurate edges, no download from us.
        switch shape {
        case .subject(let p): if let m = AppleMatte.objects(src, people: false, at: p) { return m }
        case .person(let p): if let m = AppleMatte.objects(src, people: true, at: p) { return m }
        case .object(let prompt) where prompt.model == AIMasks.apple || resolvedSegmenter(prompt.model) == nil:
            return AppleMatte.points(src, prompt)
        default: break
        }
        // Fallback (Apple's segmentation assets unavailable) and Segment Anything.
        guard let img = AISource.image(src) else { return nil }
        let soft: Plane?
        switch shape {
        case .subject(let p): soft = vision(img, people: false, at: p)
        case .person(let p): soft = vision(img, people: true, at: p)
        case .object(let prompt): soft = SAM.mask(prompt, image: img, key: src)
        default: return nil
        }
        guard let soft, let guide = Plane(luma: img, w: soft.w, h: soft.h) else { return nil }
        let r = max(2, Int(Double(max(soft.w, soft.h)) / 256))
        return soft.guided(by: guide, r: r, eps: 2e-4)
    }

    /// `ObjectPrompt.model` value for Apple's built-in click-to-select.
    static let apple = "apple"

    /// Apple Vision foreground / person instances: all of them, or the one under `at`.
    static func vision(_ img: CGImage, people: Bool, at p: NPoint?) -> Plane? {
        let handler = VNImageRequestHandler(cgImage: img)
        let obs: VNInstanceMaskObservation?
        if people {
            let r = VNGeneratePersonInstanceMaskRequest()
            try? handler.perform([r])
            obs = r.results?.first
        } else {
            let r = VNGenerateForegroundInstanceMaskRequest()
            try? handler.perform([r])
            obs = r.results?.first
        }
        guard let obs else { return Plane(w: img.width, h: img.height) }   // nothing found = empty mask
        var instances = obs.allInstances
        if let p {
            guard let label = instanceLabel(obs.instanceMask, at: p) else { return Plane(w: img.width, h: img.height) }
            instances = IndexSet(integer: label)
        }
        guard !instances.isEmpty, let buf = try? obs.generateScaledMaskForImage(forInstances: instances, from: handler) else {
            return Plane(w: img.width, h: img.height)
        }
        return plane(buf)
    }

    /// The instance label at a point, or the nearest one within a small radius.
    static func instanceLabel(_ buf: CVPixelBuffer, at p: NPoint) -> Int? {
        CVPixelBufferLockBaseAddress(buf, .readOnly); defer { CVPixelBufferUnlockBaseAddress(buf, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buf) else { return nil }
        let w = CVPixelBufferGetWidth(buf), h = CVPixelBufferGetHeight(buf), row = CVPixelBufferGetBytesPerRow(buf)
        let cx = Int(p.x * Double(w)), cy = Int(p.y * Double(h))
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        let radius = max(2, max(w, h) / 40)
        var best: (Int, Int)?
        for dy in -radius...radius {
            for dx in -radius...radius {
                let x = cx + dx, y = cy + dy
                guard x >= 0, y >= 0, x < w, y < h else { continue }
                let v = Int(ptr[y * row + x])
                guard v > 0 else { continue }
                let d = dx * dx + dy * dy
                if best == nil || d < best!.1 { best = (v, d) }
            }
        }
        return best?.0
    }

    /// Instances Vision finds, for the people menu and the eraser's suggestions.
    struct Found: Sendable, Hashable {
        let point: NPoint      // a point inside it
        let area: Double       // fraction of the frame
        let box: CGRect        // normalized, top-left origin
    }

    /// `gated: false` when the caller already holds the compute gate.
    static func instances(_ src: MaskSource, people: Bool, gated: Bool = true) -> [Found] {
        guard let img = AISource.image(src) else { return [] }
        if gated { gate.wait() }
        defer { if gated { gate.signal() } }
        guard let obs = observe(img, people: people) else { return [] }
        return found(obs).map(\.found).sorted { $0.area > $1.area }
    }

    /// The instance under a point (or the nearest one), on the AI-size image.
    static func instance(at p: NPoint, _ img: CGImage, people: Bool) -> Found? {
        guard let obs = observe(img, people: people), let label = instanceLabel(obs.instanceMask, at: p) else { return nil }
        return found(obs).first { $0.label == label }?.found
    }

    private static func observe(_ img: CGImage, people: Bool) -> VNInstanceMaskObservation? {
        let handler = VNImageRequestHandler(cgImage: img)
        if people {
            let r = VNGeneratePersonInstanceMaskRequest(); try? handler.perform([r]); return r.results?.first
        }
        let r = VNGenerateForegroundInstanceMaskRequest(); try? handler.perform([r]); return r.results?.first
    }

    private static func found(_ obs: VNInstanceMaskObservation) -> [(label: Int, found: Found)] {
        let buf = obs.instanceMask
        CVPixelBufferLockBaseAddress(buf, .readOnly); defer { CVPixelBufferUnlockBaseAddress(buf, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buf) else { return [] }
        let w = CVPixelBufferGetWidth(buf), h = CVPixelBufferGetHeight(buf), row = CVPixelBufferGetBytesPerRow(buf)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var stats: [Int: (n: Int, sx: Double, sy: Double, minX: Int, minY: Int, maxX: Int, maxY: Int)] = [:]
        for y in 0..<h {
            for x in 0..<w {
                let v = Int(ptr[y * row + x]); guard v > 0 else { continue }
                var s = stats[v] ?? (0, 0, 0, x, y, x, y)
                s.n += 1; s.sx += Double(x); s.sy += Double(y)
                s.minX = min(s.minX, x); s.minY = min(s.minY, y); s.maxX = max(s.maxX, x); s.maxY = max(s.maxY, y)
                stats[v] = s
            }
        }
        var out: [(label: Int, found: Found)] = []
        for (label, s) in stats.sorted(by: { $0.key < $1.key }) where obs.allInstances.contains(label) {
            // The pixel of this instance nearest its centroid (a centroid can fall outside a C-shape).
            let mx = s.sx / Double(s.n), my = s.sy / Double(s.n)
            var best = (x: s.minX, y: s.minY, d: Double.infinity)
            for y in s.minY...s.maxY {
                for x in s.minX...s.maxX where Int(ptr[y * row + x]) == label {
                    let d = (Double(x) - mx) * (Double(x) - mx) + (Double(y) - my) * (Double(y) - my)
                    if d < best.d { best = (x, y, d) }
                }
            }
            out.append((label, Found(point: NPoint((Double(best.x) + 0.5) / Double(w), (Double(best.y) + 0.5) / Double(h)),
                                     area: Double(s.n) / Double(w * h),
                                     box: CGRect(x: Double(s.minX) / Double(w), y: Double(s.minY) / Double(h),
                                                 width: Double(s.maxX - s.minX + 1) / Double(w), height: Double(s.maxY - s.minY + 1) / Double(h)))))
        }
        return out
    }

    // MARK: Depth

    private static func computeDepth(_ src: MaskSource) -> Plane? {
        guard let img = AISource.image(src),
              let model = ModelStore.load(.depthSmall, package: "DepthAnythingV2SmallF16.mlpackage"),
              let input = pixelBuffer(img, w: 518, h: 392),
              let out = try? model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: input)])),
              let buf = out.featureValue(for: "depth")?.imageBufferValue,
              var d = plane(buf) else { return nil }
        // Relative inverse depth → 0…1 between the 1st and 99th percentiles (1 = near).
        let sorted = d.px.sorted()
        let lo = sorted[sorted.count / 100], hi = sorted[sorted.count * 99 / 100]
        let span = max(1e-6, hi - lo)
        for i in d.px.indices { d.px[i] = min(1, max(0, (d.px[i] - lo) / span)) }
        let W = img.width, H = img.height
        let up = d.resized(w: W, h: H)
        guard let guide = Plane(luma: img, w: W, h: H) else { return up }
        return up.guided(by: guide, r: max(4, W / 160), eps: 1e-3)
    }

    // MARK: Buffers

    /// The image stretched into a BGRA buffer of exactly `w`×`h`.
    static func pixelBuffer(_ img: CGImage, w: Int, h: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        guard let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, []); defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return pb
    }

    /// A one-channel buffer (8-bit, half or float) as a plane.
    static func plane(_ buf: CVPixelBuffer) -> Plane? {
        CVPixelBufferLockBaseAddress(buf, .readOnly); defer { CVPixelBufferUnlockBaseAddress(buf, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buf) else { return nil }
        let w = CVPixelBufferGetWidth(buf), h = CVPixelBufferGetHeight(buf), row = CVPixelBufferGetBytesPerRow(buf)
        var p = Plane(w: w, h: h)
        switch CVPixelBufferGetPixelFormatType(buf) {
        case kCVPixelFormatType_OneComponent32Float:
            for y in 0..<h {
                let r = (base + y * row).assumingMemoryBound(to: Float.self)
                for x in 0..<w { p.px[y * w + x] = r[x] }
            }
        case kCVPixelFormatType_OneComponent16Half:
            for y in 0..<h {
                let r = (base + y * row).assumingMemoryBound(to: Float16.self)
                for x in 0..<w { p.px[y * w + x] = Float(r[x]) }
            }
        case kCVPixelFormatType_OneComponent8:
            for y in 0..<h {
                let r = (base + y * row).assumingMemoryBound(to: UInt8.self)
                for x in 0..<w { p.px[y * w + x] = Float(r[x]) / 255 }
            }
        default: return nil
        }
        return p
    }

    static func resolvedSegmenter(_ preferred: String) -> AIModel? {
        if let m = AIModel(rawValue: preferred), ModelStore.isInstalled(m) { return m }
        return AIModel.segmenters.first(where: ModelStore.isInstalled)
    }
}

/// Segment Anything 2.1 (image encoder → prompt encoder → mask decoder), via Apple's Core ML builds.
enum SAM {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var embedding: (key: String, value: MLFeatureProvider)?

    static let maxPoints = 14

    static func mask(_ prompt: ObjectPrompt, image: CGImage, key src: MaskSource) -> Plane? {
        guard !prompt.points.isEmpty, let model = AIMasks.resolvedSegmenter(prompt.model),
              let enc = ModelStore.load(model, package: model.samPackage("ImageEncoder")),
              let pe = ModelStore.load(model, package: model.samPackage("PromptEncoder")),
              let dec = ModelStore.load(model, package: model.samPackage("MaskDecoder")) else { return nil }
        let k = "\(src.url.path)|\(src.raw)|\(model.rawValue)|\(AISource.stamp(src.url))"
        lock.lock()
        var emb = embedding?.key == k ? embedding?.value : nil
        lock.unlock()
        if emb == nil {
            guard let pb = AIMasks.pixelBuffer(image, w: 1024, h: 1024),
                  let e = try? enc.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: pb)]))
            else { return nil }
            emb = e
            lock.lock(); embedding = (k, e); lock.unlock()
        }
        guard let emb else { return nil }
        let pts = Array(prompt.points.prefix(maxPoints))
        guard let points = try? MLMultiArray(shape: [1, NSNumber(value: pts.count), 2], dataType: .float32),
              let labels = try? MLMultiArray(shape: [1, NSNumber(value: pts.count)], dataType: .float32) else { return nil }
        for (i, p) in pts.enumerated() {
            points[[0, i, 0] as [NSNumber]] = NSNumber(value: p.x * 1024)
            points[[0, i, 1] as [NSNumber]] = NSNumber(value: p.y * 1024)
            labels[[0, i] as [NSNumber]] = NSNumber(value: i < prompt.positive.count && !prompt.positive[i] ? 0 : 1)
        }
        guard let po = try? pe.prediction(from: MLDictionaryFeatureProvider(dictionary: ["points": points, "labels": labels])),
              let sparse = po.featureValue(for: "sparse_embeddings"), let dense = po.featureValue(for: "dense_embeddings"),
              let ie = emb.featureValue(for: "image_embedding"), let s0 = emb.featureValue(for: "feats_s0"),
              let s1 = emb.featureValue(for: "feats_s1"),
              let d = try? dec.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                  "image_embedding": ie, "feats_s0": s0, "feats_s1": s1,
                  "sparse_embedding": sparse, "dense_embedding": dense])),
              let masks = d.featureValue(for: "low_res_masks")?.multiArrayValue,
              let scores = d.featureValue(for: "scores")?.multiArrayValue else { return nil }
        let n = masks.shape[1].intValue, mh = masks.shape[2].intValue, mw = masks.shape[3].intValue
        func logit(_ c: Int, _ y: Int, _ x: Int) -> Float { masks[[0, c, y, x] as [NSNumber]].floatValue }
        // Read the three candidates into planes (logits).
        var cands: [Plane] = []
        for c in 0..<n {
            var p = Plane(w: mw, h: mh)
            for y in 0..<mh { for x in 0..<mw { p.px[y * mw + x] = logit(c, y, x) } }
            cands.append(p)
        }
        let sc = (0..<n).map { scores[[0, $0] as [NSNumber]].floatValue }
        let pick: Int
        if let c = prompt.choice { pick = min(n - 1, max(0, c)) }
        else if pts.count == 1 {
            // One click is ambiguous (a shirt or the whole person?): take the largest of the
            // confident candidates, which is usually the whole thing you clicked.
            let best = sc.max() ?? 0
            let area = cands.map { $0.px.reduce(0) { $0 + ($1 > 0 ? 1 : 0) } }
            pick = (0..<n).filter { sc[$0] >= best - 0.15 }.max { area[$0] < area[$1] } ?? 0
        } else {
            pick = sc.indices.max { sc[$0] < sc[$1] } ?? 0
        }
        // Up to the source size, then logits → soft mask.
        var up = cands[pick].resized(w: image.width, h: image.height)
        for i in up.px.indices { up.px[i] = 1 / (1 + exp(-up.px[i] * 1.5)) }
        return up
    }
}

/// A lock per key, so the same mask isn't computed twice at once.
final class NamedLocks: @unchecked Sendable {
    private let lock = NSLock()
    private var locks: [String: NSLock] = [:]
    func lock(_ k: String) -> NSLock {
        lock.lock(); defer { lock.unlock() }
        if let l = locks[k] { return l }
        let l = NSLock()
        locks[k] = l
        return l
    }
}


// MARK: - Apple iterative segmentation

/// Masks from Vision's `GenerateIterativeSegmentationRequest` (macOS 27) on a 3072-px copy of the photo.
/// Vision's instance requests only return ~512-px masks, which turn hair into blocks; the iterative
/// model follows individual strands. Instances still decide *what* to select (subject, each person),
/// then each is re-segmented from its box. Returns nil when the model isn't available, so callers fall back.
enum AppleMatte {
    static let side = 3072

    private final class Box<T>: @unchecked Sendable { var v: T?; }

    /// Runs async Vision work from the synchronous mask pipeline (always called off the main thread).
    private static func wait<T>(_ f: @escaping @Sendable () async -> T?) -> T? {
        let sem = DispatchSemaphore(value: 0), box = Box<T>()
        Task.detached(priority: .userInitiated) { box.v = await f(); sem.signal() }
        sem.wait()
        return box.v
    }

    private static let readyLock = NSLock()
    nonisolated(unsafe) private static var ready: Bool?

    /// Makes sure macOS has the segmentation model (it downloads it once, system-wide).
    static func available() -> Bool {
        readyLock.lock(); defer { readyLock.unlock() }
        if let ready { return ready }
        let ok: Bool = wait {
            let r = GenerateIterativeSegmentationRequest(seedPoint: NormalizedPoint(x: 0.5, y: 0.5))
            if await r.assetStatus == .ready { return true }
            let pm = ProgressManager(totalCount: 1)
            try? await r.downloadAssets(progress: pm.subprogress(assigningCount: 1))
            return await r.assetStatus == .ready
        } ?? false
        ready = ok
        return ok
    }

    /// `box`/points normalized with a top-left origin (Apixa's convention); Vision's is bottom-left.
    /// Some prompt combinations make Vision fail ("getBestMask failed"), so simpler ones are tried in turn.
    private static func run(_ img: CGImage, box: CGRect?, include: [NPoint], exclude: [NPoint]) -> Plane? {
        if let m = runOnce(img, box: box, include: include, exclude: exclude) { return m }
        if box != nil, let m = runOnce(img, box: box, include: [], exclude: []) { return m }
        if !include.isEmpty, box != nil || !exclude.isEmpty, let m = runOnce(img, box: nil, include: include, exclude: []) { return m }
        return nil
    }

    private static func runOnce(_ img: CGImage, box: CGRect?, include: [NPoint], exclude: [NPoint]) -> Plane? {
        let cg = UncheckedImage(img)
        let plane: Plane? = wait {
            let r: GenerateIterativeSegmentationRequest
            var inc = include
            if let box {
                r = GenerateIterativeSegmentationRequest(seedBox: NormalizedRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
            } else if let first = inc.first {
                inc.removeFirst()
                r = GenerateIterativeSegmentationRequest(seedPoint: NormalizedPoint(x: first.x, y: 1 - first.y))
            } else { return nil }
            r.qualityLevel = .accurate
            for p in inc { try? r.addIncludedPoint(NormalizedPoint(x: p.x, y: 1 - p.y)) }
            for p in exclude { try? r.addExcludedPoint(NormalizedPoint(x: p.x, y: 1 - p.y)) }
            let obs: PixelBufferObservation?
            do { obs = try await r.perform(on: cg.image) } catch { return nil }
            guard let obs, let m = try? obs.cgImage else { return nil }
            return Plane(gray: m)
        }
        guard var p = plane else { return nil }
        if p.w != img.width || p.h != img.height { p = p.resized(w: img.width, h: img.height) }
        // The matte has a faint haze (0.2–0.5) around the subject; hair strands sit well above it.
        // A smoothstep clip drops the haze and keeps strands and soft edges.
        for i in p.px.indices {
            let t = min(1, max(0, (p.px[i] - 0.3) / 0.45))
            p.px[i] = t * t * (3 - 2 * t)
        }
        return p
    }

    /// Click-to-select: first positive point seeds, the rest refine.
    static func points(_ src: MaskSource, _ prompt: ObjectPrompt) -> Plane? {
        let inc = zip(prompt.points, prompt.positive).filter(\.1).map(\.0)
        let exc = zip(prompt.points, prompt.positive).filter { !$0.1 }.map(\.0)
        guard !inc.isEmpty, available(), let big = AISource.image(src, side: side) else { return nil }
        return run(big, box: nil, include: inc, exclude: exc)
    }

    /// Subject or people: every instance Vision finds (or the one under `at`), each re-segmented from its box.
    static func objects(_ src: MaskSource, people: Bool, at p: NPoint?) -> Plane? {
        guard available(), let small = AISource.image(src), let big = AISource.image(src, side: side) else { return nil }
        var found = AIMasks.instances(src, people: people, gated: false)
        if found.isEmpty { return Plane(w: big.width, h: big.height) }   // nothing found = empty mask
        if let p {
            guard let hit = AIMasks.instance(at: p, small, people: people) else { return Plane(w: big.width, h: big.height) }
            found = [hit]
        }
        var acc = Plane(w: big.width, h: big.height)
        for f in found {
            // A point inside the instance seeds a much tighter selection than its box (a box pulls in
            // background); the box is the fallback. Each result is checked against the instance's size.
            func plausible(_ m: Plane) -> Bool {
                let got = Double(m.px.reduce(0, +) / Float(m.px.count))
                return got > f.area * 0.5 && got < f.area * 1.6 + 0.02
            }
            let pad = 0.04 * max(f.box.width, f.box.height)
            let box = f.box.insetBy(dx: -pad, dy: -pad).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            var pick: Plane?
            if let m = runOnce(big, box: nil, include: [p ?? f.point], exclude: []), plausible(m) { pick = m }
            else if let m = runOnce(big, box: box, include: [], exclude: []), plausible(m) { pick = m }
            guard let m = pick else { return nil }
            for i in acc.px.indices where m.px[i] > acc.px[i] { acc.px[i] = m.px[i] }
        }
        return acc
    }
}

/// CGImage is immutable; this just lets it cross into the async Vision call.
private struct UncheckedImage: @unchecked Sendable { let image: CGImage; init(_ i: CGImage) { image = i } }
