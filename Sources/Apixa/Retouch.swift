import Foundation
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers
import Vision

// MARK: - Lens Blur

/// Background blur from Depth Anything's depth map: whatever sits at the focus depth stays sharp,
/// blur grows with distance from it. The subject (Apple Vision) can be kept fully sharp.
enum LensBlurRenderer {
    static func apply(_ input: CIImage, _ b: LensBlur, source: MaskSource, allowCompute: Bool, erased: CIImage? = nil) -> CIImage {
        let e = input.extent
        guard let d = AIMasks.depth(source, allowCompute: allowCompute) else { return input }
        let depth = MaskRenderer.fit(d, to: e)
        let ctx = MaskContext(source: source, extent: e, basis: input, allowCompute: allowCompute, erased: erased)
        let subject = b.protectSubject ? MaskRenderer.part(.subject(nil), ctx) : nil
        // Focus depth: at the chosen point, else the subject's median depth, else the nearest 10%.
        let focus = focusDepth(d, b.focus, subjectMask: b.focus == nil ? AIMasks.mask(.subject(nil), source, allowCompute: allowCompute) : nil)
        let lo = max(0, focus - b.range), hi = min(1, focus + b.range)
        // 0 inside the in-focus band, rising to 1 over ~0.25 of depth outside it.
        guard var amount = RangeCube.band(depth, RangeShape(low: lo, high: hi, smooth: 0.25)).map(MaskRenderer.invert) else { return input }
        if let subject { amount = MaskRenderer.invert(subject).applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: amount]) }
        let radius = max(0.5, b.amount * 0.015 * MaskRenderer.longSide(e))
        let f = CIFilter.maskedVariableBlur()
        f.inputImage = input.clampedToExtent()
        f.mask = amount.cropped(to: e)
        f.radius = Float(radius)
        return (f.outputImage ?? input).cropped(to: e)
    }

    /// Depth (0…1) at a point or the median under the subject mask.
    static func focusDepth(_ d: CGImage, _ p: NPoint?, subjectMask: CGImage?) -> Double {
        guard let plane = Plane(gray: d) else { return 1 }
        if let p { return Double(plane.sample(p.x * Double(plane.w) - 0.5, p.y * Double(plane.h) - 0.5)) }
        if let sm = subjectMask, let s = Plane(gray: sm) {
            var vals: [Float] = []
            let sx = Double(s.w) / Double(plane.w), sy = Double(s.h) / Double(plane.h)
            for y in stride(from: 0, to: plane.h, by: 2) {
                for x in stride(from: 0, to: plane.w, by: 2) where s.sample(Double(x) * sx, Double(y) * sy) > 0.5 {
                    vals.append(plane.px[y * plane.w + x])
                }
            }
            if vals.count > 50 { vals.sort(); return Double(vals[vals.count / 2]) }
        }
        let sorted = plane.px.sorted()
        return Double(sorted[sorted.count * 9 / 10])
    }
}

// MARK: - Auto straighten

enum Horizon {
    /// Degrees for the Straighten slider (positive = clockwise) that levels the horizon, or nil if none is found.
    static func straighten(_ src: MaskSource) -> Double? {
        guard let img = AISource.image(src) else { return nil }
        let r = VNDetectHorizonRequest()
        try? VNImageRequestHandler(cgImage: img).perform([r])
        guard let h = r.results?.first else { return nil }
        let deg = Double(h.angle) * 180 / .pi
        // Vision's angle is counter-clockwise; levelling it turns the picture clockwise by that much.
        guard abs(deg) > 0.05, abs(deg) <= 45 else { return abs(deg) <= 0.05 ? 0 : nil }
        return (deg * 100).rounded() / 100
    }
}

// MARK: - Mask presets

/// One-click masks with their adjustments. AI parts find the subject / people / sky on each photo, so
/// a preset (or pasted edits) works across a whole selection.
enum MaskPreset: String, CaseIterable, Identifiable {
    case brightenSubject = "Brighten Subject"
    case popSubject = "Pop Subject"
    case darkenBackground = "Darken Background"
    case blurBackground = "Soften Background"
    case darkenSky = "Darken Sky"
    case warmSkin = "Warm Skin"
    case smoothSkin = "Smooth Skin"
    case vignette = "Vignette"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .brightenSubject: "sun.max"
        case .popSubject: "sparkles"
        case .darkenBackground: "moon"
        case .blurBackground: "aqi.medium"
        case .darkenSky: "cloud.sun"
        case .warmSkin: "flame"
        case .smoothSkin: "face.smiling"
        case .vignette: "circle.dashed"
        }
    }

    /// The mask for one photo. `faceColor`: Lab of the main face, for skin presets.
    func mask(faceColor: [Double]?) -> Mask? {
        var a = LocalAdjustments()
        let parts: [MaskPart]
        switch self {
        case .brightenSubject:
            a.exposure = 0.35; a.shadows = 0.2
            parts = [MaskPart(shape: .subject(nil))]
        case .popSubject:
            a.clarity = 0.35; a.texture = 0.25; a.vibrance = 0.2; a.contrast = 0.1
            parts = [MaskPart(shape: .subject(nil))]
        case .darkenBackground:
            a.exposure = -0.45; a.saturation = -0.1
            parts = [MaskPart(shape: .subject(nil), invert: true)]
        case .blurBackground:
            a.sharpness = -0.8; a.clarity = -0.5; a.texture = -0.5
            parts = [MaskPart(shape: .subject(nil), invert: true)]
        case .darkenSky:
            // A graduated filter from the top, minus the subject so people under the sky stay as they are.
            a.exposure = -0.5; a.highlights = -0.3; a.saturation = 0.1
            parts = [MaskPart(shape: .linear(LinearShape(start: NPoint(0.5, 0.05), end: NPoint(0.5, 0.5)))),
                     MaskPart(shape: .subject(nil), mode: .subtract)]
        case .warmSkin:
            guard let faceColor else { return nil }
            a.temperature = 250; a.saturation = 0.05; a.exposure = 0.1
            parts = [MaskPart(shape: .person(nil)),
                     MaskPart(shape: .color(ColorRangeShape(sample: NPoint(0.5, 0.5), lab: faceColor, range: 0.45)), mode: .intersect)]
        case .smoothSkin:
            guard let faceColor else { return nil }
            a.texture = -0.6; a.clarity = -0.25
            parts = [MaskPart(shape: .person(nil)),
                     MaskPart(shape: .color(ColorRangeShape(sample: NPoint(0.5, 0.5), lab: faceColor, range: 0.4)), mode: .intersect)]
        case .vignette:
            a.exposure = -0.6
            parts = [MaskPart(shape: .radial(RadialShape(center: NPoint(0.5, 0.5), rx: 0.6, ry: 0.42, angle: 0, feather: 0.85)), invert: true)]
        }
        return Mask(name: rawValue, parts: parts, adjust: a, feather: self == .vignette ? 0 : 0.05)
    }

    var needsFace: Bool { self == .warmSkin || self == .smoothSkin }
}

/// Colour of the largest face (Lab), sampled from the middle of its box.
enum FaceColor {
    static func lab(_ src: MaskSource) -> [Double]? {
        guard let img = AISource.image(src) else { return nil }
        let r = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: img).perform([r])
        guard let f = r.results?.max(by: { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height })
        else { return nil }
        // Cheeks/forehead: the middle third of the box, a little above centre.
        let b = f.boundingBox
        let rect = CGRect(x: (b.midX - b.width / 6) * Double(img.width), y: (1 - b.midY - b.height / 12) * Double(img.height),
                          width: b.width / 3 * Double(img.width), height: b.height / 3 * Double(img.height)).integral
        guard let crop = img.cropping(to: rect) else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Lab.from(r: Double(px[0]) / 255, g: Double(px[1]) / 255, b: Double(px[2]) / 255)
    }
}
