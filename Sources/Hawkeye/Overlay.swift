import AppKit
import Observation
import SwiftUI

/// A match placed on screen, in Cocoa coordinates (bottom-left origin).
struct Shown: Identifiable {
    let id: Int
    var target: Target
    let rect: CGRect
    /// Keep the window's chip and the next query on the display showing its exposed area.
    let windowAnchor: CGPoint?
    var icon: NSImage? { NSRunningApplication(processIdentifier: target.pid)?.icon }

    init(id: Int, target: Target) {
        self.id = id
        self.target = target
        // Accessibility frames are top-left based on the primary display.
        let primary = NSScreen.screens.first?.frame.maxY ?? 0
        windowAnchor = target.exposed.map { CGPoint(x: $0.midX, y: primary - $0.midY) }
        rect = CGRect(x: target.frame.minX, y: primary - target.frame.maxY,
                      width: target.frame.width, height: target.frame.height)
    }
}

@Observable
final class Model {
    enum Phase { case hidden, emerging, typing, targeting, pressing, leaving }
    /// What the highlights are: matches for a query, or every clickable element of the
    /// window (triple tap of ⌘), its scrollable areas (⌃⌘S) or visible windows (⌘⇧Tab).
    enum Mode { case search, click, scroll, windows }

    var phase: Phase = .hidden
    /// What the search covers: the window being worked in, or the whole screen.
    var scope: Search.Scope = .window { didSet { layoutBar() } }
    var query = "" { didSet { layoutBar() } }
    var mode: Mode = .search { didSet { layoutBar() } }
    /// Scroll mode, after Return: the arrow keys scroll the selected area instead of moving on.
    var locked = false
    /// What the empty bar says.
    var placeholder: String {
        switch mode {
        case .search: return scope == .window ? "Find in this window" : "Find anywhere on screen"
        case .windows: return "Choose a window to search"
        case .click: return "Move with the arrow keys"
        case .scroll: return locked ? "Scroll with the arrow keys" : "Choose an area to scroll"
        }
    }
    var symbol: String {
        switch mode {
        case .search: return scope == .window ? "macwindow" : "scope"
        case .windows: return "macwindow.on.rectangle"
        case .click: return "cursorarrow.rays"
        case .scroll: return "arrow.up.and.down"
        }
    }
    /// Shown instead of the query when Hawkeye can't run yet (a permission is missing).
    var notice: String? { didSet { layoutBar() } }
    var searching = false
    var message: String?
    var targets: [Shown] = [] { didSet { links = nil } }
    /// Where the arrow keys lead between the matches (see `Nav.links`), worked out when needed.
    @ObservationIgnored private var links: (indices: [Int], ways: [[Int?]])?
    var selected = 0
    /// A control reached with ⌘⇧ + arrow keys. It need not be a match; a plain arrow returns to them.
    var focus: Shown?
    var shakes = 0
    /// Set once an arrow key moves the selection; until then, a better match arriving takes the lead.
    private var moved = false
    private var nextID = 0
    /// The notch (or a sliver under the menu bar) the bubble grows out of.
    private(set) var home = CGRect.zero
    private(set) var hasNotch = false
    private(set) var bar = CGRect.zero

    var current: Shown? { focus ?? (targets.indices.contains(selected) ? targets[selected] : nil) }

    /// The query bar. It stays under the notch the whole time Hawkeye is open.
    var bubble: CGRect {
        switch phase {
        case .hidden, .emerging, .leaving: return home
        case .typing, .targeting, .pressing: return bar
        }
    }

    var corner: CGFloat {
        switch phase {
        case .hidden, .emerging, .leaving: return hasNotch ? 10 : 8
        case .typing, .targeting, .pressing: return bar.height / 2
        }
    }

    /// The box around what Return will press. It is drawn on its own, right on the control,
    /// rather than flying there from the bar; pressing swells it briefly.
    var highlight: CGRect? {
        guard let current else { return nil }
        // A scrollable area can fill the screen: its box sits just inside its edge.
        if current.target.kind == .scroll || current.target.kind == .window {
            return phase == .targeting || phase == .pressing ? current.rect.insetBy(dx: 3, dy: 3) : nil
        }
        switch phase {
        case .targeting: return current.rect.insetBy(dx: -6, dy: -5)
        case .pressing: return current.rect.insetBy(dx: -11, dy: -9)
        default: return nil
        }
    }

    func begin(on screen: NSScreen) {
        let frame = screen.frame
        let inset = screen.safeAreaInsets.top
        if inset > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            hasNotch = true
            let width = frame.width - left.width - right.width
            home = CGRect(x: frame.minX + left.width, y: frame.maxY - inset, width: width, height: inset)
        } else {
            hasNotch = false
            let menuBar = max(frame.maxY - screen.visibleFrame.maxY, 24)
            home = CGRect(x: frame.midX - 90, y: frame.maxY - menuBar - 2, width: 180, height: 2)
        }
        reset()
        mode = .search
        locked = false
        layoutBar()
        phase = .emerging
    }

    /// Clear the query and results, ready for the next command.
    func reset() {
        query = ""
        notice = nil
        message = nil
        clearResults()
        searching = false
    }

    func clearResults() {
        targets = []
        selected = 0
        focus = nil
        moved = false
    }

    /// Highlight exactly these, with the ring on one of them. Elements already shown keep their
    /// identity, so refreshing doesn't make them blink.
    func show(_ found: [Target], selecting index: Int) {
        focus = nil
        var known: [ElementKey: Int] = [:]
        for shown in targets { if let element = shown.target.element { known[ElementKey(element: element)] = shown.id } }
        targets = found.map { target in
            if let id = target.element.flatMap({ known.removeValue(forKey: ElementKey(element: $0)) }) {
                return Shown(id: id, target: target)
            }
            defer { nextID += 1 }
            return Shown(id: nextID, target: target)
        }
        selected = index
        moved = true
    }

    /// Merge newly found matches. A control found twice (by its label and by OCR) is kept
    /// once; plain OCR text on a control that hugs it is folded into that control, which then
    /// counts as visible text. Order: tier, then window, then match quality, then arrival.
    func add(_ matches: [Target]) {
        var list = targets
        for match in matches {
            if let element = match.element,
               let i = list.firstIndex(where: { $0.target.element.map { CFEqual($0, element) } ?? false }) {
                list[i].target.tier = min(list[i].target.tier, match.tier)
                list[i].target.quality = max(list[i].target.quality, match.quality)
                continue
            }
            if match.kind == .text, let i = list.firstIndex(where: { Self.hugs($0.target, match.frame) }) {
                list[i].target.tier = .text
                list[i].target.quality = max(list[i].target.quality, match.quality)
                continue
            }
            if match.kind != .text {
                list.removeAll { $0.target.kind == .text && Self.hugs(match, $0.target.frame) }
            }
            list.append(Shown(id: nextID, target: match))
            nextID += 1
        }
        let keep = targets.indices.contains(selected) ? targets[selected].id : nil
        targets = list.sorted { a, b in
            let x = a.target, y = b.target
            if x.tier != y.tier { return x.tier < y.tier }
            if x.rank != y.rank { return x.rank < y.rank }
            if x.quality != y.quality { return x.quality > y.quality }
            return a.id < b.id
        }
        selected = moved ? (targets.firstIndex { $0.id == keep } ?? 0) : 0
    }

    /// Put the ring on a match.
    func select(_ index: Int) {
        guard targets.indices.contains(index) else { return }
        moved = true
        focus = nil
        selected = index
    }

    /// The match an arrow key leads to from the current one, nil at an edge. Menu commands have no
    /// place of their own on screen, so they are left out.
    func neighbour(_ direction: Nav.Direction) -> Int? {
        guard let current else { return nil }
        if links == nil {
            let placed = targets.indices.filter { targets[$0].target.kind != .menu }
            links = (placed, Nav.links(placed.map { targets[$0].target.exposed ?? targets[$0].target.frame }))
        }
        guard let links else { return nil }
        if focus == nil, let i = links.indices.firstIndex(of: selected) {
            return links.ways[i][direction.rawValue].map { links.indices[$0] }
        }
        // On a control reached with ⌘⇧ + arrows: the nearest match that way.
        return Nav.pick(from: current.target.frame, direction, among: links.indices.map { targets[$0].target.frame })
            .map { links.indices[$0] }
    }

    /// The next match in order, leaving any control reached with ⌘⇧ + arrows.
    func move(_ step: Int) {
        guard !targets.isEmpty else { return }
        moved = true
        if focus != nil {
            focus = nil
            if step > 0 { return } // back to the match they started from
        }
        selected = (selected + step + targets.count) % targets.count
    }

    /// After a scroll: move each highlight to its control's new place; drop those that can't be
    /// followed. With nothing left, go back to the query.
    func reframe(_ shown: [Shown], _ frames: [CGRect?]) {
        var moved: [Int: CGRect] = [:]
        for (item, frame) in zip(shown, frames) { if let frame { moved[item.id] = frame } }
        let keep = targets.indices.contains(selected) ? targets[selected].id : nil
        targets = targets.compactMap { item in
            guard let frame = moved[item.id] else { return nil }
            var target = item.target
            target.frame = frame
            return Shown(id: item.id, target: target)
        }
        selected = targets.firstIndex { $0.id == keep } ?? 0
        if let item = focus {
            if let frame = moved[item.id] {
                var target = item.target
                target.frame = frame
                focus = Shown(id: item.id, target: target)
            } else {
                focus = nil
            }
        }
        if targets.isEmpty && focus == nil && phase == .targeting { phase = .typing }
    }

    /// ⌘⇧ + arrows, ⌥ + arrows: put the ring on any control or area.
    func land(on target: Target) {
        moved = true
        focus = Shown(id: nextID, target: target)
        nextID += 1
    }

    /// A control with the text drawn on it: it holds the text's center and is no more than a
    /// few lines tall, so a big clickable panel doesn't swallow every word inside it.
    private static func hugs(_ control: Target, _ text: CGRect) -> Bool {
        guard control.kind != .text, control.kind != .menu else { return false }
        let frame = control.frame
        return frame.insetBy(dx: -4, dy: -4).contains(CGPoint(x: text.midX, y: text.midY))
            && frame.height <= max(text.height * 3, 64)
    }

    private func layoutBar() {
        let font = NSFont.systemFont(ofSize: 17, weight: .medium)
        let text = (notice ?? (query.isEmpty ? placeholder : query)) as NSString
        let width = min(max(text.size(withAttributes: [.font: font]).width + 120, 340), 680)
        let height: CGFloat = 50
        bar = CGRect(x: home.midX - width / 2, y: home.minY - 10 - height, width: width, height: height)
    }
}

/// One click-through window per display. The bubble is drawn in global coordinates on every
/// display, so it can fly from the notch to a match on another screen.
final class Overlay {
    private var panels: [NSPanel] = []

    func show(_ model: Model) {
        hide()
        for screen in NSScreen.screens {
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.nonactivatingPanel, .borderless],
                                backing: .buffered, defer: false)
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.ignoresMouseEvents = true
            panel.level = .popUpMenu
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let host = NSHostingView(rootView: ScreenOverlay(model: model, screen: screen.frame))
            host.sizingOptions = []
            panel.contentView = host
            panel.setFrame(screen.frame, display: false)
            panel.orderFrontRegardless()
            panels.append(panel)
        }
    }

    func hide() {
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()
    }
}

private let spring = Animation.spring(response: 0.42, dampingFraction: 0.74)

struct ScreenOverlay: View {
    let model: Model
    let screen: CGRect

    private func local(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX - screen.minX, y: screen.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if model.phase == .targeting && model.mode == .windows {
                // Overlapping windows should not accumulate opaque fills.
                Marks(rects: model.targets.map { local($0.rect).insetBy(dx: 5, dy: 5) })
            } else if model.phase == .targeting && model.mode == .click {
                // There can be hundreds: drawn in one go, and fainter than matches.
                Marks(rects: model.targets.map { local($0.rect) })
                    .transition(.opacity)
            } else if model.phase == .targeting && !model.locked {
                ForEach(model.targets) { shown in
                    if shown.id != model.current?.id { Outline(shown: shown, rect: local(shown.rect)) }
                }
                .transition(.opacity)
            }
            if let box = model.highlight, let current = model.current {
                // A new view for each selection: it pops up in place instead of sliding over.
                Highlight(rect: local(box), pressing: model.phase == .pressing)
                    .id(current.id)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                if model.phase == .targeting, current.windowAnchor.map({ screen.contains($0) }) ?? true {
                    let inside = current.target.kind == .scroll || model.mode == .windows
                    Chip(model: model, shown: current)
                        .fixedSize()
                        .position(chipCenter(for: local(box), inside: inside))
                        .id(current.id)
                        .transition(.opacity)
                }
            }
            Bubble(model: model, rect: local(model.bubble))
        }
        .frame(width: screen.width, height: screen.height)
        .animation(spring, value: model.bubble)
        .animation(.easeOut(duration: 0.12), value: model.phase)
        .animation(.easeOut(duration: 0.1), value: model.current?.id)
    }

    private func chipCenter(for rect: CGRect, inside: Bool) -> CGPoint {
        let x = min(max(rect.midX, 260), screen.width - 260)
        // Keep window and scroll-area labels inside the display even for a thin visible edge.
        if inside { return CGPoint(x: x, y: max(34, min(rect.maxY, screen.height) - 34)) }
        let below = rect.maxY + 26
        let y = below + 20 < screen.height ? below : rect.minY - 26
        return CGPoint(x: x, y: y)
    }
}

private struct Bubble: View {
    let model: Model
    let rect: CGRect

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: model.corner, style: .continuous)
        let emerging = model.phase == .emerging || model.phase == .leaving
        let open = model.phase == .typing || model.phase == .targeting || model.phase == .pressing
        ZStack {
            shape.fill(.clear)
                .glassEffect(.regular, in: shape)
            Prompt(model: model)
                .opacity(open ? 1 : 0)
                // Appear once the bubble has mostly grown, not squeezed inside the notch.
                .animation(open ? .easeIn(duration: 0.18).delay(0.16) : .easeOut(duration: 0.1), value: open)
            if model.hasNotch {
                shape.fill(.black).opacity(emerging ? 1 : 0).allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.38), value: emerging)
            }
        }
        .frame(width: max(rect.width, 1), height: max(rect.height, 1))
        .opacity(model.phase == .hidden || (!model.hasNotch && emerging) ? 0 : 1)
        .modifier(Shake(amount: CGFloat(model.shakes)))
        .position(x: rect.midX, y: rect.midY)
        .animation(.easeInOut(duration: 0.45), value: model.shakes)
    }
}

/// A glass frame with an open center around the control Return will press, so the control
/// itself stays readable.
private struct Highlight: View {
    let rect: CGRect
    let pressing: Bool

    var body: some View {
        let corner = min(12, rect.height / 2)
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        let ring = Ring(corner: corner, width: 5)
        ZStack {
            ring.fill(.clear)
                .glassEffect(.regular.tint(.cyan.opacity(0.25)), in: ring)
            shape.inset(by: 5).strokeBorder(.white.opacity(0.9), lineWidth: 1)
            shape.strokeBorder(
                LinearGradient(colors: [.white, .cyan, .white.opacity(0.8)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 1.5)
                .shadow(color: .cyan.opacity(pressing ? 1 : 0.9), radius: pressing ? 14 : 8)
        }
        .frame(width: max(rect.width, 1), height: max(rect.height, 1))
        .position(x: rect.midX, y: rect.midY)
    }
}

private struct Prompt: View {
    let model: Model
    @State private var blink = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: model.symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.cyan)
                .contentTransition(.symbolEffect(.replace))
            HStack(spacing: 1) {
                Text(model.notice ?? (model.query.isEmpty ? model.placeholder : model.query))
                    .foregroundStyle(model.query.isEmpty && model.notice == nil ? .secondary : .primary)
                    .lineLimit(1)
                if model.notice == nil && model.phase == .typing && model.mode == .search {
                    Capsule().fill(.cyan).frame(width: 2, height: 20).opacity(blink ? 0.15 : 1)
                }
            }
            .font(.system(size: 17, weight: .medium))
            Spacer(minLength: 8)
            if model.notice != nil {
                EmptyView()
            } else if model.searching {
                ProgressView().controlSize(.small)
            } else if let message = model.message {
                Text(message).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
            } else {
                Text("↩").font(.system(size: 14, weight: .semibold)).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 18)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) { blink = true }
        }
    }
}

/// Thin outlines around every clickable element.
private struct Marks: View, Equatable {
    let rects: [CGRect]

    var body: some View {
        Canvas { context, _ in
            for rect in rects {
                let box = rect.insetBy(dx: -2, dy: -2)
                let path = Path(roundedRect: box, cornerRadius: min(7, box.height / 2), style: .continuous)
                context.stroke(path, with: .color(.black.opacity(0.35)), lineWidth: 2.5) // for light pages
                context.stroke(path, with: .color(.cyan.opacity(0.75)), lineWidth: 1)
            }
        }
    }
}

private struct Outline: View {
    let shown: Shown
    let rect: CGRect

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: min(9, rect.height / 2 + 3), style: .continuous)
        shape.fill(Color.cyan.opacity(0.08))
            .overlay(
                shape.strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5)
            )
            .shadow(color: .black.opacity(0.45), radius: 3)
            .frame(width: rect.width + 8, height: rect.height + 6)
            .position(x: rect.midX, y: rect.midY)
    }
}

private struct Chip: View {
    let model: Model
    let shown: Shown

    var body: some View {
        HStack(spacing: 10) {
            if let icon = shown.icon {
                Image(nsImage: icon).resizable().frame(width: 20, height: 20)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(shown.target.label.isEmpty ? (shown.target.kind == .scroll ? "Scrollable area" : shown.target.role)
                                                : shown.target.label)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .frame(maxWidth: 300, alignment: .leading)
                Text(shown.target.detail ?? subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Divider().frame(height: 22)
            if model.focus == nil {
                Text("\(model.selected + 1) of \(model.targets.count)\(model.searching ? "+" : "")")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(hint)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: Capsule())
    }

    private var hint: String {
        if model.mode == .windows { return "← ↑ ↓ → choose  ↩ search  esc" }
        if model.mode == .scroll { return model.locked ? "← ↑ ↓ → scroll  esc" : "← ↑ ↓ → choose  ↩ scroll  esc" }
        if model.mode == .click { return "← ↑ ↓ → move  ↩ click  esc" }
        if shown.target.kind == .scroll { return "⌥← →  ↑ ↓ scroll  esc" }
        return model.focus == nil ? "← ↑ ↓ →  ↩  esc" : "⌘⇧ arrows  ↩  esc"
    }

    private var subtitle: String {
        let role = shown.target.role.hasPrefix("AX") ? String(shown.target.role.dropFirst(2)) : shown.target.role
        switch shown.target.tier {
        case .icon: return "\(shown.target.appName) · icon labelled for accessibility"
        default: return model.focus != nil ? "\(shown.target.appName) · \(role)" : shown.target.appName
        }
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

private struct Shake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 8 * sin(amount * .pi * 4), y: 0))
    }
}
