import Foundation
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins

// MARK: - Model
//
// Masks, erases and lens blur live in `Adjustments`, so undo, versions, copy/paste and export all
// carry them. Every position is in the photo's own frame (before straighten and crop), normalized
// 0…1 with a top-left origin, so they survive re-cropping and any render size.

struct NPoint: Codable, Hashable, Sendable {
    var x: Double
    var y: Double
    init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

struct BrushStroke: Codable, Hashable, Sendable {
    var points: [NPoint]
    /// Fraction of the photo's long side.
    var radius: Double
    /// 0 = hard edge … 1 = soft all the way to the centre.
    var feather: Double
    /// How much one pass adds, 0…1 (passes build up).
    var flow: Double
    /// Paints the mask away instead of adding to it.
    var erase: Bool
}

/// Full effect at `start`, fading to none at `end`.
struct LinearShape: Codable, Hashable, Sendable {
    var start: NPoint
    var end: NPoint
}

struct RadialShape: Codable, Hashable, Sendable {
    var center: NPoint
    /// Radii as fractions of the photo's long side.
    var rx: Double
    var ry: Double
    /// Degrees, counter-clockwise.
    var angle: Double
    var feather: Double
}

/// Click points for Segment Anything: positive = "this", negative = "not this".
struct ObjectPrompt: Codable, Hashable, Sendable {
    var points: [NPoint]
    var positive: [Bool]
    /// Which model made it (an `AIModel` raw value); kept so the selection doesn't change if the
    /// default model does.
    var model: String
    /// One of the model's three candidate masks (nil = picked automatically).
    var choice: Int?
}

struct ColorRangeShape: Codable, Hashable, Sendable {
    var sample: NPoint
    /// CIE Lab of the sampled colour.
    var lab: [Double]
    /// 0 = only that colour … 1 = a wide range around it.
    var range: Double
}

/// A band of brightness (or depth), 0…1, with a soft edge.
struct RangeShape: Codable, Hashable, Sendable {
    var low: Double
    var high: Double
    var smooth: Double
}

enum MaskShape: Codable, Hashable, Sendable {
    case brush([BrushStroke])
    case linear(LinearShape)
    case radial(RadialShape)
    /// The main subject(s) (Apple Vision), or only the one under the point.
    case subject(NPoint?)
    /// Every person (Apple Vision), or only the one under the point.
    case person(NPoint?)
    /// Anything you click (Segment Anything 2.1).
    case object(ObjectPrompt)
    case color(ColorRangeShape)
    case luminance(RangeShape)
    /// Near (1) … far (0), from Depth Anything V2.
    case depth(RangeShape)

    var title: String {
        switch self {
        case .brush: "Brush"
        case .linear: "Linear Gradient"
        case .radial: "Radial Gradient"
        case .subject(let p): p == nil ? "Subject" : "Object"
        case .person(let p): p == nil ? "People" : "Person"
        case .object: "Object"
        case .color: "Color Range"
        case .luminance: "Luminance Range"
        case .depth: "Depth Range"
        }
    }

    var symbol: String {
        switch self {
        case .brush: "paintbrush.pointed"
        case .linear: "square.split.1x2"
        case .radial: "circle.dashed"
        case .subject: "person.and.background.dotted"
        case .person: "person.crop.rectangle"
        case .object: "cursorarrow.click.2"
        case .color: "eyedropper"
        case .luminance: "sun.max"
        case .depth: "square.3.layers.3d.down.right"
        }
    }

    /// Needs a model run on the photo (cached once made).
    var isAI: Bool {
        switch self {
        case .subject, .person, .object, .depth: true
        default: false
        }
    }
}

enum PartMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case add = "Add", subtract = "Subtract", intersect = "Intersect"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .add: "plus.circle"
        case .subtract: "minus.circle"
        case .intersect: "circle.circle"
        }
    }
}

struct MaskPart: Hashable, Sendable, Identifiable {
    var id = UUID()
    var shape: MaskShape
    var mode = PartMode.add
    var invert = false
}

/// Adjustments a mask applies inside its area. Same units as the global sliders.
struct LocalAdjustments: Hashable, Sendable {
    var exposure = 0.0       // EV -4…4
    var contrast = 0.0       // -1…1
    var highlights = 0.0     // -1…1
    var shadows = 0.0        // -1…1
    var whites = 0.0         // -1…1
    var blacks = 0.0         // -1…1
    var temperature = 0.0    // -3000…3000 K
    var tint = 0.0           // -100…100
    var hue = 0.0            // -180…180 degrees
    var saturation = 0.0     // -1…1
    var vibrance = 0.0       // -1…1
    var texture = 0.0        // -1…1 (negative smooths fine detail, e.g. skin)
    var clarity = 0.0        // -1…1
    var dehaze = 0.0         // -1…1
    var sharpness = 0.0      // -1…1 (negative = soften)
    var noise = 0.0          // 0…1 noise reduction

    var isIdentity: Bool { self == LocalAdjustments() }

    nonisolated(unsafe) static let fields: [(key: String, path: WritableKeyPath<LocalAdjustments, Double>)] = [
        ("exposure", \.exposure), ("contrast", \.contrast), ("highlights", \.highlights), ("shadows", \.shadows),
        ("whites", \.whites), ("blacks", \.blacks), ("temperature", \.temperature), ("tint", \.tint), ("hue", \.hue),
        ("saturation", \.saturation), ("vibrance", \.vibrance), ("texture", \.texture), ("clarity", \.clarity),
        ("dehaze", \.dehaze), ("sharpness", \.sharpness), ("noise", \.noise),
    ]
}

struct Mask: Hashable, Sendable, Identifiable {
    var id = UUID()
    var name: String
    var parts: [MaskPart]
    var adjust = LocalAdjustments()
    var invert = false
    /// Extra softening of the whole mask's edge, 0…1.
    var feather = 0.0
    /// Strength of the whole mask, 0…1.
    var amount = 1.0
    var enabled = true
}

/// Which inpainting engine fills an erase.
enum FillEngine: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto = "Automatic", ai = "LaMa (AI)", builtIn = "Built-in"
    var id: String { rawValue }
}

/// One Magic Eraser removal: a selection (built like a mask) that gets filled in.
struct EraseOp: Hashable, Sendable, Identifiable {
    var id = UUID()
    var name: String
    var parts: [MaskPart]
    /// Grows the selection before filling, 0…1 (covers halos and shadows at the edge).
    var grow = 0.3
    var engine = FillEngine.auto
    var enabled = true
}

/// Background blur from a depth map.
struct LensBlur: Hashable, Sendable {
    /// 0…1 → up to ~1.5% of the long side.
    var amount = 0.5
    /// What stays sharp: nil = the main subject.
    var focus: NPoint?
    /// How much depth around the focus stays sharp, 0…1.
    var range = 0.12
    /// Keep the detected subject sharp even where depth is unsure (hair, edges).
    var protectSubject = true
    var enabled = true
}

// MARK: Codable — every field optional so older and newer libraries keep loading.

private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

extension LocalAdjustments: Codable {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        self.init()
        for f in Self.fields {
            if let v = try? c.decodeIfPresent(Double.self, forKey: AnyKey(f.key)) { self[keyPath: f.path] = v }
        }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        for f in Self.fields where self[keyPath: f.path] != 0 { try c.encode(self[keyPath: f.path], forKey: AnyKey(f.key)) }
    }
}

extension MaskPart: Codable {
    private enum K: String, CodingKey { case id, shape, mode, invert }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        shape = try c.decode(MaskShape.self, forKey: .shape)
        mode = (try? c.decodeIfPresent(PartMode.self, forKey: .mode)) ?? .add
        invert = (try? c.decodeIfPresent(Bool.self, forKey: .invert)) ?? false
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(id, forKey: .id)
        try c.encode(shape, forKey: .shape)
        try c.encode(mode, forKey: .mode)
        if invert { try c.encode(invert, forKey: .invert) }
    }
}

/// Decodes an array element by element, skipping any it can't read (e.g. a part type from a newer version).
private struct Lossy<T: Decodable>: Decodable {
    let items: [T]
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        var out: [T] = []
        while !c.isAtEnd {
            if let v = try? c.decode(T.self) { out.append(v) } else { _ = try? c.decode(Skip.self) }
        }
        items = out
    }
    private struct Skip: Decodable {}
}

extension KeyedDecodingContainer {
    func lossy<T: Decodable>(_ t: [T].Type, _ k: Key) -> [T] {
        ((try? decodeIfPresent(Lossy<T>.self, forKey: k)) ?? nil)?.items ?? []
    }
}

extension Mask: Codable {
    private enum K: String, CodingKey { case id, name, parts, adjust, invert, feather, amount, enabled }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Mask"
        parts = c.lossy([MaskPart].self, .parts)
        adjust = (try? c.decodeIfPresent(LocalAdjustments.self, forKey: .adjust)) ?? LocalAdjustments()
        invert = (try? c.decodeIfPresent(Bool.self, forKey: .invert)) ?? false
        feather = (try? c.decodeIfPresent(Double.self, forKey: .feather)) ?? 0
        amount = (try? c.decodeIfPresent(Double.self, forKey: .amount)) ?? 1
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(id, forKey: .id); try c.encode(name, forKey: .name); try c.encode(parts, forKey: .parts)
        try c.encode(adjust, forKey: .adjust); try c.encode(invert, forKey: .invert); try c.encode(feather, forKey: .feather)
        try c.encode(amount, forKey: .amount); try c.encode(enabled, forKey: .enabled)
    }
}

extension EraseOp: Codable {
    private enum K: String, CodingKey { case id, name, parts, grow, engine, enabled }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Erase"
        parts = c.lossy([MaskPart].self, .parts)
        grow = (try? c.decodeIfPresent(Double.self, forKey: .grow)) ?? 0.3
        engine = (try? c.decodeIfPresent(FillEngine.self, forKey: .engine)) ?? .auto
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(id, forKey: .id); try c.encode(name, forKey: .name); try c.encode(parts, forKey: .parts)
        try c.encode(grow, forKey: .grow); try c.encode(engine, forKey: .engine); try c.encode(enabled, forKey: .enabled)
    }
}

extension LensBlur: Codable {
    private enum K: String, CodingKey { case amount, focus, range, protectSubject, enabled }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        amount = (try? c.decodeIfPresent(Double.self, forKey: .amount)) ?? 0.5
        focus = try? c.decodeIfPresent(NPoint.self, forKey: .focus)
        range = (try? c.decodeIfPresent(Double.self, forKey: .range)) ?? 0.12
        protectSubject = (try? c.decodeIfPresent(Bool.self, forKey: .protectSubject)) ?? true
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(amount, forKey: .amount); try c.encodeIfPresent(focus, forKey: .focus); try c.encode(range, forKey: .range)
        try c.encode(protectSubject, forKey: .protectSubject); try c.encode(enabled, forKey: .enabled)
    }
}

// MARK: - Frame mapping (photo frame ↔ the straightened, cropped output)

/// Maps between the photo's own frame (where masks live) and the displayed output, using exactly
/// the geometry `Develop.geometry` applies. Both sides normalized 0…1, top-left origin.
struct FrameMap: Sendable {
    let width: Double, height: Double
    let angle: Double
    let crop: CropRect

    init(source: CGSize, adjustments a: Adjustments, applyCrop: Bool = true) {
        width = max(1, source.width); height = max(1, source.height)
        angle = a.angle
        crop = applyCrop ? (a.crop ?? .full) : .full
    }

    private var rotation: CGAffineTransform {
        let rad = -angle * .pi / 180
        return CGAffineTransform(translationX: width / 2, y: height / 2).rotated(by: rad).translatedBy(x: -width / 2, y: -height / 2)
    }
    private var inscribed: CGRect {
        let k = angle == 0 ? 1 : Develop.inscribedScale(width: width, height: height, degrees: angle)
        let w = width * k, h = height * k
        return CGRect(x: width / 2 - w / 2, y: height / 2 - h / 2, width: w, height: h)
    }

    /// Output pixels per source pixel (for brush sizes on screen).
    var outputWidthInSourcePixels: Double { inscribed.width * crop.w }

    func toOutput(_ p: NPoint) -> NPoint {
        let ci = CGPoint(x: p.x * width, y: (1 - p.y) * height).applying(rotation)
        let r = inscribed
        let u = (ci.x - r.minX) / r.width, v = 1 - (ci.y - r.minY) / r.height
        return NPoint((u - crop.x) / crop.w, (v - crop.y) / crop.h)
    }

    func toSource(_ p: NPoint) -> NPoint {
        let u = crop.x + p.x * crop.w, v = crop.y + p.y * crop.h
        let r = inscribed
        let ci = CGPoint(x: r.minX + u * r.width, y: r.minY + (1 - v) * r.height).applying(rotation.inverted())
        return NPoint(ci.x / width, 1 - ci.y / height)
    }
}

// MARK: - Rendering masks

/// Where AI masks come from: the file the render uses, and whether it's decoded as RAW.
struct MaskSource: Hashable, Sendable {
    let url: URL
    let raw: Bool
}

/// What a mask is rendered against.
struct MaskContext {
    let source: MaskSource
    /// The render's pixel frame (before straighten/crop).
    let extent: CGRect
    /// The image colour and luminance ranges are measured on (after global edits).
    let basis: CIImage
    /// False while a slider is moving: AI masks then come only from the cache.
    let allowCompute: Bool
    /// Area removed by Magic Eraser. AI masks are found on the original photo, so they leave this out:
    /// an erased person is no longer the subject (and counts as background).
    var erased: CIImage? = nil
}

enum MaskRenderer {
    /// Grey mask (0…1 in every channel, opaque) over `ctx.extent`, or nil if it covers nothing.
    static func image(_ m: Mask, _ ctx: MaskContext) -> CIImage? {
        guard var img = combine(m.parts, ctx) else { return nil }
        if m.invert { img = invert(img) }
        if m.feather > 0 {
            let r = m.feather * 0.04 * longSide(ctx.extent)
            img = img.clampedToExtent().applyingGaussianBlur(sigma: r / 2).cropped(to: ctx.extent)
        }
        if m.amount < 1 { img = scale(img, by: max(0, m.amount)) }
        return img
    }

    /// The parts combined in order (the first one is always added).
    static func combine(_ parts: [MaskPart], _ ctx: MaskContext) -> CIImage? {
        var acc: CIImage?
        for (i, p) in parts.enumerated() {
            // A part that can't render (e.g. its model isn't installed) counts as empty.
            var m = part(p.shape, ctx)
            if p.invert { m = m.map(invert) ?? full(ctx.extent) }
            let mode = i == 0 ? .add : p.mode
            guard let m else {
                if mode == .intersect { acc = nil }
                continue
            }
            guard let a = acc else {
                if mode == .add { acc = m }   // subtracting from / intersecting with nothing leaves nothing
                continue
            }
            switch mode {
            case .add: acc = m.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: a])
            case .subtract: acc = invert(m).applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: a])
            case .intersect: acc = m.applyingFilter("CIMinimumCompositing", parameters: [kCIInputBackgroundImageKey: a])
            }
        }
        return acc?.cropped(to: ctx.extent)
    }

    static func part(_ s: MaskShape, _ ctx: MaskContext) -> CIImage? {
        let e = ctx.extent
        func px(_ p: NPoint) -> CGPoint { CGPoint(x: e.minX + p.x * e.width, y: e.minY + (1 - p.y) * e.height) }
        switch s {
        case .brush(let strokes):
            guard let cg = BrushRaster.image(strokes, aspect: e.width / max(1, e.height)) else { return nil }
            return fit(cg, to: e)
        case .linear(let g):
            let f = CIFilter.smoothLinearGradient()
            f.point0 = px(g.start); f.point1 = px(g.end)
            f.color0 = .white; f.color1 = .black
            return f.outputImage?.cropped(to: e)
        case .radial(let g):
            let L = longSide(e)
            let rx = max(1, g.rx * L), ry = max(1, g.ry * L)
            let f = CIFilter.radialGradient()
            f.center = .zero
            f.radius0 = Float(rx * (1 - max(0.02, min(1, g.feather))))
            f.radius1 = Float(rx)
            f.color0 = .white; f.color1 = .black
            let c = px(g.center)
            let t = CGAffineTransform(scaleX: 1, y: ry / rx)
                .concatenating(CGAffineTransform(rotationAngle: g.angle * .pi / 180))
                .concatenating(CGAffineTransform(translationX: c.x, y: c.y))
            return f.outputImage?.transformed(by: t).cropped(to: e)
        case .color(let c):
            return RangeCube.color(ctx.basis, lab: c.lab, range: c.range)?.cropped(to: e)
        case .luminance(let r):
            return RangeCube.luminance(ctx.basis, r)?.cropped(to: e)
        case .depth(let r):
            guard let d = AIMasks.depth(ctx.source, allowCompute: ctx.allowCompute) else { return nil }
            return RangeCube.band(fit(d, to: e), r)?.cropped(to: e)
        case .subject, .person, .object:
            guard let cg = AIMasks.mask(s, ctx.source, allowCompute: ctx.allowCompute) else { return nil }
            let m = fit(cg, to: e)
            guard let gone = ctx.erased else { return m }
            return invert(gone).applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: m]).cropped(to: e)
        }
    }

    // MARK: Helpers

    static func longSide(_ r: CGRect) -> Double { Double(max(r.width, r.height)) }

    /// A grey bitmap stretched over `r`, read as plain numbers (no colour management).
    static func fit(_ cg: CGImage, to r: CGRect) -> CIImage {
        let img = CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
        let t = CGAffineTransform(scaleX: r.width / CGFloat(cg.width), y: r.height / CGFloat(cg.height))
            .concatenating(CGAffineTransform(translationX: r.minX, y: r.minY))
        return img.samplingLinear().transformed(by: t).clampedToExtent().cropped(to: r)
    }
    static func fit(_ img: CIImage, to r: CGRect) -> CIImage {
        let e = img.extent
        let t = CGAffineTransform(translationX: -e.minX, y: -e.minY)
            .concatenating(CGAffineTransform(scaleX: r.width / e.width, y: r.height / e.height))
            .concatenating(CGAffineTransform(translationX: r.minX, y: r.minY))
        return img.samplingLinear().transformed(by: t).clampedToExtent().cropped(to: r)
    }

    /// All white over `r`.
    static func full(_ r: CGRect) -> CIImage { CIImage(color: .white).cropped(to: r) }

    static func invert(_ m: CIImage) -> CIImage {
        let f = CIFilter.colorMatrix()
        f.inputImage = m
        f.rVector = CIVector(x: -1, y: 0, z: 0, w: 0)
        f.gVector = CIVector(x: 0, y: -1, z: 0, w: 0)
        f.bVector = CIVector(x: 0, y: 0, z: -1, w: 0)
        f.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        f.biasVector = CIVector(x: 1, y: 1, z: 1, w: 1)
        return f.outputImage ?? m
    }

    static func scale(_ m: CIImage, by k: Double) -> CIImage {
        let f = CIFilter.colorMatrix()
        f.inputImage = m
        f.rVector = CIVector(x: k, y: 0, z: 0, w: 0)
        f.gVector = CIVector(x: 0, y: k, z: 0, w: 0)
        f.bVector = CIVector(x: 0, y: 0, z: k, w: 0)
        f.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        f.biasVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        return f.outputImage ?? m
    }

    /// Applies every enabled mask's local adjustments, each through its own mask.
    static func applyMasks(_ input: CIImage, _ masks: [Mask], source: MaskSource, allowCompute: Bool, erased: CIImage? = nil) -> CIImage {
        let active = masks.filter { $0.enabled && !$0.adjust.isIdentity && !$0.parts.isEmpty }
        guard !active.isEmpty else { return input }
        let e = input.extent
        let ctx = MaskContext(source: source, extent: e, basis: input, allowCompute: allowCompute, erased: erased)
        var img = input
        for m in active {
            guard let mask = image(m, ctx) else { continue }
            let adjusted = LocalEdit.apply(img, m.adjust)
            img = adjusted.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: img, kCIInputMaskImageKey: mask])
                .cropped(to: e)
        }
        return img
    }
}

// MARK: - Brush raster

/// Rasterizes strokes as feathered dabs into a grey bitmap (long side ≤ 2048), cached.
enum BrushRaster {
    nonisolated(unsafe) private static let cache: NSCache<NSString, CGImage> = { let c = NSCache<NSString, CGImage>(); c.countLimit = 24; return c }()

    static func image(_ strokes: [BrushStroke], aspect: Double) -> CGImage? {
        guard !strokes.isEmpty else { return nil }
        let long = 2048.0
        let w = Int(aspect >= 1 ? long : long * aspect), h = Int(aspect >= 1 ? long / aspect : long)
        let key = "\(strokes.hashValue)-\(w)x\(h)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let L = Double(max(w, h))
        for s in strokes {
            let r = max(0.5, s.radius * L)
            let value: CGFloat = s.erase ? 0 : 1
            let flow = CGFloat(min(1, max(0.01, s.flow)))
            let hard = 1 - min(1, max(0, s.feather))
            let gradient = CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(),
                                      colorComponents: [value, flow, value, flow, value, 0],
                                      locations: [0, CGFloat(hard * 0.98), 1], count: 3)!
            func dab(_ p: CGPoint) {
                if hard >= 0.99 {
                    ctx.setFillColor(gray: value, alpha: flow)
                    ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
                } else {
                    ctx.drawRadialGradient(gradient, startCenter: p, startRadius: 0, endCenter: p, endRadius: r, options: [])
                }
            }
            let pts = s.points.map { CGPoint(x: $0.x * Double(w), y: (1 - $0.y) * Double(h)) }
            guard let first = pts.first else { continue }
            dab(first)
            // Dabs every ~15% of the radius along the path, so soft strokes don't show beads.
            let spacing = max(0.75, r * 0.15)
            var carry = 0.0
            for i in 1..<max(1, pts.count) where pts.count > 1 {
                let a = pts[i - 1], b = pts[i]
                let d = hypot(b.x - a.x, b.y - a.y)
                guard d > 0 else { continue }
                var t = spacing - carry
                while t <= d {
                    dab(CGPoint(x: a.x + (b.x - a.x) * t / d, y: a.y + (b.y - a.y) * t / d))
                    t += spacing
                }
                carry = d - (t - spacing)
            }
        }
        guard let img = ctx.makeImage() else { return nil }
        cache.setObject(img, forKey: key)
        return img
    }
}

// MARK: - Colour / luminance / depth ranges (3D lookup tables on the encoded image)

enum RangeCube {
    private static let n = 32
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSData> = { let c = NSCache<NSString, NSData>(); c.countLimit = 16; return c }()

    private static func cube(_ key: String, _ f: (Double, Double, Double) -> Double) -> Data {
        if let hit = cache.object(forKey: key as NSString) { return hit as Data }
        var out = [Float](repeating: 0, count: n * n * n * 4)
        var i = 0
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let v = Float(min(1, max(0, f(Double(r) / Double(n - 1), Double(g) / Double(n - 1), Double(b) / Double(n - 1)))))
            out[i] = v; out[i + 1] = v; out[i + 2] = v; out[i + 3] = 1
            i += 4
        } } }
        let d = out.withUnsafeBufferPointer { Data(buffer: $0) }
        cache.setObject(d as NSData, forKey: key as NSString)
        return d
    }

    private static func apply(_ encoded: CIImage, _ data: Data) -> CIImage? {
        let f = CIFilter.colorCube()
        f.inputImage = encoded
        f.cubeDimension = Float(n)
        f.cubeData = data
        return f.outputImage
    }

    static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - a) / max(1e-6, b - a)))
        return t * t * (3 - 2 * t)
    }

    /// 1 inside [low, high], easing to 0 over `smooth` on each side.
    static func bandValue(_ x: Double, _ r: RangeShape) -> Double {
        let s = max(0.005, r.smooth)
        return smoothstep(r.low - s, r.low, x) * (1 - smoothstep(r.high, r.high + s, x))
    }

    static func luminance(_ basis: CIImage, _ r: RangeShape) -> CIImage? {
        let data = cube("L\(r.low)-\(r.high)-\(r.smooth)") { R, G, B in bandValue(0.2126 * R + 0.7152 * G + 0.0722 * B, r) }
        return apply(basis.applyingFilter("CILinearToSRGBToneCurve"), data)
    }

    /// A grey image (e.g. depth) mapped through a band.
    static func band(_ grey: CIImage, _ r: RangeShape) -> CIImage? {
        let data = cube("B\(r.low)-\(r.high)-\(r.smooth)") { R, _, _ in bandValue(R, r) }
        return apply(grey, data)
    }

    static func color(_ basis: CIImage, lab: [Double], range: Double) -> CIImage? {
        guard lab.count == 3 else { return nil }
        let tol = 6 + 44 * min(1, max(0, range))
        let data = cube("C\(lab)-\(range)") { R, G, B in
            let l = Lab.from(r: R, g: G, b: B)
            let d = sqrt(pow((l[0] - lab[0]) * 0.5, 2) + pow(l[1] - lab[1], 2) + pow(l[2] - lab[2], 2))
            return 1 - smoothstep(tol * 0.45, tol, d)
        }
        return apply(basis.applyingFilter("CILinearToSRGBToneCurve"), data)
    }
}

enum Lab {
    /// sRGB-encoded 0…1 → CIE L*a*b* (D65).
    static func from(r: Double, g: Double, b: Double) -> [Double] {
        func lin(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let R = lin(r), G = lin(g), B = lin(b)
        let x = (0.4124 * R + 0.3576 * G + 0.1805 * B) / 0.95047
        let y = 0.2126 * R + 0.7152 * G + 0.0722 * B
        let z = (0.0193 * R + 0.1192 * G + 0.9505 * B) / 1.08883
        func f(_ t: Double) -> Double { t > 0.008856 ? cbrt(t) : 7.787 * t + 16 / 116 }
        let fx = f(x), fy = f(y), fz = f(z)
        return [116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz)]
    }
}

// MARK: - Local adjustments

enum LocalEdit {
    static func apply(_ input: CIImage, _ a: LocalAdjustments) -> CIImage {
        let e = input.extent
        let px = MaskRenderer.longSide(e) / 6000   // radii are tuned at 24 MP
        var img = input
        if a.temperature != 0 || a.tint != 0 {
            let f = CIFilter.temperatureAndTint()
            f.inputImage = img
            f.neutral = CIVector(x: 6500, y: 0)
            f.targetNeutral = CIVector(x: 6500 - a.temperature, y: -a.tint)
            img = f.outputImage ?? img
        }
        if a.exposure != 0 { img = img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: a.exposure]) }
        if a.contrast != 0 || a.dehaze > 0 {
            let f = CIFilter.colorCurves()
            f.inputImage = img
            f.curvesData = ToneMath.contrastLUT(1 + a.contrast * 0.5 + max(0, a.dehaze) * 0.25)
            f.curvesDomain = CIVector(x: 0, y: 1)
            f.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
            img = f.outputImage ?? img
        }
        if a.highlights < 0 || a.shadows != 0 {
            let f = CIFilter.highlightShadowAdjust()
            f.inputImage = img.clampedToExtent()
            f.highlightAmount = Float(1 + min(0, a.highlights))
            f.shadowAmount = Float(a.shadows)
            img = (f.outputImage ?? img).cropped(to: e)
        }
        var tone = Adjustments()
        tone.highlights = max(0, a.highlights)
        tone.whites = a.whites
        tone.blacks = a.blacks - max(0, a.dehaze) * 0.45
        if ToneCurve.isActive(tone) {
            let f = CIFilter.colorCurves()
            f.inputImage = img
            f.curvesData = ToneCurve.lut(tone)
            f.curvesDomain = CIVector(x: 0, y: 1)
            f.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
            img = f.outputImage ?? img
        }
        if a.dehaze < 0 {
            // Haze: lift toward a pale veil and soften contrast.
            let k = -a.dehaze * 0.35
            let f = CIFilter.colorMatrix()
            f.inputImage = img
            f.rVector = CIVector(x: 1 - k, y: 0, z: 0, w: 0)
            f.gVector = CIVector(x: 0, y: 1 - k, z: 0, w: 0)
            f.bVector = CIVector(x: 0, y: 0, z: 1 - k, w: 0)
            f.biasVector = CIVector(x: 0.45 * k, y: 0.47 * k, z: 0.5 * k, w: 0)
            img = f.outputImage ?? img
        }
        let vib = a.vibrance + max(0, a.dehaze) * 0.3
        if vib != 0 {
            let f = CIFilter.vibrance()
            f.inputImage = img
            f.amount = Float(vib)
            img = f.outputImage ?? img
        }
        if a.saturation != 0 {
            let f = CIFilter.colorControls()
            f.inputImage = img
            f.saturation = Float(1 + a.saturation)
            img = f.outputImage ?? img
        }
        if a.hue != 0 {
            let f = CIFilter.hueAdjust()
            f.inputImage = img
            f.angle = Float(a.hue * .pi / 180)
            img = f.outputImage ?? img
        }
        if a.texture != 0 { img = detail(img, a.texture, radius: max(0.8, 3 * px), boost: 0.9, soften: 0.85) }
        if a.clarity != 0 { img = detail(img, a.clarity, radius: max(4, 45 * px), boost: 0.45, soften: 0.6) }
        if a.sharpness > 0 {
            let f = CIFilter.sharpenLuminance()
            f.inputImage = img.clampedToExtent()
            f.sharpness = Float(a.sharpness * 1.2)
            f.radius = Float(max(0.8, 1.6 * px))
            img = (f.outputImage ?? img).cropped(to: e)
        } else if a.sharpness < 0 {
            img = blend(img, toward: img.clampedToExtent().applyingGaussianBlur(sigma: max(0.6, 4 * px)).cropped(to: e), -a.sharpness)
        }
        if a.noise > 0 {
            let f = CIFilter.noiseReduction()
            f.inputImage = img.clampedToExtent()
            f.noiseLevel = Float(0.02 + 0.07 * a.noise)
            f.sharpness = 0.4
            img = (f.outputImage ?? img).cropped(to: e)
        }
        return img.cropped(to: e)
    }

    /// Positive: boost detail at `radius` (unsharp mask). Negative: blend toward a blur at that radius.
    private static func detail(_ img: CIImage, _ k: Double, radius: Double, boost: Double, soften: Double) -> CIImage {
        let e = img.extent
        if k > 0 {
            let f = CIFilter.unsharpMask()
            f.inputImage = img.clampedToExtent()
            f.radius = Float(radius)
            f.intensity = Float(k * boost)
            return (f.outputImage ?? img).cropped(to: e)
        }
        let blurred = img.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: e)
        return blend(img, toward: blurred, -k * soften)
    }

    /// img·(1−t) + other·t.
    private static func blend(_ img: CIImage, toward other: CIImage, _ t: Double) -> CIImage {
        let w = min(1, max(0, t))
        let f = CIFilter.colorMatrix()
        f.inputImage = other
        f.rVector = CIVector(x: 1, y: 0, z: 0, w: 0)
        f.gVector = CIVector(x: 0, y: 1, z: 0, w: 0)
        f.bVector = CIVector(x: 0, y: 0, z: 1, w: 0)
        f.aVector = CIVector(x: 0, y: 0, z: 0, w: w)
        guard let faded = f.outputImage else { return img }
        // Source-over: other·t + img·(1−t).
        return faded.composited(over: img).cropped(to: img.extent)
    }
}

// MARK: - Overlay (the O key)

extension MaskRenderer {
    /// Tints the area a mask (or erase selection) covers, so you can see exactly what it selects.
    static func overlay(_ img: CIImage, _ o: Develop.Overlay, _ adj: Adjustments, source: MaskSource, allowCompute: Bool,
                        erased: CIImage? = nil) -> CIImage {
        let e = img.extent
        var ctx = MaskContext(source: source, extent: e, basis: img, allowCompute: allowCompute)
        if case .mask = o.target { ctx.erased = erased }
        let sel: CIImage?
        switch o.target {
        case .mask(let id):
            sel = adj.masks.first(where: { $0.id == id }).flatMap { m in
                var m = m; m.amount = 1   // show the full area even at a low amount
                return image(m, ctx)
            }
        case .erase(let id):
            sel = adj.erases.first(where: { $0.id == id }).flatMap { Eraser.selection($0, ctx) }
        }
        guard let sel else { return img }
        let tint = CIImage(color: CIColor(red: 1, green: 0.1, blue: 0.15)).cropped(to: e)
        return tint.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: img,
                                                                    kCIInputMaskImageKey: scale(sel, by: 0.55)])
            .cropped(to: e)
    }
}
