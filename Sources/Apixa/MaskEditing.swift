import Foundation
import CoreGraphics
import AppKit

/// The on-canvas tool in use for masks, erases and lens blur.
struct RetouchSession: Equatable {
    enum Target: Equatable {
        case mask(UUID)
        case erase(UUID)
        case lensFocus
    }
    enum Tool: String, Equatable {
        case brush, linear, radial, object, color, focus

        var title: String {
            switch self {
            case .brush: "Brush"
            case .linear: "Linear Gradient"
            case .radial: "Radial Gradient"
            case .object: "Select Object"
            case .color: "Pick Colour"
            case .focus: "Pick Focus"
            }
        }

        var hint: String {
            switch self {
            case .brush: "Paint over the area · hold ⌥ to erase · [ ] change size"
            case .linear: "Drag from where the effect is full to where it fades out"
            case .radial: "Drag from the centre outwards · hold ⇧ for a circle"
            case .object: "Click the object · ⌥-click to remove a part · add more clicks to refine"
            case .color: "Click the colour to select"
            case .focus: "Click what should stay sharp"
            }
        }
    }

    var target: Target
    var tool: Tool
    /// The part being drawn into (nil = the tool adds a new part when used).
    var partID: UUID?
    /// How a new part combines with the rest of the selection.
    var mode: PartMode = .add
}

/// Brush settings, kept across launches.
struct BrushSettings: Equatable {
    /// Radius as a fraction of the photo's long side.
    var size: Double = UserDefaults.standard.object(forKey: "brushSize") as? Double ?? 0.03 {
        didSet { UserDefaults.standard.set(size, forKey: "brushSize") }
    }
    var feather: Double = UserDefaults.standard.object(forKey: "brushFeather") as? Double ?? 0.6 {
        didSet { UserDefaults.standard.set(feather, forKey: "brushFeather") }
    }
    var flow: Double = UserDefaults.standard.object(forKey: "brushFlow") as? Double ?? 1 {
        didSet { UserDefaults.standard.set(flow, forKey: "brushFlow") }
    }
    static let sizeRange = 0.002...0.25
}

extension LibraryStore {
    // MARK: Masks

    /// One undoable edit of a photo's adjustments.
    func edit(_ a: PhotoAsset, _ name: String, _ mutate: (inout Adjustments) -> Void) {
        let old = a.adjustments
        var new = old
        mutate(&new)
        guard new != old else { return }
        a.adjustments = new
        commitAdjustments(a, from: old, name: name)
    }

    func mask(_ a: PhotoAsset, _ id: UUID?) -> Mask? {
        guard let id else { return nil }
        return a.adjustments.masks.first { $0.id == id }
    }

    func erase(_ a: PhotoAsset, _ id: UUID?) -> EraseOp? {
        guard let id else { return nil }
        return a.adjustments.erases.first { $0.id == id }
    }

    /// Adds a mask made of one part. Drawn parts open their tool on the canvas right away.
    func addMask(_ a: PhotoAsset, _ shape: MaskShape, invert: Bool = false, name: String? = nil) {
        let part = MaskPart(shape: shape, invert: invert)
        let n = a.adjustments.masks.count + 1
        let m = Mask(name: name ?? (invert ? "Background" : shape.title) + (n > 1 ? " \(n)" : ""), parts: [part])
        edit(a, "Add Mask") { $0.masks.append(m) }
        selectedMaskID = m.id
        selectedEraseID = nil
        if let tool = Self.tool(for: shape) {
            retouch = RetouchSession(target: .mask(m.id), tool: tool, partID: part.id)
        }
    }

    /// Adds a part to a mask (plus, minus or intersect).
    func addPart(_ a: PhotoAsset, mask id: UUID, _ shape: MaskShape, mode: PartMode) {
        let part = MaskPart(shape: shape, mode: mode)
        edit(a, "\(mode.rawValue) \(shape.title)") { adj in
            if let i = adj.masks.firstIndex(where: { $0.id == id }) { adj.masks[i].parts.append(part) }
        }
        if let tool = Self.tool(for: shape) {
            retouch = RetouchSession(target: .mask(id), tool: tool, partID: part.id, mode: mode)
        }
    }

    func updateMask(_ a: PhotoAsset, _ id: UUID, _ name: String, _ f: (inout Mask) -> Void) {
        edit(a, name) { adj in
            if let i = adj.masks.firstIndex(where: { $0.id == id }) { f(&adj.masks[i]) }
        }
    }

    func duplicateMask(_ a: PhotoAsset, _ id: UUID) {
        guard let m = mask(a, id) else { return }
        var copy = m
        copy.id = UUID()
        copy.name = m.name + " copy"
        copy.parts = m.parts.map { var p = $0; p.id = UUID(); return p }
        edit(a, "Duplicate Mask") { adj in
            let i = adj.masks.firstIndex(where: { $0.id == id }).map { $0 + 1 } ?? adj.masks.count
            adj.masks.insert(copy, at: i)
        }
        selectedMaskID = copy.id
    }

    func deleteMask(_ a: PhotoAsset, _ id: UUID) {
        if case .mask(id) = retouch?.target { retouch = nil }
        edit(a, "Delete Mask") { $0.masks.removeAll { $0.id == id } }
        if selectedMaskID == id { selectedMaskID = a.adjustments.masks.last?.id }
    }

    func deletePart(_ a: PhotoAsset, mask id: UUID, part pid: UUID) {
        if retouch?.partID == pid { retouch = nil }
        edit(a, "Remove Part") { adj in
            if let i = adj.masks.firstIndex(where: { $0.id == id }) { adj.masks[i].parts.removeAll { $0.id == pid } }
        }
    }

    /// Applies a preset to every target photo as one undo step. Skin presets skip photos without a face.
    func applyPreset(_ p: MaskPreset, to targets: [PhotoAsset]) async {
        var made: [(PhotoAsset, Mask)] = []
        for a in targets {
            var face: [Double]?
            if p.needsFace {
                guard let src = Self.maskSource(a, previewRaw: previewRaw) else { continue }
                face = await Blocking.run { FaceColor.lab(src) }
                if face == nil { continue }
            }
            if let m = p.mask(faceColor: face) { made.append((a, m)) }
        }
        guard !made.isEmpty else {
            statusMessage = p.needsFace ? "No faces found for \(p.rawValue)" : "Nothing to apply"
            return
        }
        change(made.map(\.0), name: p.rawValue) { a in
            if let m = made.first(where: { $0.0 === a })?.1 { a.adjustments.masks.append(m) }
        }
        if let first = made.first(where: { $0.0 === selectedAsset }) { selectedMaskID = first.1.id }
        let skipped = targets.count - made.count
        statusMessage = "\(p.rawValue) on \(made.count) photo\(made.count == 1 ? "" : "s")"
            + (skipped > 0 ? " · \(skipped) without a face skipped" : "")
    }

    // MARK: Magic Eraser

    func addErase(_ a: PhotoAsset, _ shape: MaskShape, name: String? = nil) {
        let part = MaskPart(shape: shape)
        let n = a.adjustments.erases.count + 1
        let op = EraseOp(name: name ?? "Erase \(n)", parts: [part], engine: ModelManager.shared.fillEngine)
        edit(a, "Erase") { $0.erases.append(op) }
        selectedEraseID = op.id
        selectedMaskID = nil
        if let tool = Self.tool(for: shape) {
            retouch = RetouchSession(target: .erase(op.id), tool: tool, partID: part.id)
        }
    }

    func addErasePart(_ a: PhotoAsset, erase id: UUID, _ shape: MaskShape, mode: PartMode) {
        let part = MaskPart(shape: shape, mode: mode)
        edit(a, "\(mode.rawValue) to Erase") { adj in
            if let i = adj.erases.firstIndex(where: { $0.id == id }) { adj.erases[i].parts.append(part) }
        }
        if let tool = Self.tool(for: shape) {
            retouch = RetouchSession(target: .erase(id), tool: tool, partID: part.id, mode: mode)
        }
    }

    func updateErase(_ a: PhotoAsset, _ id: UUID, _ name: String, _ f: (inout EraseOp) -> Void) {
        edit(a, name) { adj in
            if let i = adj.erases.firstIndex(where: { $0.id == id }) { f(&adj.erases[i]) }
        }
    }

    func deleteErase(_ a: PhotoAsset, _ id: UUID) {
        if case .erase(id) = retouch?.target { retouch = nil }
        edit(a, "Delete Erase") { $0.erases.removeAll { $0.id == id } }
        if selectedEraseID == id { selectedEraseID = nil }
    }

    // MARK: Canvas → parts

    /// Reads or writes the part the canvas tool is drawing into.
    func sessionPart(_ a: PhotoAsset) -> MaskPart? {
        guard let s = retouch, let pid = s.partID else { return nil }
        switch s.target {
        case .mask(let id): return mask(a, id)?.parts.first { $0.id == pid }
        case .erase(let id): return erase(a, id)?.parts.first { $0.id == pid }
        case .lensFocus: return nil
        }
    }

    /// Replaces the session part's shape (one undo step), creating the part if the session has none yet.
    func setSessionShape(_ a: PhotoAsset, _ shape: MaskShape, name: String) {
        guard var s = retouch else { return }
        let pid = s.partID ?? UUID()
        func put(_ parts: inout [MaskPart]) {
            if let i = parts.firstIndex(where: { $0.id == pid }) { parts[i].shape = shape }
            else { parts.append(MaskPart(id: pid, shape: shape, mode: s.mode)) }
        }
        switch s.target {
        case .mask(let id):
            edit(a, name) { adj in if let i = adj.masks.firstIndex(where: { $0.id == id }) { put(&adj.masks[i].parts) } }
        case .erase(let id):
            edit(a, name) { adj in if let i = adj.erases.firstIndex(where: { $0.id == id }) { put(&adj.erases[i].parts) } }
        case .lensFocus:
            return
        }
        s.partID = pid
        retouch = s
    }

    func addStroke(_ a: PhotoAsset, _ stroke: BrushStroke) {
        var strokes: [BrushStroke] = []
        if case .brush(let old)? = sessionPart(a)?.shape { strokes = old }
        strokes.append(stroke)
        setSessionShape(a, .brush(strokes), name: stroke.erase ? "Brush (Erase)" : "Brush")
    }

    func addObjectPoint(_ a: PhotoAsset, _ p: NPoint, positive: Bool) {
        var prompt = ObjectPrompt(points: [], positive: [], model: ModelManager.shared.objectModelID, choice: nil)
        if case .object(let old)? = sessionPart(a)?.shape { prompt = old }
        guard prompt.points.count < 16 else { statusMessage = "Up to 16 clicks per object"; return }
        prompt.points.append(p)
        prompt.positive.append(positive)
        setSessionShape(a, .object(prompt), name: positive ? "Select Object" : "Remove from Object")
    }

    static func tool(for shape: MaskShape) -> RetouchSession.Tool? {
        switch shape {
        case .brush: .brush
        case .linear: .linear
        case .radial: .radial
        case .object: .object
        case .color: .color
        default: nil
        }
    }

    // MARK: Lens blur, straighten

    func setLensBlur(_ a: PhotoAsset, _ name: String, _ f: (inout LensBlur) -> Void) {
        edit(a, name) { adj in
            var b = adj.lensBlur ?? LensBlur()
            f(&b)
            adj.lensBlur = b
        }
    }

    func autoStraighten(_ a: PhotoAsset) async {
        guard let src = Self.maskSource(a, previewRaw: previewRaw) else { return }
        let angle = await Blocking.run { Horizon.straighten(src) }
        guard let angle else { statusMessage = "No horizon found in this photo"; return }
        if abs(angle - a.adjustments.angle) < 0.05 { statusMessage = "Already level"; return }
        edit(a, "Auto Straighten") { $0.angle = max(-45, min(45, angle)) }
        statusMessage = String(format: "Straightened %+.1f°", angle)
    }

    /// The file and decoder AI masks use for this photo (matches what the preview renders).
    static func maskSource(_ a: PhotoAsset, previewRaw: Bool) -> MaskSource? {
        let useRaw = a.isRawOnly || (a.isPair && previewRaw)
        if useRaw, let r = a.rawURL { return MaskSource(url: r, raw: true) }
        if let j = a.jpegURL ?? a.rawURL { return MaskSource(url: j, raw: false) }
        return nil
    }

    /// The overlay the preview should tint, if any.
    var overlayTarget: Develop.Overlay? {
        if let s = retouch {
            switch s.target {
            case .mask(let id): return Develop.Overlay(target: .mask(id))
            case .erase(let id): return Develop.Overlay(target: .erase(id))
            case .lensFocus: return nil
            }
        }
        guard showMaskOverlay else { return nil }
        if let id = selectedMaskID { return Develop.Overlay(target: .mask(id)) }
        if let id = selectedEraseID { return Develop.Overlay(target: .erase(id)) }
        return nil
    }
}
