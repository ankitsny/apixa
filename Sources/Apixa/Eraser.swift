import Foundation
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreML
import CoreVideo
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// Magic Eraser. Each erase fills its (grown) selection from the decoded photo, before any edits,
/// so later edits and looks apply on top of the fill like on the rest of the picture.
/// Fills are cached per photo, selection, decoder settings and engine (memory + ~/Library/Caches).
enum Eraser {
    /// LaMa's fixed input size.
    static let tile = 800

    struct Patch {
        let image: CGImage
        /// Normalized, top-left origin, in the photo's frame.
        let rect: CGRect
    }

    nonisolated(unsafe) private static let memory: NSCache<NSString, PatchBox> = {
        let c = NSCache<NSString, PatchBox>(); c.countLimit = 32; return c
    }()
    /// Last fill per erase (any decoder settings), shown while a slider moves.
    nonisolated(unsafe) private static let latest: NSCache<NSString, PatchBox> = {
        let c = NSCache<NSString, PatchBox>(); c.countLimit = 32; return c
    }()
    private static let locks = NamedLocks()
    private static let gate = DispatchSemaphore(value: 1)

    static var cacheDir: URL { AIMasks.cacheDir.appendingPathComponent("Fills", isDirectory: true) }

    final class PatchBox { let patch: Patch; init(_ p: Patch) { patch = p } }

    /// Bump when a fill engine changes, so cached fills from the old one aren't reused.
    static let fillVersion = 6

    /// The engine an erase will actually use.
    static func engine(_ e: FillEngine) -> FillEngine {
        switch e {
        case .builtIn: .builtIn
        case .ai, .auto: ModelStore.isInstalled(.lama) ? .ai : .builtIn
        }
    }

    /// Applies every enabled erase in order (each sees the result of the ones before it).
    /// `stage` identifies the decoder settings the base was made with.
    static func apply(_ base: CIImage, _ ops: [EraseOp], source: MaskSource, stage: String, interactive: Bool) -> CIImage {
        let active = ops.filter { $0.enabled && !$0.parts.isEmpty }
        guard !active.isEmpty else { return base }
        var img = base
        var chain = ""
        for op in active {
            let eng = engine(op.engine)
            let opKey = SHA256.hash(data: Data((chain + "|" + describe(op) + "|" + eng.rawValue).utf8))
                .map { String(format: "%02x", $0) }.joined()
            chain = opKey
            let ctx = MaskContext(source: source, extent: img.extent, basis: img, allowCompute: !interactive)
            guard let sel = selection(op, ctx) else { continue }
            let full = "\(fillVersion)|\(opKey)|\(source.url.path)|\(source.raw)|\(AISource.stamp(source.url))|\(stage)"
            let k = SHA256.hash(data: Data(full.utf8)).map { String(format: "%02x", $0) }.joined()
            var patch = memory.object(forKey: k as NSString)?.patch ?? loadDisk(k)
            if patch == nil {
                if interactive {
                    patch = latest.object(forKey: opKey as NSString)?.patch
                } else {
                    let lock = locks.lock(k)
                    lock.lock()
                    patch = memory.object(forKey: k as NSString)?.patch
                    if patch == nil, let made = makePatch(img, sel, engine: eng) {
                        patch = made
                        memory.setObject(PatchBox(made), forKey: k as NSString)
                        saveDisk(k, made)
                    }
                    lock.unlock()
                }
            }
            guard let patch else { continue }
            latest.setObject(PatchBox(patch), forKey: opKey as NSString)
            img = composite(img, patch, sel)
        }
        return img
    }

    /// Everything the enabled erases remove (their grown selections, combined), or nil if none.
    static func erasedArea(_ ops: [EraseOp], source: MaskSource, basis: CIImage, allowCompute: Bool) -> CIImage? {
        let ctx = MaskContext(source: source, extent: basis.extent, basis: basis, allowCompute: allowCompute)
        var acc: CIImage?
        for op in ops where op.enabled && !op.parts.isEmpty {
            guard let s = selection(op, ctx) else { continue }
            acc = acc.map { s.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: $0]) } ?? s
        }
        return acc?.cropped(to: basis.extent)
    }

    /// The selection, grown, at the base's resolution.
    static func selection(_ op: EraseOp, _ ctx: MaskContext) -> CIImage? {
        guard let m = MaskRenderer.combine(op.parts, ctx) else { return nil }
        let L = MaskRenderer.longSide(ctx.extent)
        let r = max(1.5, (0.002 + op.grow * 0.012) * L)
        return m.clampedToExtent().applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: r]).cropped(to: ctx.extent)
    }

    private static func describe(_ op: EraseOp) -> String {
        let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
        var o = op; o.name = ""; o.enabled = true
        return (try? enc.encode(o)).map { String(decoding: $0, as: UTF8.self) } ?? "\(op.id)"
    }

    /// Fill under a soft edge, over the image.
    private static func composite(_ img: CIImage, _ p: Patch, _ sel: CIImage) -> CIImage {
        let e = img.extent
        let r = CGRect(x: e.minX + p.rect.minX * e.width, y: e.minY + (1 - p.rect.maxY) * e.height,
                       width: p.rect.width * e.width, height: p.rect.height * e.height)
        let fill = CIImage(cgImage: p.image, options: [.colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
            .samplingLinear()
            .transformed(by: CGAffineTransform(scaleX: r.width / CGFloat(p.image.width), y: r.height / CGFloat(p.image.height))
                .concatenating(CGAffineTransform(translationX: r.minX, y: r.minY)))
            .cropped(to: r)
        let soft = sel.clampedToExtent().applyingGaussianBlur(sigma: max(0.8, 0.0012 * MaskRenderer.longSide(e))).cropped(to: r)
        return fill.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: img, kCIInputMaskImageKey: soft])
            .cropped(to: e)
    }

    // MARK: Making a fill

    /// Square around the selection with context on every side, normalized; nil if the selection is empty.
    static func region(_ sel: CIImage, extent e: CGRect) -> CGRect? {
        let probe = 512.0
        let s = probe / MaskRenderer.longSide(e)
        let small = sel.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY).concatenating(CGAffineTransform(scaleX: s, y: s)))
        let w = max(1, Int(e.width * s)), h = max(1, Int(e.height * s))
        var bytes = [UInt8](repeating: 0, count: w * h)
        RAWDecoder.context.render(small, toBitmap: &bytes, rowBytes: w, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                                  format: .L8, colorSpace: nil)
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h { for x in 0..<w where bytes[y * w + x] > 24 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        guard maxX >= 0 else { return nil }
        // Bitmap row 0 is the top of the image.
        let bw = Double(maxX - minX + 1) / Double(w), bh = Double(maxY - minY + 1) / Double(h)
        let cx = (Double(minX) + Double(maxX - minX + 1) / 2) / Double(w)
        let cy = (Double(minY) + Double(maxY - minY + 1) / 2) / Double(h)
        // In pixels: a square 2× the selection plus margin, at least LaMa's tile when the photo allows.
        let W = Double(e.width), H = Double(e.height)
        var side = max(bw * W, bh * H) * 2 + 0.02 * max(W, H)
        side = min(max(side, min(Double(tile), min(W, H))), min(W, H))
        var x = cx * W - side / 2, y = cy * H - side / 2
        x = min(max(0, x), W - side); y = min(max(0, y), H - side)
        return CGRect(x: x / W, y: y / H, width: side / W, height: side / H)
    }

    static func makePatch(_ img: CIImage, _ sel: CIImage, engine: FillEngine) -> Patch? {
        let e = img.extent
        guard let rect = region(sel, extent: e) else { return nil }
        gate.wait(); defer { gate.signal() }
        let px = CGRect(x: e.minX + rect.minX * e.width, y: e.minY + (1 - rect.maxY) * e.height,
                        width: rect.width * e.width, height: rect.height * e.height)
        let n = engine == .ai ? tile : min(tile, 480)
        // Move the region to the origin, then scale it to n×n (translate first, then scale).
        let sx = CGFloat(n) / px.width, sy = CGFloat(n) / px.height
        func crop(_ i: CIImage) -> CIImage {
            i.cropped(to: px).transformed(by: CGAffineTransform(translationX: -px.minX, y: -px.minY)
                .concatenating(CGAffineTransform(scaleX: sx, y: sy)))
        }
        let ctx = RAWDecoder.context
        // The photo, encoded sRGB 8-bit, and the selection as a hard 0/255 mask.
        var rgba = [UInt8](repeating: 0, count: n * n * 4)
        ctx.render(crop(img.clampedToExtent()), toBitmap: &rgba, rowBytes: n * 4, bounds: CGRect(x: 0, y: 0, width: n, height: n),
                   format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        var hole = [UInt8](repeating: 0, count: n * n)
        ctx.render(crop(sel.clampedToExtent()), toBitmap: &hole, rowBytes: n, bounds: CGRect(x: 0, y: 0, width: n, height: n),
                   format: .L8, colorSpace: nil)
        for i in hole.indices { hole[i] = hole[i] > 40 ? 255 : 0 }
        guard hole.contains(255) else { return nil }
        let out: CGImage?
        switch engine {
        case .ai: out = LaMa.fill(rgba: rgba, hole: hole, n: n)
        default: out = PatchMatch.fill(rgba: rgba, hole: hole, w: n, h: n)
        }
        return out.map { Patch(image: $0, rect: rect) }
    }

    // MARK: Disk cache

    private static func loadDisk(_ k: String) -> Patch? {
        let png = cacheDir.appendingPathComponent(k + ".png"), meta = cacheDir.appendingPathComponent(k + ".json")
        guard let d = try? Data(contentsOf: meta), let r = try? JSONDecoder().decode([Double].self, from: d), r.count == 4,
              let s = CGImageSourceCreateWithURL(png as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return nil }
        let p = Patch(image: img, rect: CGRect(x: r[0], y: r[1], width: r[2], height: r[3]))
        memory.setObject(PatchBox(p), forKey: k as NSString)
        return p
    }

    private static func saveDisk(_ k: String, _ p: Patch) {
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let png = cacheDir.appendingPathComponent(k + ".png")
        guard let d = CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, p.image, nil)
        guard CGImageDestinationFinalize(d) else { return }
        try? JSONEncoder().encode([p.rect.minX, p.rect.minY, p.rect.width, p.rect.height])
            .write(to: cacheDir.appendingPathComponent(k + ".json"))
    }

    static func rgbImage(_ rgba: [UInt8], w: Int, h: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

// MARK: - LaMa

enum LaMa {
    static func fill(rgba: [UInt8], hole: [UInt8], n: Int) -> CGImage? {
        guard let model = ModelStore.load(.lama, package: "LaMa.mlpackage"),
              let photo = Eraser.rgbImage(rgba, w: n, h: n),
              let input = AIMasks.pixelBuffer(photo, w: n, h: n) else { return nil }
        var mpb: CVPixelBuffer?
        CVPixelBufferCreate(nil, n, n, kCVPixelFormatType_OneComponent8, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &mpb)
        guard let mpb else { return nil }
        CVPixelBufferLockBaseAddress(mpb, [])
        if let base = CVPixelBufferGetBaseAddress(mpb) {
            let row = CVPixelBufferGetBytesPerRow(mpb)
            for y in 0..<n { hole.withUnsafeBufferPointer { h in (base + y * row).copyMemory(from: h.baseAddress! + y * n, byteCount: n) } }
        }
        CVPixelBufferUnlockBaseAddress(mpb, [])
        guard let out = try? model.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "image": MLFeatureValue(pixelBuffer: input), "mask": MLFeatureValue(pixelBuffer: mpb)])),
              let buf = out.featureValue(for: "output")?.imageBufferValue else { return nil }
        // BGRA → RGBA bytes, keeping the original pixels outside the hole exactly.
        CVPixelBufferLockBaseAddress(buf, .readOnly); defer { CVPixelBufferUnlockBaseAddress(buf, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buf) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(buf)
        var result = rgba
        for y in 0..<n {
            let r = (base + y * row).assumingMemoryBound(to: UInt8.self)
            for x in 0..<n where hole[y * n + x] > 0 {
                let i = (y * n + x) * 4
                result[i] = r[x * 4 + 2]; result[i + 1] = r[x * 4 + 1]; result[i + 2] = r[x * 4]; result[i + 3] = 255
            }
        }
        return Eraser.rgbImage(result, w: n, h: n)
    }
}

// MARK: - Built-in fill (PatchMatch)

/// Multi-scale PatchMatch inpainting (Wexler / Barnes): no model needed. Good for small objects,
/// dust, and even textures (sky, sand, grass, walls).
enum PatchMatch {
    private static let patch = 3   // half-size: 7×7 patches

    static func fill(rgba: [UInt8], hole: [UInt8], w: Int, h: Int) -> CGImage? {
        var img = [Float](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) { for c in 0..<3 { img[i * 3 + c] = Float(rgba[i * 4 + c]) / 255 } }
        let mask = hole.map { $0 > 0 }
        // Pyramid down until the hole is only a couple of patches wide, so even the patches in its middle
        // overlap real pixels at the coarsest level and pick up the surrounding structure from there.
        var levels: [(w: Int, h: Int, img: [Float], mask: [Bool])] = [(w, h, img, mask)]
        func holeWidth(_ m: [Bool], _ w: Int, _ h: Int) -> Int {
            // Widest horizontal run of hole pixels (the narrow side of a typical object).
            var best = 0
            for y in 0..<h { var run = 0; for x in 0..<w { run = m[y * w + x] ? run + 1 : 0; best = max(best, run) } }
            return best
        }
        while min(levels.last!.w, levels.last!.h) > 24,
              holeWidth(levels.last!.mask, levels.last!.w, levels.last!.h) > 3 * patch {
            let l = levels.last!
            let nw = l.w / 2, nh = l.h / 2
            var ni = [Float](repeating: 0, count: nw * nh * 3), nm = [Bool](repeating: false, count: nw * nh)
            for y in 0..<nh { for x in 0..<nw {
                var acc = [Float](repeating: 0, count: 3); var cnt: Float = 0; var any = false
                for dy in 0..<2 { for dx in 0..<2 {
                    let sx = x * 2 + dx, sy = y * 2 + dy, si = sy * l.w + sx
                    if l.mask[si] { any = true } else { for c in 0..<3 { acc[c] += l.img[si * 3 + c] }; cnt += 1 }
                } }
                nm[y * nw + x] = any
                for c in 0..<3 { ni[(y * nw + x) * 3 + c] = cnt > 0 ? acc[c] / cnt : 0 }
            } }
            levels.append((nw, nh, ni, nm))
        }
        // Coarsest: diffuse the boundary inward as the starting guess.
        var cur = levels.last!.img
        diffuse(&cur, levels.last!.mask, levels.last!.w, levels.last!.h)
        var nnf: [Int] = []
        for li in stride(from: levels.count - 1, through: 0, by: -1) {
            let l = levels[li]
            if li != levels.count - 1 {
                // Upsample the previous level's result into this level's hole, and its matches (×2).
                let p = levels[li + 1]
                var next = l.img
                var up = [Int](repeating: -1, count: l.w * l.h)
                for y in 0..<l.h { for x in 0..<l.w {
                    let px = min(p.w - 1, x / 2), py = min(p.h - 1, y / 2)
                    if l.mask[y * l.w + x] { for c in 0..<3 { next[(y * l.w + x) * 3 + c] = cur[(py * p.w + px) * 3 + c] } }
                    let m = nnf.isEmpty ? -1 : nnf[py * p.w + px]
                    if m >= 0 {
                        let sx = min(l.w - 1, (m % p.w) * 2 + x % 2), sy = min(l.h - 1, (m / p.w) * 2 + y % 2)
                        up[y * l.w + x] = sy * l.w + sx
                    }
                } }
                cur = next
                nnf = up
            } else {
                nnf = [Int](repeating: -1, count: l.w * l.h)
            }
            let iters = li == 0 ? 3 : 5
            for k in 0..<iters { em(&cur, &nnf, l.mask, l.w, l.h, sharp: li == 0 && k == iters - 1) }
        }
        var out = rgba
        for i in 0..<(w * h) where mask[i] {
            for c in 0..<3 { out[i * 4 + c] = UInt8(min(255, max(0, cur[i * 3 + c] * 255 + 0.5))) }
            out[i * 4 + 3] = 255
        }
        return Eraser.rgbImage(out, w: w, h: h)
    }

    private static func diffuse(_ img: inout [Float], _ mask: [Bool], _ w: Int, _ h: Int) {
        for _ in 0..<(max(w, h)) {
            var changed = false
            for y in 0..<h { for x in 0..<w where mask[y * w + x] {
                var acc: [Float] = [0, 0, 0]; var n: Float = 0
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                    let j = (ny * w + nx) * 3
                    for c in 0..<3 { acc[c] += img[j + c] }; n += 1
                }
                if n > 0 { for c in 0..<3 { img[(y * w + x) * 3 + c] = acc[c] / n }; changed = true }
            } }
            if !changed { break }
        }
    }

    /// One expectation–maximization step: match every patch touching the hole to a known patch,
    /// then set each hole pixel to the average of what its overlapping matches say.
    /// `nnf` (target centre → source centre) carries over between steps and levels.
    /// `sharp`: on the last step take each pixel from its single best match instead of averaging, so the fill keeps texture.
    private static func em(_ img: inout [Float], _ nnf: inout [Int], _ mask: [Bool], _ w: Int, _ h: Int, sharp: Bool) {
        let r = patch
        guard w > 2 * r + 2, h > 2 * r + 2 else { return }
        // A source patch must lie fully outside the hole and near it: far-away regions (the sky over a
        // beach, say) are smooth and would pull the fill into a featureless blob.
        var hx0 = w, hy0 = h, hx1 = -1, hy1 = -1
        for y in 0..<h { for x in 0..<w where mask[y * w + x] { hx0 = min(hx0, x); hx1 = max(hx1, x); hy0 = min(hy0, y); hy1 = max(hy1, y) } }
        guard hx1 >= 0 else { return }
        let margin = max(hx1 - hx0, hy1 - hy0) / 2 + 4 * r
        let sx0 = max(r, hx0 - margin), sx1 = min(w - r - 1, hx1 + margin)
        let sy0 = max(r, hy0 - margin), sy1 = min(h - r - 1, hy1 + margin)
        var valid = [Bool](repeating: false, count: w * h)
        var validList: [Int] = []
        if sx0 <= sx1, sy0 <= sy1 { for y in sy0...sy1 { for x in sx0...sx1 {
            var ok = true
            outer: for dy in -r...r { for dx in -r...r where mask[(y + dy) * w + x + dx] { ok = false; break outer } }
            if ok { valid[y * w + x] = true; validList.append(y * w + x) }
        } } }
        guard !validList.isEmpty else { return }
        // Targets: patch centres whose patch touches the hole.
        var targets: [Int] = []
        var touches = [Bool](repeating: false, count: w * h)
        for y in 0..<h { for x in 0..<w where mask[y * w + x] {
            for dy in -r...r { for dx in -r...r {
                let tx = x + dx, ty = y + dy
                guard tx >= r, ty >= r, tx < w - r, ty < h - r else { continue }
                let i = ty * w + tx
                if !touches[i] { touches[i] = true; targets.append(i) }
            } }
        } }
        var rng = SystemRandomNumberGenerator()
        var cost = [Float](repeating: .infinity, count: w * h)
        // Real pixels count fully; the hole's current guesses only a little, so the fill follows the
        // surrounding texture instead of reinforcing its own blur.
        func dist(_ t: Int, _ s: Int, _ limit: Float) -> Float {
            let tx = t % w, ty = t / w, sx = s % w, sy = s / w
            var d: Float = 0
            for dy in -r...r {
                let tr = (ty + dy) * w, sr = (sy + dy) * w
                for dx in -r...r {
                    let ti = tr + tx + dx
                    let a = ti * 3, b = (sr + sx + dx) * 3
                    let d0 = img[a] - img[b], d1 = img[a + 1] - img[b + 1], d2 = img[a + 2] - img[b + 2]
                    d += (d0 * d0 + d1 * d1 + d2 * d2) * (mask[ti] ? 0.35 : 1)
                }
                if d > limit { return d }
            }
            return d
        }
        // Distance penalty: patches far from the target cost a little more, so the fill comes from the
        // nearby surface (water next to a swimmer) rather than a similar-looking but distant one (the sky).
        let norm = Float(max(w, h))
        func tryCandidate(_ t: Int, _ s: Int) {
            guard s >= 0, s < w * h, valid[s] else { return }
            let ox = Float(t % w - s % w) / norm, oy = Float(t / w - s / w) / norm
            let penalty = 2.0 * (ox * ox + oy * oy)
            guard penalty < cost[t] else { return }
            let d = dist(t, s, cost[t] - penalty) + penalty
            if d < cost[t] { cost[t] = d; nnf[t] = s }
        }
        for t in targets {
            // Keep the carried-over match (re-scored against the current fill), plus one random guess.
            let old = nnf[t]
            nnf[t] = -1
            if old >= 0 { tryCandidate(t, old) }
            tryCandidate(t, validList[Int.random(in: 0..<validList.count, using: &rng)])
        }
        for pass in 0..<4 {
            let order = pass % 2 == 0 ? targets : targets.reversed()
            let step = pass % 2 == 0 ? 1 : -1
            for t in order {
                // Propagation from the neighbours already visited this pass.
                // A neighbour's match, shifted by the same offset, is a good guess for this patch.
                for d in [step, step * w] {
                    let n = t - d
                    if n >= 0, n < w * h, touches[n], nnf[n] >= 0 { tryCandidate(t, nnf[n] + d) }
                }
                // Random search around the current best, halving the radius.
                if nnf[t] >= 0 {
                    var rad = max(w, h)
                    let bx = nnf[t] % w, by = nnf[t] / w
                    while rad >= 1 {
                        let x = bx + Int.random(in: -rad...rad, using: &rng), y = by + Int.random(in: -rad...rad, using: &rng)
                        if x >= 0, y >= 0, x < w, y < h { tryCandidate(t, y * w + x) }
                        rad /= 2
                    }
                }
            }
        }
        if sharp {
            // Each hole pixel copies the source pixel from the lowest-cost patch that covers it.
            var best = [Float](repeating: .infinity, count: w * h)
            var src = [Int](repeating: -1, count: w * h)
            for t in targets where nnf[t] >= 0 {
                let tx = t % w, ty = t / w, s = nnf[t], sx = s % w, sy = s / w
                for dy in -r...r { for dx in -r...r {
                    let p = (ty + dy) * w + tx + dx
                    guard mask[p], cost[t] < best[p] else { continue }
                    best[p] = cost[t]; src[p] = (sy + dy) * w + sx + dx
                } }
            }
            let prev = img
            for p in 0..<(w * h) where mask[p] && src[p] >= 0 {
                for c in 0..<3 { img[p * 3 + c] = prev[src[p] * 3 + c] }
            }
            return
        }
        // Vote.
        var acc = [Float](repeating: 0, count: w * h * 3), wsum = [Float](repeating: 0, count: w * h)
        for t in targets where nnf[t] >= 0 {
            let tx = t % w, ty = t / w, s = nnf[t], sx = s % w, sy = s / w
            let wt = 1 / (1 + cost[t] / Float((2 * r + 1) * (2 * r + 1)) * 40)
            for dy in -r...r { for dx in -r...r {
                let p = (ty + dy) * w + tx + dx
                guard mask[p] else { continue }
                let q = ((sy + dy) * w + sx + dx) * 3
                acc[p * 3] += img[q] * wt; acc[p * 3 + 1] += img[q + 1] * wt; acc[p * 3 + 2] += img[q + 2] * wt
                wsum[p] += wt
            } }
        }
        for p in 0..<(w * h) where mask[p] && wsum[p] > 0 {
            for c in 0..<3 { img[p * 3 + c] = acc[p * 3 + c] / wsum[p] }
        }
    }
}
