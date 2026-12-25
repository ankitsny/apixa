import Foundation
import CoreImage
import AppKit

/// Headless checks for masks, AI models, Magic Eraser and Lens Blur.
///   --installmodel <id|all>                 download + verify + install models (prints progress)
///   --retouchtest <photo> <outdir> [x y]    renders every mask kind, erases and lens blur to PNGs;
///                                           x y = a point on an object (0…1, top-left) for SAM / erase
@MainActor
enum RetouchTest {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--installmodel"), i + 1 < args.count {
            let want = args[i + 1] == "all" ? AIModel.allCases : args[i + 1].split(separator: ",").compactMap { AIModel(rawValue: String($0)) }
            Task { @MainActor in
                for m in want {
                    let t = Date()
                    if ModelStore.isInstalled(m) { print("\(m.rawValue): already installed"); continue }
                    do {
                        let last = LastPct()
                        try await Installer.install(m, progress: { p in
                            let pct = Int(p * 100) / 10 * 10
                            if last.swap(pct) != pct { print("\(m.rawValue): \(pct)%") }
                        }, compiling: { print("\(m.rawValue): compiling") })
                        print("\(m.rawValue): installed in \(Int(Date().timeIntervalSince(t)))s, ok \(ModelStore.isInstalled(m))")
                    } catch { print("\(m.rawValue): FAILED \(error.localizedDescription)") }
                }
                exit(0)
            }
            return true
        }
        if let i = args.firstIndex(of: "--filltest"), i + 1 < args.count {
            // Synthetic stripes with a square hole: the built-in fill must continue the stripes.
            let n = 240
            var rgba = [UInt8](repeating: 255, count: n * n * 4), hole = [UInt8](repeating: 0, count: n * n)
            for y in 0..<n { for x in 0..<n {
                let v: UInt8 = (x / 12) % 2 == 0 ? 40 : 200
                rgba[(y * n + x) * 4] = v; rgba[(y * n + x) * 4 + 1] = v / 2; rgba[(y * n + x) * 4 + 2] = 255 - v
                if x >= 90, x < 150, y >= 80, y < 170 { hole[y * n + x] = 255 }
            } }
            var n2 = n
            if i + 2 < args.count, let r = try? Data(contentsOf: URL(fileURLWithPath: args[i + 2] + ".rgba")),
               let h = try? Data(contentsOf: URL(fileURLWithPath: args[i + 2] + ".hole")) {
                rgba = [UInt8](r); hole = [UInt8](h); n2 = Int(Double(h.count).squareRoot())
                write(Eraser.rgbImage(rgba, w: n2, h: n2)!, URL(fileURLWithPath: args[i + 1] + ".in.png"))
            }
            let t = Date()
            let out = PatchMatch.fill(rgba: rgba, hole: hole, w: n2, h: n2)
            print("fill ms", Int(Date().timeIntervalSince(t) * 1000), out != nil)
            if let out { write(out, URL(fileURLWithPath: args[i + 1])) }
            exit(0)
        }
        if let i = args.firstIndex(of: "--retouchtest"), i + 2 < args.count {
            let photo = URL(fileURLWithPath: args[i + 1]), out = URL(fileURLWithPath: args[i + 2])
            let pt = i + 4 < args.count ? NPoint(Double(args[i + 3]) ?? 0.5, Double(args[i + 4]) ?? 0.5) : nil
            Task { @MainActor in await retouchTest(photo, out, pt); exit(0) }
            return true
        }
        return false
    }

    private static func retouchTest(_ photo: URL, _ out: URL, _ pt: NPoint?) async {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let isRaw = rawExtensions.contains(photo.pathExtension.lowercased())
        let src = MaskSource(url: photo, raw: isRaw)
        print("models:", AIModel.allCases.map { "\($0.rawValue)=\(ModelStore.isInstalled($0))" }.joined(separator: " "))
        let ppl = await Blocking.run { AIMasks.instances(src, people: true) }
        let objs = await Blocking.run { AIMasks.instances(src, people: false) }
        print("people:", ppl.count, ppl.map { String(format: "%.3f", $0.area) }, "| foreground objects:", objs.count)
        let click = pt ?? ppl.last?.point ?? objs.first?.point ?? NPoint(0.5, 0.5)
        let seg = ModelManager.shared.activeSegmenter?.rawValue ?? AIModel.samBasePlus.rawValue
        var bright = LocalAdjustments(); bright.exposure = 1.2
        var warm = LocalAdjustments(); warm.temperature = 1500; warm.saturation = 0.4
        func mask(_ name: String, _ parts: [MaskPart], _ a: LocalAdjustments = bright, feather: Double = 0) -> Mask {
            Mask(name: name, parts: parts, adjust: a, feather: feather)
        }
        let stroke = BrushStroke(points: [NPoint(0.2, 0.8), NPoint(0.5, 0.75), NPoint(0.8, 0.85)], radius: 0.04, feather: 0.7, flow: 1, erase: false)
        let cases: [(String, Adjustments)] = [
            ("subject", adj(masks: [mask("Subject", [MaskPart(shape: .subject(nil))])])),
            ("background", adj(masks: [mask("Background", [MaskPart(shape: .subject(nil), invert: true)], warm)])),
            ("people", adj(masks: [mask("People", [MaskPart(shape: .person(nil))])])),
            ("person-one", adj(masks: [mask("Person", [MaskPart(shape: .person(click))])])),
            ("object-sam", adj(masks: [mask("Object", [MaskPart(shape: .object(ObjectPrompt(points: [click], positive: [true], model: seg, choice: nil)))])])),
            ("linear", adj(masks: [mask("Sky", [MaskPart(shape: .linear(LinearShape(start: NPoint(0.5, 0), end: NPoint(0.5, 0.5))))], warm)])),
            ("radial", adj(masks: [mask("Spot", [MaskPart(shape: .radial(RadialShape(center: NPoint(0.5, 0.5), rx: 0.3, ry: 0.2, angle: 0, feather: 0.6)))])])),
            ("brush", adj(masks: [mask("Brush", [MaskPart(shape: .brush([stroke]))], warm)])),
            ("luminance", adj(masks: [mask("Highlights", [MaskPart(shape: .luminance(RangeShape(low: 0.6, high: 1, smooth: 0.15)))], warm)])),
            ("depth-near", adj(masks: [mask("Near", [MaskPart(shape: .depth(RangeShape(low: 0.6, high: 1, smooth: 0.2)))])])),
            ("subtract", adj(masks: [mask("Top minus subject", [MaskPart(shape: .linear(LinearShape(start: NPoint(0.5, 0.05), end: NPoint(0.5, 0.6)))),
                                                               MaskPart(shape: .subject(nil), mode: .subtract)], warm)])),
            ("erase-lama", adj(erases: [EraseOp(name: "Erase", parts: [MaskPart(shape: .person(click))], engine: .ai)])),
            ("erase-builtin", adj(erases: [EraseOp(name: "Erase", parts: [MaskPart(shape: .person(click))], engine: .builtIn)])),
            ("erase-all-lama", adj(erases: [EraseOp(name: "Erase all", parts: [MaskPart(shape: .person(nil))], engine: .ai)])),
            ("erase-all-builtin", adj(erases: [EraseOp(name: "Erase all", parts: [MaskPart(shape: .person(nil))], engine: .builtIn)])),
            ("lensblur", { var a = Adjustments(); a.lensBlur = LensBlur(amount: 0.8); return a }()),
            ("erase+brighten", { var a = adj(masks: [mask("Subject", [MaskPart(shape: .subject(nil))], bright)],
                                             erases: [EraseOp(name: "Erase", parts: [MaskPart(shape: .person(click))], engine: .ai)]); return a }()),
        ]
        for (name, a) in cases {
            let t = Date()
            // Final (export-style) render: AI masks computed as needed.
            guard let r = await Develop.renderScaled(raw: isRaw ? photo : nil, jpeg: isRaw ? nil : photo, useRaw: isRaw, adjustments: a,
                                                     maxPixel: 1600, draft: false) else { print("\(name): render FAILED"); continue }
            let ms = Int(Date().timeIntervalSince(t) * 1000)
            // The selection itself, for coverage.
            var coverage = "-"
            if let m = a.masks.first ?? a.erases.first.map({ Mask(name: $0.name, parts: $0.parts) }) {
                let ci = CIImage(cgImage: r.image)
                let ctx = MaskContext(source: src, extent: ci.extent, basis: ci, allowCompute: true)
                if let sel = MaskRenderer.image(m, ctx) {
                    coverage = String(format: "%.1f%%", mean(sel) * 100)
                    if let cg = RAWDecoder.context.createCGImage(sel, from: ci.extent) { write(cg, out.appendingPathComponent("\(name)-mask.png")) }
                }
            }
            write(r.image, out.appendingPathComponent("\(name).png"))
            print("\(name): \(ms) ms · coverage \(coverage) · \(r.image.width)x\(r.image.height)")
        }
        if let h = await Blocking.run({ Horizon.straighten(src) }) { print("auto straighten:", h, "°") } else { print("auto straighten: no horizon") }
        if let face = await Blocking.run({ FaceColor.lab(src) }) { print("face Lab:", face.map { Int($0) }) } else { print("face: none") }
        // Undo/serialization round trip.
        var all = Adjustments()
        all.masks = cases.flatMap { $0.1.masks }; all.erases = cases.flatMap { $0.1.erases }; all.lensBlur = LensBlur()
        let data = try! JSONEncoder().encode(all)
        let back = try! JSONDecoder().decode(Adjustments.self, from: data)
        print("codable round trip:", back == all, "(\(data.count) bytes)")
    }

    private static func adj(masks: [Mask] = [], erases: [EraseOp] = []) -> Adjustments {
        var a = Adjustments(); a.masks = masks; a.erases = erases; return a
    }

    private static func mean(_ img: CIImage) -> Double {
        let f = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: img, kCIInputExtentKey: CIVector(cgRect: img.extent)])!
        var px = [Float](repeating: 0, count: 4)
        RAWDecoder.context.render(f.outputImage!, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                                  format: .RGBAf, colorSpace: nil)
        return Double(px[0])
    }

    private static func write(_ cg: CGImage, _ url: URL) {
        try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: url)
    }
}

private final class LastPct: @unchecked Sendable {
    private let lock = NSLock()
    private var v = -1
    func swap(_ n: Int) -> Int { lock.withLock { let o = v; v = n; return o } }
}
