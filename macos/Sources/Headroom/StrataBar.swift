import HeadroomCore
import SwiftUI

/// Diagonal stripes drawn over the parts of the disk Headroom can give back.
struct Hatch: View {
    var body: some View {
        Canvas { context, size in
            var path = Path()
            var x: CGFloat = -size.height
            while x < size.width {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += 5
            }
            context.stroke(path, with: .color(.white.opacity(0.5)), lineWidth: 1.1)
        }
        .allowsHitTesting(false)
    }
}

struct StrataSegment: Identifiable, Equatable {
    let id: String
    let label: String
    let bytes: Int64
    let color: Color
    let reclaimable: Bool
}

struct Swatch: View {
    let color: Color
    var hatched = false
    var size: CGFloat = 10

    var body: some View {
        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .fill(color)
            .overlay { if hatched { Hatch().clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous)) } }
            .frame(width: size, height: size)
    }
}
