import HeadroomCore
import SwiftUI

extension CleanableItem {
    var sortDate: Date { lastUsed ?? .distantPast }
    var location: String { Format.abbreviate(detail ?? url.deletingLastPathComponent().path) }
    var isCommand: Bool { if case .runCommand = action { true } else { false } }
}

/// A delete waiting for the user to confirm it.
struct PendingDelete: Identifiable {
    let id = UUID()
    let items: [CleanableItem]
    var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
    var trashOnly: Bool { items.allSatisfy { $0.action == .moveToTrash } }
    var categories: [CategoryID] { CategoryID.allCases.filter { id in items.contains { $0.category == id } } }

    var title: String {
        let verb = trashOnly ? "Move" : "Delete"
        let what = items.count == 1 ? "“\(items[0].name)”" : Format.count(items.count, "item")
        return trashOnly ? "\(verb) \(what) (\(Format.bytes(bytes))) to the Trash?" : "\(verb) \(what) (\(Format.bytes(bytes)))?"
    }

    var actionTitle: String { trashOnly ? "Move to Trash" : "Delete \(Format.bytes(bytes))" }

    /// One line per category, saying what the delete costs.
    var consequences: [String] { categories.map { "\($0.title): \($0.consequence)" } }
}

// MARK: - 3D strata cylinder

/// The disk drawn as a glass cylinder lying on its side. Used space fills from the left in layers
/// (hatched layers are cleanable), the glass on the right is free space, and the dashed mark shows
/// where Headroom starts warning.
struct StrataCylinder: View {
    let segments: [StrataSegment]
    let total: Int64
    let warnAt: Int64
    var height: CGFloat = 30

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = height
            let cap = h * 0.36
            let tube = RoundedRectangle(cornerSize: CGSize(width: cap / 2, height: h / 2), style: .circular)
            let widths = segmentWidths(in: w)
            let fill = widths.reduce(0, +)

            ZStack(alignment: .leading) {
                // Soft shadow the cylinder casts on the panel.
                Ellipse()
                    .fill(.black.opacity(0.35))
                    .frame(width: w * 0.96, height: h * 0.32)
                    .blur(radius: 5)
                    .offset(x: w * 0.02, y: h * 0.58)

                // Glass tube: the free space.
                tube.fill(LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0.04), .white.opacity(0.10)],
                                         startPoint: .top, endPoint: .bottom))

                // Layers of used space.
                HStack(spacing: 0) {
                    ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                        Rectangle()
                            .fill(segment.color)
                            .overlay { if segment.reclaimable { Hatch() } }
                            .overlay(alignment: .trailing) {
                                Rectangle().fill(.black.opacity(0.18)).frame(width: index < segments.count - 1 ? 1 : 0)
                            }
                            .frame(width: widths[index])
                    }
                }
                .frame(width: w, alignment: .leading)
                .clipShape(tube)

                // The surface where used space ends, seen slightly from the side.
                if let last = segments.last(where: { $0.bytes > 0 }), fill > cap {
                    Ellipse()
                        .fill(LinearGradient(colors: [last.color.opacity(0.95), last.color.opacity(0.6)],
                                             startPoint: .leading, endPoint: .trailing))
                        .overlay(Ellipse().strokeBorder(.white.opacity(0.35), lineWidth: 0.8))
                        .frame(width: cap, height: h)
                        .offset(x: min(fill, w - cap) - cap / 2)
                }

                // Cylindrical shading and a specular highlight sell the depth.
                tube.fill(LinearGradient(stops: [
                    .init(color: .white.opacity(0.42), location: 0),
                    .init(color: .white.opacity(0.08), location: 0.28),
                    .init(color: .clear, location: 0.5),
                    .init(color: .black.opacity(0.30), location: 1),
                ], startPoint: .top, endPoint: .bottom))
                .allowsHitTesting(false)
                Capsule()
                    .fill(.white.opacity(0.55))
                    .frame(width: max(0, w - cap * 2.2), height: 1.4)
                    .blur(radius: 0.4)
                    .offset(x: cap * 1.1, y: -h * 0.30)
                    .allowsHitTesting(false)

                // Glass end cap on the right.
                Ellipse()
                    .strokeBorder(.white.opacity(0.28), lineWidth: 1)
                    .background(Ellipse().fill(.white.opacity(0.05)))
                    .frame(width: cap, height: h)
                    .offset(x: w - cap)
                tube.strokeBorder(.white.opacity(0.22), lineWidth: 1)

                warnMark(width: w, height: h)

                // Hover labels for each layer.
                HStack(spacing: 0) {
                    ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                        Color.clear.contentShape(Rectangle()).frame(width: widths[index])
                            .help("\(segment.label): \(Format.bytes(segment.bytes))")
                    }
                    Color.clear.contentShape(Rectangle())
                        .help("Free: \(Format.bytes(max(0, total - segments.reduce(0) { $0 + $1.bytes }))))")
                }
            }
            .frame(width: w, height: h)
        }
        .frame(height: height)
        .animation(.spring(duration: 0.7, bounce: 0.12), value: segments)
        .accessibilityElement()
        .accessibilityLabel(segments.map { "\($0.label) \(Format.bytes($0.bytes))" }.joined(separator: ", "))
    }

    private func segmentWidths(in width: CGFloat) -> [CGFloat] {
        guard total > 0 else { return segments.map { _ in 0 } }
        return segments.map { s in s.bytes > 0 ? max(2, width * CGFloat(Double(s.bytes) / Double(total))) : 0 }
    }

    private func warnMark(width: CGFloat, height: CGFloat) -> some View {
        let fraction = total > 0 ? min(1, Double(warnAt) / Double(total)) : 0
        let x = width * (1 - fraction)
        return Path { p in
            p.move(to: CGPoint(x: x, y: -3))
            p.addLine(to: CGPoint(x: x, y: height + 3))
        }
        .stroke(.white.opacity(0.75), style: StrokeStyle(lineWidth: 1.2, dash: [2.5, 2]))
        .help("Headroom warns you when free space drops below this line")
    }
}

extension AppModel {
    /// Disk layers: what Headroom can't touch first, then each cleanable category.
    func strata(includeOther: Bool = true) -> [StrataSegment] {
        guard let disk else { return [] }
        let cleanable = CategoryID.allCases.compactMap { id -> StrataSegment? in
            let bytes = total(id)
            guard bytes > 0 else { return nil }
            return StrataSegment(id: id.rawValue, label: id.title, bytes: bytes, color: Theme.color(for: id), reclaimable: true)
        }
        guard includeOther else { return cleanable }
        let other = max(0, disk.used - cleanable.reduce(0) { $0 + $1.bytes })
        return [StrataSegment(id: "other", label: "Apps, system and your files", bytes: other,
                              color: Color(hex: 0x7F8A97), reclaimable: false)] + cleanable
    }
}

// MARK: - Small pieces

struct CategoryIcon: View {
    let id: CategoryID
    var size: CGFloat = 26

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(Theme.color(for: id).gradient)
            .overlay {
                Image(systemName: id.symbol)
                    .font(.system(size: size * 0.48, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// How large one category is next to the biggest one.
struct ProportionBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.07))
                Capsule().fill(color.opacity(0.85))
                    .frame(width: max(3, geo.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 3)
        .animation(.spring(duration: 0.5), value: fraction)
    }
}

struct BannerView: View {
    let banner: AppModel.Banner
    var onClose: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: banner.kind == .success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(banner.kind == .success ? Theme.success : Theme.warning)
            Text(banner.text)
                .font(.system(size: 11.5))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Dismiss")
        }
        .padding(10)
        .background((banner.kind == .success ? Theme.success : Theme.warning).opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

/// A trash button that shows a spinner while its category is being cleaned.
struct TrashButton: View {
    let busy: Bool
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if busy {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "trash")
            }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .disabled(busy)
        .help(help)
    }
}
