import SwiftUI

/// Only the drawing is trimmed. Every original target remains available to the
/// arrow keys, including several commands that share the same menu-bar title.
struct TargetOutline {
    let box: CGRect
    let cutouts: [CGRect]

    static func layout(_ rects: [CGRect], active: CGRect?) -> [TargetOutline] {
        // Inset neighbours so even touching rows have a gutter. Give small
        // controls (for example a button inside a card) first claim on the edge.
        let boxes = rects.filter { $0.width >= 4 && $0.height >= 4 }.map { rect in
            let inset = min(2.5, (min(rect.width, rect.height) - 10) / 2)
            return rect.insetBy(dx: inset, dy: inset)
        }.sorted { $0.width * $0.height < $1.width * $1.height }
        var reserved: [CGRect] = []
        var result: [TargetOutline] = []
        for box in boxes {
            let stroke = box.insetBy(dx: -1.5, dy: -1.5)
            var cutouts: [CGRect] = []
            if let active, !active.insetBy(dx: 10, dy: 10).contains(stroke) {
                let glass = active.insetBy(dx: -3, dy: -3)
                if glass.contains(stroke) { continue }
                if glass.intersects(stroke) { cutouts.append(glass) }
            }
            let interior = box.insetBy(dx: 4, dy: 4)
            for prior in reserved where prior.intersects(stroke) && !interior.contains(prior) {
                cutouts.append(prior)
            }
            if cutouts.contains(where: { $0.contains(stroke) }) { continue }
            result.append(TargetOutline(box: box, cutouts: cutouts))
            reserved.append(box.insetBy(dx: -3, dy: -3))
        }
        return result
    }
}

struct Marks: View, Equatable {
    let rects: [CGRect]
    let active: CGRect?
    @Environment(\.colorSchemeContrast) private var contrast

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rects == rhs.rects && lhs.active == rhs.active
    }

    var body: some View {
        let outlines = TargetOutline.layout(rects, active: active)
        let strong = contrast == .increased
        Canvas { context, _ in
            // Identical spacing puts a fine dark keyline underneath each pearl
            // so one set of dots works across both light and dark content.
            let outer = StrokeStyle(lineWidth: strong ? 3.3 : 2.8, lineCap: .round, dash: [0.01, 5.5])
            let inner = StrokeStyle(lineWidth: strong ? 2.1 : 1.6, lineCap: .round, dash: [0.01, 5.5])
            for outline in outlines {
                var layer = context
                if !outline.cutouts.isEmpty {
                    var mask = Path()
                    mask.addRects(outline.cutouts)
                    layer.clip(to: mask, options: .inverse)
                }
                let box = outline.box
                let path = Path(roundedRect: box, cornerRadius: min(10, min(box.width, box.height) / 2), style: .continuous)
                layer.stroke(path, with: .color(.black.opacity(strong ? 0.84 : 0.49)), style: outer)
                layer.stroke(path, with: .color(.white.opacity(strong ? 1 : 0.78)), style: inner)
            }
        }
        .accessibilityHidden(true)
    }
}
