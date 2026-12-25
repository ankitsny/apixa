import SwiftUI

/// "First Cull": one pass that keeps the best of each stack and rejects weaker, blurry and eyes-closed shots,
/// shown for review before anything is marked. Shots you already marked are left alone; ⌘Z undoes it.
enum CullReason: String, CaseIterable, Identifiable {
    case best = "Keep: best of its stack"
    case weaker = "Reject: a better shot of the same moment is kept"
    case blurry = "Reject: looks out of focus"
    case eyes = "Reject: eyes closed"
    var id: String { rawValue }
    var decision: Decision { self == .best ? .keep : .reject }
    var symbol: String {
        switch self {
        case .best: "crown"
        case .weaker: "square.stack"
        case .blurry: "camera.metering.unknown"
        case .eyes: "eye.slash"
        }
    }
}

struct CullItem: Identifiable {
    let asset: PhotoAsset
    let reason: CullReason
    var id: UUID { asset.id }
}

struct CullOptions: Equatable {
    var stacks = true
    var blurry = true
    var eyes = true
}

extension PhotoAsset {
    /// Eye-outline height/width below which eyes count as closed (lids shut or lowered); calibrated on
    /// family event photos, where laughing squints sit around 0.2 and open eyes 0.3–0.6.
    static let eyesClosedBelow = 0.17
    static let eyesNearlyClosedBelow = 0.20

    var eyesClosed: Bool { (eyesOpen ?? 1) < Self.eyesClosedBelow }
    var eyesNearlyClosed: Bool { !eyesClosed && (eyesOpen ?? 1) < Self.eyesNearlyClosedBelow }
    /// Same test that caps a shot at 2★.
    var looksBlurry: Bool { analyzed && ratingDetail.focus < 0.3 }
}

extension LibraryStore {
    func cullPlan(_ o: CullOptions) -> [CullItem] {
        var out: [CullItem] = []
        func flaw(_ a: PhotoAsset) -> CullReason? {
            if o.blurry, a.looksBlurry { return .blurry }
            if o.eyes, a.eyesClosed { return .eyes }
            return nil
        }
        for s in stacks {
            if s.members.count > 1, o.stacks {
                // Best by the stack's own ranking, skipping blurry / eyes-closed frames when a good one exists.
                let ranked = s.members.sorted { $0.ratingDetail.pickRank < $1.ratingDetail.pickRank }
                let best = ranked.first { flaw($0) == nil } ?? ranked[0]
                for a in s.members where a.decision == .undecided {
                    out.append(CullItem(asset: a, reason: a === best ? .best : (flaw(a) ?? .weaker)))
                }
            } else {
                for a in s.members where a.decision == .undecided {
                    if let r = flaw(a) { out.append(CullItem(asset: a, reason: r)) }
                }
            }
        }
        return out
    }

    func applyCull(_ items: [CullItem]) {
        let map = Dictionary(uniqueKeysWithValues: items.map { (ObjectIdentifier($0.asset), $0.reason.decision) })
        change(items.map(\.asset), name: "First Cull") { a in if let d = map[ObjectIdentifier(a)] { a.decision = d } }
        let keeps = items.filter { $0.reason == .best }.count
        statusMessage = "First cull: kept \(keeps), rejected \(items.count - keeps). ⌘Z undoes it."
    }
}

struct CullSheet: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("cull.stacks") private var stacks = true
    @AppStorage("cull.blurry") private var blurry = true
    @AppStorage("cull.eyes") private var eyes = true
    @ViewState private var excluded: Set<UUID> = []

    var body: some View {
        let plan = store.cullPlan(CullOptions(stacks: stacks, blurry: blurry, eyes: eyes))
        let chosen = plan.filter { !excluded.contains($0.id) }
        let keeps = chosen.filter { $0.reason == .best }.count
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("First Cull").font(.title2.bold())
                Text("A first pass for you to check. Shots you already marked aren't changed, nothing is deleted, and ⌘Z undoes it. Click a photo to leave it out.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], 20)
            HStack(spacing: 18) {
                Toggle("Keep the best of each stack", isOn: $stacks)
                Toggle("Reject blurry shots", isOn: $blurry)
                Toggle("Reject closed eyes", isOn: $eyes)
            }
            .toggleStyle(.checkbox)
            .padding(.horizontal, 20).padding(.vertical, 12)
            Divider()
            if plan.isEmpty {
                ContentUnavailableView("Nothing to mark", systemImage: "checkmark.seal",
                                       description: Text("Every shot is either marked already or has no reason to change."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(CullReason.allCases) { reason in
                            let items = plan.filter { $0.reason == reason }
                            if !items.isEmpty { section(reason, items) }
                        }
                    }
                    .padding(20)
                }
            }
            Divider()
            HStack {
                Text("Keep \(keeps) · reject \(chosen.count - keeps)" + (excluded.isEmpty ? "" : " · \(plan.count - chosen.count) left out"))
                    .foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Mark \(chosen.count) Shots") { store.applyCull(chosen); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty)
            }
            .padding(20)
        }
        .frame(width: 860, height: 640)
    }

    private func section(_ reason: CullReason, _ items: [CullItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("\(reason.rawValue) (\(items.count))", systemImage: reason.symbol)
                .font(.headline)
                .foregroundStyle(reason == .best ? Color.green : Color.primary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8, alignment: .top)], alignment: .leading, spacing: 8) {
                ForEach(items) { item in tile(item) }
            }
        }
    }

    private func tile(_ item: CullItem) -> some View {
        let a = item.asset
        let out = excluded.contains(a.id)
        return VStack(alignment: .leading, spacing: 3) {
            ZStack {
                Rectangle().fill(Color.primary.opacity(0.06))
                if let t = a.thumbnail { Image(nsImage: t).resizable().scaledToFit() }
            }
            .frame(height: 82)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .topTrailing) {
                if out {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .secondary).padding(4)
                } else if item.reason == .best && a.eyesNearlyClosed {
                    Image(systemName: "eye.trianglebadge.exclamationmark").foregroundStyle(.orange).padding(4)
                        .help("Eyes look nearly closed; worth a look")
                }
            }
            .opacity(out ? 0.35 : 1)
            Text(a.baseName).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(Rectangle())
        .onTapGesture { if out { excluded.remove(a.id) } else { excluded.insert(a.id) } }
        .help(out ? "Left out: won't be marked. Click to include." : "Click to leave this one out")
    }
}
