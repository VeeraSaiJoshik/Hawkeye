import SwiftUI

/// Only the drawing is trimmed. Tab still reaches every original target,
/// including several commands that share the same menu-bar title.
struct TargetOutline {
    let box: CGRect
    let cutouts: [CGRect]

    static func inset(_ rect: CGRect) -> CGRect {
        let amount = min(2.5, (min(rect.width, rect.height) - 10) / 2)
        return rect.insetBy(dx: amount, dy: amount)
    }

    static func layout(_ rects: [CGRect], active: CGRect?) -> [TargetOutline] {
        // Inset neighbours so even touching rows have a gutter. Give small
        // controls (for example a button inside a card) first claim on the edge.
        let boxes = rects.filter { $0.width >= 4 && $0.height >= 4 }.map(inset)
            .sorted { $0.width * $0.height < $1.width * $1.height }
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
    let destinations: [Nav.Direction: CGRect]
    @Environment(\.colorSchemeContrast) private var contrast

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rects == rhs.rects && lhs.active == rhs.active && lhs.destinations == rhs.destinations
    }

    /// Leave the glass on the pressed side, then bend toward the nearest
    /// part of the destination. The mask trims the line at its rounded rim.
    private func connector(from a: CGRect, to b: CGRect, toward direction: Nav.Direction) -> Path {
        let dx: CGFloat = direction == .left ? -1 : direction == .right ? 1 : 0
        let dy: CGFloat = direction == .up ? -1 : direction == .down ? 1 : 0
        let start = CGPoint(x: a.midX + dx * a.width / 2, y: a.midY + dy * a.height / 2)
        let reach = min(56, hypot(b.midX - start.x, b.midY - start.y) * 0.45)
        let bend = CGPoint(x: start.x + dx * reach, y: start.y + dy * reach)
        let inset = min(6, min(b.width, b.height) / 2)
        let end = CGPoint(x: min(max(bend.x, b.minX + inset), b.maxX - inset),
                          y: min(max(bend.y, b.minY + inset), b.maxY - inset))
        var line = Path()
        line.move(to: start)
        line.addQuadCurve(to: end, control: bend)
        return line
    }

    private func drawPreviews(in context: GraphicsContext, from source: CGRect) {
        let blue = Color(red: 0.14, green: 0.58, blue: 1)
        let glass = Path(roundedRect: source, cornerRadius: 12, style: .continuous)
        var tinted: [CGRect] = []
        for direction in Nav.Direction.allCases {
            guard let destination = destinations[direction] else { continue }
            let box = TargetOutline.inset(destination)
            let path = Path(roundedRect: box, cornerRadius: min(10, min(box.width, box.height) / 2), style: .continuous)
            if !tinted.contains(box) {
                tinted.append(box)
                context.fill(path, with: .color(blue.opacity(0.13)))
                context.stroke(path, with: .color(blue.opacity(0.55)), lineWidth: 1.5)
            }
            guard !source.intersects(box) else { continue }
            // Clip each link to its own endpoints so a row doesn't hide a
            // second link leading to a button inside it.
            var mask = glass
            mask.addPath(path)
            var layer = context
            layer.clip(to: mask, options: .inverse)
            let line = connector(from: source, to: box, toward: direction)
            for (width, opacity) in [(11.0, 0.05), (7.0, 0.09), (4.0, 0.17), (1.5, 0.66)] {
                layer.stroke(line, with: .color(blue.opacity(opacity)), lineWidth: width)
            }
        }
    }

    var body: some View {
        let outlines = TargetOutline.layout(rects, active: active)
        let strong = contrast == .increased
        Canvas { context, _ in
            if let active, !destinations.isEmpty { drawPreviews(in: context, from: active) }
            // Back each dot with a darker one to keep it visible on light pages.
            let outer = StrokeStyle(lineWidth: strong ? 3.6 : 3, lineCap: .round, dash: [0.01, 5.75])
            let inner = StrokeStyle(lineWidth: strong ? 2.5 : 2, lineCap: .round, dash: [0.01, 5.75])
            for outline in outlines {
                var layer = context
                if !outline.cutouts.isEmpty {
                    var mask = Path()
                    mask.addRects(outline.cutouts)
                    layer.clip(to: mask, options: .inverse)
                }
                let box = outline.box
                let path = Path(roundedRect: box, cornerRadius: min(10, min(box.width, box.height) / 2), style: .continuous)
                layer.stroke(path, with: .color(.black.opacity(strong ? 0.9 : 0.62)), style: outer)
                layer.stroke(path, with: .color(.white.opacity(strong ? 1 : 0.9)), style: inner)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Sample the current hop when a new arrow arrives, even during the landing.
struct FocusHop {
    let from: CGRect
    let to: CGRect
    let start: TimeInterval

    private var distance: CGFloat { hypot(to.midX - from.midX, to.midY - from.midY) }
    var duration: TimeInterval { 0.19 + min(0.08, distance / 2700) }

    func frame(at time: TimeInterval) -> CGRect {
        let t = (time - start) / duration
        guard t > 0 else { return from }
        guard t < 1 else { return to }
        let dx = to.midX - from.midX, dy = to.midY - from.midY
        let vertical = abs(dy) > abs(dx)
        // Travel for the first 80%, then let the rim spring back into shape.
        let p = min(1, t / 0.8)
        let progress = p * (1 + (1 - p) * (1.25 * p - 0.25))
        let arc = 4 * progress * (1 - progress)
        let lift = max(from.height, to.height) < 160 ? min(19, distance * 0.21) : 0
        let x = from.midX + dx * progress + (vertical ? lift * arc * 0.6 : 0)
        let y = from.midY + dy * progress - (vertical ? 0 : lift * arc)
        let settle = sin(max(0, (t - 0.65) / 0.35) * .pi)
        let flex = lift / 19
        let width = (from.width + (to.width - from.width) * progress)
            * (1 - flex * arc * (vertical ? 0.16 : 0.36)) + 3 * flex * settle
        let height = (from.height + (to.height - from.height) * progress)
            * (1 - flex * arc * 0.14) + 2 * flex * settle
        return CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height)
    }
}

/// Stretch the leading rim while the opposite edge stays attached to the target.
struct EdgeBump: Equatable {
    let direction: Nav.Direction
    let start = ProcessInfo.processInfo.systemUptime
    static let duration: TimeInterval = 0.26

    func frame(_ rect: CGRect, at time: TimeInterval) -> CGRect {
        let t = (time - start) / Self.duration
        guard t > 0, t < 1 else { return rect }
        // A quick pull, followed by a longer, softer return.
        let phase = t < 0.3 ? t / 0.3 : (1 - t) / 0.7
        let pull = phase * phase * (3 - 2 * phase)
        let horizontal = direction == .left || direction == .right
        let length = horizontal ? rect.width : rect.height
        let stretch = min(12, length * 0.24) * pull
        let squeeze = min(2, (horizontal ? rect.height : rect.width) * 0.045) * pull
        let shift = direction == .left || direction == .up ? -stretch / 2 : stretch / 2
        return horizontal
            ? rect.insetBy(dx: -stretch / 2, dy: squeeze).offsetBy(dx: shift, dy: 0)
            : rect.insetBy(dx: squeeze, dy: -stretch / 2).offsetBy(dx: 0, dy: shift)
    }
}

struct Highlight: View {
    let rect: CGRect
    /// Target bounds in global screen coordinates, before adding the rim.
    let sample: CGRect
    let pressing: Bool
    let edgeBump: EdgeBump?
    @State private var hop: FocusHop?
    @State private var bump: EdgeBump?
    @State private var tint = Color.white
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: (hop == nil && bump == nil) || reduceMotion)) { _ in
            let frame = visibleFrame(at: ProcessInfo.processInfo.systemUptime, resting: rect)
            SelectionGlass(pressing: pressing || (reduceMotion && bump != nil), tint: tint)
                .overlay {
                    if !reduceMotion && !pressing {
                        Fizz(tint: tint).id(sample)
                    }
                }
                .frame(width: max(1, frame.width), height: max(1, frame.height))
                .position(x: frame.midX, y: frame.midY)
        }
        .task(id: sample) {
            // Avoid taking a screenshot for each intermediate key repeat.
            try? await Task.sleep(for: .milliseconds(55))
            guard !Task.isCancelled else { return }
            let hue = await ScreenText.selectionHue(in: sample)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                tint = hue.map { Color(hue: $0, saturation: 0.72, brightness: 1) } ?? .white
            }
        }
        .onChange(of: edgeBump) { _, hit in
            // Let the rim settle even when the OS is repeating the held arrow.
            if bump?.direction != hit?.direction { bump = hit }
        }
        .task(id: bump?.start) {
            guard bump != nil else { return }
            try? await Task.sleep(for: .seconds(EdgeBump.duration))
            if !Task.isCancelled { bump = nil }
        }
        .onChange(of: rect) { old, new in
            defer { bump = nil }
            guard !reduceMotion else { hop = nil; return }
            let now = ProcessInfo.processInfo.systemUptime
            hop = FocusHop(from: visibleFrame(at: now, resting: old), to: new, start: now)
        }
        .task(id: hop?.start) {
            guard let hop else { return }
            try? await Task.sleep(for: .seconds(hop.duration))
            if !Task.isCancelled { self.hop = nil }
        }
    }

    private func visibleFrame(at time: TimeInterval, resting: CGRect) -> CGRect {
        guard !reduceMotion else { return resting }
        let frame = hop?.frame(at: time) ?? resting
        return bump?.frame(frame, at: time) ?? frame
    }
}

/// A brief burst on arrival. Stagger the bubbles, then stop the animation
/// entirely while the selection rests.
private struct Fizz: View {
    let tint: Color
    @State private var start: TimeInterval?

    var body: some View {
        ZStack {
            if let start {
                TimelineView(.animation(minimumInterval: 1.0 / 40)) { _ in
                    let elapsed = ProcessInfo.processInfo.systemUptime - start
                    Canvas { context, size in
                        let box = CGRect(origin: .zero, size: size).insetBy(dx: 22, dy: 22)
                        let count = min(12, 4 + Int((box.width + box.height) / 76))
                        for i in 0..<count {
                            let seed = Double(i)
                            let delay = (seed * 0.13).truncatingRemainder(dividingBy: 0.32)
                            let phase = (elapsed - delay) / 0.44
                            guard phase > 0, phase < 1 else { continue }
                            let u = (seed * 0.618 + 0.08).truncatingRemainder(dividingBy: 1)
                            let rise = phase * (5 + 4 * abs(sin(seed)))
                            let drift = 1.2 * sin(seed + phase * 4)
                            let x: CGFloat, y: CGFloat
                            if i % 4 == 1 {
                                let left = i % 8 == 1
                                x = (left ? box.minX : box.maxX) + (left ? -rise : rise)
                                y = box.midY + (u - 0.5) * box.height * 0.7 - rise * 0.6
                            } else {
                                x = box.midX + (u - 0.5) * box.width * 0.9 + drift
                                y = i % 4 == 3 ? box.maxY + rise * 0.65 : box.minY - rise
                            }
                            let r = (0.7 + 0.45 * abs(cos(seed * 3.3))) * (1 - 0.4 * phase)
                            let dot = Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
                            context.opacity = sin(phase * .pi) * 0.36
                            context.fill(dot, with: .color(tint.opacity(i % 3 == 0 ? 0.25 : 0.92)))
                            context.stroke(dot, with: .color(.white), lineWidth: 0.45)
                        }
                    }
                    .padding(-22)
                }
            }
        }
        .task {
            do {
                try await Task.sleep(for: .milliseconds(145))
                start = ProcessInfo.processInfo.systemUptime
                try await Task.sleep(for: .milliseconds(760))
                start = nil
            } catch { return }
        }
        .accessibilityHidden(true)
    }
}

/// A frosted rim, with an open center so the control and its text stay sharp.
private struct SelectionGlass: View {
    let pressing: Bool
    let tint: Color
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { proxy in
            let short = min(proxy.size.width, proxy.size.height)
            let corner = min(18, short / 2)
            let width = min(5.5, short * 0.21)
            let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
            let rim = Ring(corner: corner, width: width)
            let glint = LinearGradient(colors: [.white, .white.opacity(0.32), .white.opacity(0.08), .white.opacity(0.72)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
            ZStack {
                shape.stroke(.black.opacity(0.67), lineWidth: 2.5)
                    .shadow(color: .black.opacity(0.55), radius: 5, y: 2)
                if opaque {
                    rim.fill(tint).brightness(-0.4)
                } else {
                    rim.fill(.clear).glassEffect(.regular.tint(tint.opacity(0.38)), in: rim)
                    rim.fill(tint.opacity(tint == .white ? 0.14 : 0.46))
                    rim.fill(glint.opacity(0.58))
                    if short < 160 {
                        shape.fill(LinearGradient(colors: [.white.opacity(0.19), .white.opacity(0.05),
                                                          .black.opacity(0.05), .white.opacity(0.11)],
                                                  startPoint: .top, endPoint: .bottom))
                        if pressing { shape.fill(.white.opacity(0.18)) }
                    }
                }
                shape.strokeBorder(.white, lineWidth: contrast == .increased ? 2.5 : 1.6)
                    .shadow(color: tint.opacity(pressing ? 0.95 : 0.7), radius: 6)
                shape.inset(by: width).strokeBorder(.white.opacity(0.75), lineWidth: 0.9)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A rounded-rectangle frame. The inner edge is wound the opposite way, so it is a hole.
private struct Ring: Shape {
    var corner: CGFloat
    var width: CGFloat

    var animatableData: CGFloat {
        get { corner }
        set { corner = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path(roundedRect: rect, cornerRadius: corner, style: .continuous)
        let inner = rect.insetBy(dx: width, dy: width)
        guard inner.width > 0, inner.height > 0 else { return path }
        let hole = Path(roundedRect: inner, cornerRadius: max(corner - width, 2), style: .continuous)
        // Mirroring about the vertical center line reverses the winding direction.
        let mirror = CGAffineTransform(translationX: inner.midX, y: 0).scaledBy(x: -1, y: 1)
            .translatedBy(x: -inner.midX, y: 0)
        path.addPath(hole, transform: mirror)
        return path
    }
}
