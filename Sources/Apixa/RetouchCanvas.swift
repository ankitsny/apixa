import SwiftUI
import AppKit

/// The photo with the active mask / eraser / focus tool on top. Like the crop tool, the picture is
/// fitted to the pane; every point is converted to the photo's own frame through `FrameMap`, so masks
/// stay put when you later crop or straighten.
struct RetouchCanvas: View {
    @Environment(LibraryStore.self) private var store
    let image: NSImage
    @Bindable var asset: PhotoAsset
    let sourceSize: CGSize
    let rendered: CGImage?

    @AppStorage("brushSize") private var brushSize = 0.03
    @AppStorage("brushFeather") private var brushFeather = 0.6
    @AppStorage("brushFlow") private var brushFlow = 1.0

    @ViewState private var stroke: [CGPoint] = []
    @ViewState private var strokeErase = false
    @ViewState private var dragStart: CGPoint?
    @ViewState private var dragNow: CGPoint?
    @ViewState private var hover: CGPoint?

    var body: some View {
        GeometryReader { geo in
            let avail = CGRect(origin: .zero, size: geo.size).insetBy(dx: 24, dy: 24).offsetBy(dx: 0, dy: 22)
            let ia = image.size.width / max(1, image.size.height)
            let fw = min(avail.width, (avail.height - 22) * ia), fh = fw / ia
            let frame = CGRect(x: avail.midX - fw / 2, y: avail.midY - fh / 2 - 11, width: fw, height: fh)
            let map = FrameMap(source: sourceSize, adjustments: asset.adjustments)
            ZStack(alignment: .topLeading) {
                Image(nsImage: image).resizable().allowedDynamicRange(.high)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                shapes(frame, map).allowsHitTesting(false)
                Color.clear.contentShape(Rectangle())
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                    .gesture(drag(frame, map))
                    .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in
                        if case .active(let p) = phase { hover = p } else { hover = nil }
                    }
                if let s = store.retouch {
                    toolbar(s).frame(maxWidth: .infinity).padding(.top, 8)
                }
            }
            .coordinateSpace(.named(Self.space))
        }
    }

    /// Gestures and hover report points in the canvas's own space, the same one `frame` is in.
    private static let space = "retouchCanvas"

    // MARK: Toolbar

    private func toolbar(_ s: RetouchSession) -> some View {
        HStack(spacing: 10) {
            Label(title(s), systemImage: symbol(s.tool)).font(.callout.bold())
            if s.tool == .brush {
                Divider().frame(height: 16)
                Text("Size").font(.caption)
                Slider(value: Binding(get: { sqrt(brushSize) }, set: { brushSize = $0 * $0 }),
                       in: sqrt(BrushSettings.sizeRange.lowerBound)...sqrt(BrushSettings.sizeRange.upperBound))
                    .frame(width: 90)
                Text("Feather").font(.caption)
                Slider(value: $brushFeather, in: 0...1).frame(width: 70)
                Text("Flow").font(.caption)
                Slider(value: $brushFlow, in: 0.05...1).frame(width: 70)
                Button("Smaller") { brushSize = max(BrushSettings.sizeRange.lowerBound, brushSize / 1.25) }
                    .keyboardShortcut("[", modifiers: []).hidden().frame(width: 0)
                Button("Larger") { brushSize = min(BrushSettings.sizeRange.upperBound, brushSize * 1.25) }
                    .keyboardShortcut("]", modifiers: []).hidden().frame(width: 0)
            }
            if s.tool == .object, case .object(let p)? = store.sessionPart(asset)?.shape {
                Divider().frame(height: 16)
                Text("\(p.points.count) click\(p.points.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                Button("Undo Click") { removeLastClick() }.controlSize(.small).disabled(p.points.isEmpty)
            }
            Text(s.tool.hint).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Button("Done") { store.retouch = nil }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent).controlSize(.small)
            Button("Close") { store.retouch = nil }.keyboardShortcut(.cancelAction).hidden().frame(width: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .fixedSize()
    }

    private func title(_ s: RetouchSession) -> String {
        let mode = s.mode == .add ? "" : " · \(s.mode.rawValue)"
        switch s.target {
        case .mask(let id): return (store.mask(asset, id)?.name ?? "Mask") + " · " + s.tool.title + mode
        case .erase(let id): return (store.erase(asset, id)?.name ?? "Erase") + " · " + s.tool.title + mode
        case .lensFocus: return "Lens Blur · " + s.tool.title
        }
    }

    private func symbol(_ t: RetouchSession.Tool) -> String {
        switch t {
        case .brush: "paintbrush.pointed"
        case .linear: "square.split.1x2"
        case .radial: "circle.dashed"
        case .object: "cursorarrow.click.2"
        case .color: "eyedropper"
        case .focus: "scope"
        }
    }

    private func removeLastClick() {
        guard case .object(var p)? = store.sessionPart(asset)?.shape, !p.points.isEmpty else { return }
        p.points.removeLast(); p.positive.removeLast()
        store.setSessionShape(asset, .object(p), name: "Undo Click")
    }

    // MARK: Coordinates

    /// View point → normalized output point (top-left origin).
    private func norm(_ p: CGPoint, _ f: CGRect) -> NPoint {
        NPoint(min(1, max(0, (p.x - f.minX) / f.width)), min(1, max(0, (p.y - f.minY) / f.height)))
    }
    private func view(_ n: NPoint, _ f: CGRect) -> CGPoint { CGPoint(x: f.minX + n.x * f.width, y: f.minY + n.y * f.height) }
    /// Screen points per source pixel.
    private func screenPerSource(_ f: CGRect, _ map: FrameMap) -> Double { f.width / max(1, map.outputWidthInSourcePixels) }
    private var sourceLong: Double { max(sourceSize.width, sourceSize.height) }

    // MARK: Gestures

    private func drag(_ f: CGRect, _ map: FrameMap) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { g in
                let loc = g.location
                if dragStart == nil {
                    dragStart = g.startLocation
                    strokeErase = NSEvent.modifierFlags.contains(.option)
                    stroke = [dragStart!]
                }
                dragNow = loc
                hover = loc
                if store.retouch?.tool == .brush, let last = stroke.last, hypot(loc.x - last.x, loc.y - last.y) >= 1.5 {
                    stroke.append(loc)
                }
            }
            .onEnded { g in
                let start = dragStart ?? g.startLocation
                let end = g.location
                finish(start: start, end: end, f, map)
                dragStart = nil; dragNow = nil; stroke = []
            }
    }

    private func finish(start: CGPoint, end: CGPoint, _ f: CGRect, _ map: FrameMap) {
        guard let s = store.retouch else { return }
        let option = NSEvent.modifierFlags.contains(.option), shift = NSEvent.modifierFlags.contains(.shift)
        let a = map.toSource(norm(start, f)), b = map.toSource(norm(end, f))
        let moved = hypot(end.x - start.x, end.y - start.y) > 4
        switch s.tool {
        case .brush:
            let pts = (stroke.count > 1 ? stroke : [start]).map { map.toSource(norm($0, f)) }
            store.addStroke(asset, BrushStroke(points: pts, radius: brushSize, feather: brushFeather, flow: brushFlow, erase: strokeErase))
        case .linear:
            guard moved else { return }
            store.setSessionShape(asset, .linear(LinearShape(start: a, end: b)), name: "Linear Gradient")
        case .radial:
            guard moved else { return }
            // Radii in source pixels / long side; the ellipse is drawn upright on screen.
            let k = 1 / screenPerSource(f, map) / sourceLong
            var rx = abs(end.x - start.x) * k, ry = abs(end.y - start.y) * k
            if shift || rx < 0.002 || ry < 0.002 { rx = max(rx, ry); ry = rx }
            var feather = 0.5
            if case .radial(let old)? = store.sessionPart(asset)?.shape { feather = old.feather }
            store.setSessionShape(asset, .radial(RadialShape(center: a, rx: rx, ry: ry, angle: asset.adjustments.angle, feather: feather)),
                                  name: "Radial Gradient")
        case .object:
            guard !moved else { return }
            store.addObjectPoint(asset, a, positive: !option)
        case .color:
            guard !moved, let lab = sampleLab(norm(end, f)) else { return }
            var range = 0.3
            if case .color(let old)? = store.sessionPart(asset)?.shape { range = old.range }
            store.setSessionShape(asset, .color(ColorRangeShape(sample: a, lab: lab, range: range)), name: "Pick Colour")
        case .focus:
            guard !moved else { return }
            store.setLensBlur(asset, "Lens Blur Focus") { $0.focus = a; $0.enabled = true }
            store.retouch = nil
        }
    }

    /// Lab colour of the displayed photo at a point.
    private func sampleLab(_ n: NPoint) -> [Double]? {
        guard let cg = rendered else { return nil }
        let x = Int(n.x * Double(cg.width - 1)), y = Int(n.y * Double(cg.height - 1))
        let r = CGRect(x: max(0, x - 2), y: max(0, y - 2), width: 5, height: 5)
        guard let crop = cg.cropping(to: r) else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Lab.from(r: Double(px[0]) / 255, g: Double(px[1]) / 255, b: Double(px[2]) / 255)
    }

    // MARK: Drawing

    @ViewBuilder
    private func shapes(_ f: CGRect, _ map: FrameMap) -> some View {
        let part = store.sessionPart(asset)
        let tool = store.retouch?.tool
        ZStack(alignment: .topLeading) {
            // Existing gradient / object clicks for the part being edited.
            switch part?.shape {
            case .linear(let g)?:
                linearGuides(view(map.toOutput(g.start), f), view(map.toOutput(g.end), f))
            case .radial(let g)?:
                let c = view(map.toOutput(g.center), f)
                let k = screenPerSource(f, map) * sourceLong
                Ellipse().stroke(.white, lineWidth: 1.5).shadow(radius: 1)
                    .frame(width: g.rx * k * 2, height: g.ry * k * 2)
                    .position(c)
                Ellipse().stroke(.white.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .frame(width: g.rx * k * 2 * (1 - g.feather), height: g.ry * k * 2 * (1 - g.feather))
                    .position(c)
            case .object(let p)?:
                ForEach(Array(p.points.enumerated()), id: \.offset) { i, pt in
                    Circle().fill(p.positive[i] ? Color.green : Color.red)
                        .overlay(Circle().stroke(.white, lineWidth: 1.5))
                        .overlay(Image(systemName: p.positive[i] ? "plus" : "minus").font(.system(size: 8, weight: .bold)).foregroundStyle(.white))
                        .frame(width: 14, height: 14)
                        .position(view(map.toOutput(pt), f))
                }
            case .color(let c)?:
                Image(systemName: "eyedropper").foregroundStyle(.white).shadow(radius: 2)
                    .position(view(map.toOutput(c.sample), f))
            default:
                EmptyView()
            }
            if case .lensFocus? = store.retouch?.target, let p = asset.adjustments.lensBlur?.focus {
                Image(systemName: "scope").font(.title2).foregroundStyle(.yellow).shadow(radius: 2)
                    .position(view(map.toOutput(p), f))
            }
            // The gesture in progress.
            if let a = dragStart, let b = dragNow {
                switch tool {
                case .linear?: linearGuides(a, b)
                case .radial?:
                    let w = abs(b.x - a.x) * 2, h = abs(b.y - a.y) * 2
                    let shift = NSEvent.modifierFlags.contains(.shift)
                    Ellipse().stroke(.white, lineWidth: 1.5)
                        .frame(width: shift ? max(w, h) : w, height: shift ? max(w, h) : h).position(a)
                default: EmptyView()
                }
            }
            if tool == .brush {
                let r = brushSize * sourceLong * screenPerSource(f, map)
                if stroke.count > 1 {
                    Path { p in p.addLines(stroke) }
                        .stroke((strokeErase ? Color.blue : Color.red).opacity(0.35 * brushFlow + 0.15),
                                style: StrokeStyle(lineWidth: r * 2, lineCap: .round, lineJoin: .round))
                }
                if let h = hover, f.insetBy(dx: -r, dy: -r).contains(h) {
                    Circle().stroke(.white, lineWidth: 1).shadow(color: .black, radius: 1)
                        .frame(width: r * 2, height: r * 2).position(h)
                    Circle().stroke(.white.opacity(0.5), lineWidth: 1)
                        .frame(width: r * 2 * (1 - brushFeather * 0.9), height: r * 2 * (1 - brushFeather * 0.9)).position(h)
                }
            }
        }
    }

    private func linearGuides(_ a: CGPoint, _ b: CGPoint) -> some View {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = max(1, hypot(dx, dy))
        let nx = -dy / len * 2000, ny = dx / len * 2000
        return ZStack {
            Path { p in p.move(to: CGPoint(x: a.x - nx, y: a.y - ny)); p.addLine(to: CGPoint(x: a.x + nx, y: a.y + ny)) }
                .stroke(.white, lineWidth: 1.5)
            Path { p in p.move(to: CGPoint(x: b.x - nx, y: b.y - ny)); p.addLine(to: CGPoint(x: b.x + nx, y: b.y + ny)) }
                .stroke(.white.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            Path { p in p.move(to: a); p.addLine(to: b) }.stroke(.white.opacity(0.8), lineWidth: 1)
            Circle().fill(.white).frame(width: 8, height: 8).position(a)
        }
        .shadow(color: .black.opacity(0.6), radius: 1)
    }
}
