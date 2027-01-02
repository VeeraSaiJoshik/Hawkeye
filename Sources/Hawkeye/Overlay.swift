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
    var repeatButton: Target? { didSet { layoutBar() } }
    var mode: Mode = .search { didSet { layoutBar() } }
    /// Scroll mode, after Return: the arrow keys scroll the selected area instead of moving on.
    var locked = false
    /// What the empty bar says.
    var placeholder: String {
        switch mode {
        case .search:
            if let button = repeatButton {
                let label = button.label.trimmingCharacters(in: .whitespacesAndNewlines)
                return label.isEmpty ? "Return to click again" : "Return to click “\(label)” again"
            }
            return scope == .window ? "Find in this window" : "Find anywhere on screen"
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
    var targets: [Shown] = []
    var selected = 0
    /// A control reached with ⌘⇧ + arrow keys. It need not be a match.
    var focus: Shown?
    var shakes = 0
    var edgeBump: EdgeBump?
    /// Set once an arrow key moves the selection; until then, a better match arriving takes the lead.
    private var moved = false
    /// Reversing the last arrow retraces the move even on an asymmetric layout.
    /// Use stable IDs because search results can be reordered while typing.
    private var lastStep: (from: Int, to: Int, direction: Nav.Direction)?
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

    /// Destination for the moving glass. Only Return enlarges it in place.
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
    func reset(repeating button: Target? = nil) {
        repeatButton = button
        query = ""
        notice = nil
        message = nil
        clearResults()
        searching = false
    }

    func clearResults() {
        lastStep = nil
        edgeBump = nil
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
        var page: [Int: Shown] = [:]
        for shown in targets {
            if let element = shown.target.element { known[ElementKey(element: element)] = shown.id }
            else if let id = shown.target.pageID { page[id] = shown }
        }
        targets = found.map { target in
            if let id = target.element.flatMap({ known.removeValue(forKey: ElementKey(element: $0)) }) {
                return Shown(id: id, target: target)
            }
            // A delayed click-mode refresh can arrive between two arrow presses.
            if let id = target.pageID, let previous = page.removeValue(forKey: id),
               previous.target.pid == target.pid, previous.target.window == target.window,
               previous.target.buttonDocument == target.buttonDocument,
               previous.target.role == target.role, previous.target.label == target.label {
                return Shown(id: previous.id, target: target)
            }
            defer { nextID += 1 }
            return Shown(id: nextID, target: target)
        }
        selected = index
        if phase == .pressing || lastStep?.to != current?.id { lastStep = nil }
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
    func select(_ index: Int, via direction: Nav.Direction? = nil) {
        guard targets.indices.contains(index) else { return }
        if let direction, let current {
            lastStep = (current.id, targets[index].id, direction)
        } else {
            lastStep = nil
        }
        moved = true
        focus = nil
        selected = index
    }

    private func returnIndex(_ direction: Nav.Direction) -> Int? {
        guard let lastStep, lastStep.to == current?.id, lastStep.direction.opposite == direction else { return nil }
        return targets.firstIndex { $0.id == lastStep.from }
    }

    /// Both the overlay and keyboard use this destination, including a reverse move.
    func neighbour(_ direction: Nav.Direction) -> Int? {
        guard let current else { return nil }
        if let index = returnIndex(direction) { return index }
        if current.target.kind == .menu {
            let index = selected + (direction == .down || direction == .right ? 1 : -1)
            return targets.indices.contains(index) ? index : nil
        }
        let placed = targets.indices.filter { targets[$0].target.kind != .menu }
        let frames = placed.map { targets[$0].target.exposed ?? targets[$0].target.frame }
        return Nav.pick(from: current.target.exposed ?? current.target.frame, direction, among: frames,
                        searchBeyondSector: mode == .search)
            .map { placed[$0] }
    }

    /// At a list boundary the next item may only appear after scrolling.
    /// A visible return destination always wins over another scroll.
    func scrollFirst(_ direction: Nav.Direction, next: Int?) -> Bool {
        guard mode == .click, direction == .up || direction == .down,
              let current, current.target.element != nil || current.target.pageID != nil,
              returnIndex(direction) == nil else { return false }
        if let edges = current.target.scrollEdges, direction == .up ? edges.top : edges.bottom { return false }
        guard let next else { return true }
        let frame = targets[next].target.frame
        return current.target.scroller.map { !$0.contains(CGPoint(x: frame.midX, y: frame.midY)) } ?? false
    }

    /// Scrolling can reveal a destination we can't draw yet.
    var arrowPreviews: [Nav.Direction: Shown] {
        guard phase == .targeting, !locked, let current,
              current.target.kind != .scroll || mode == .scroll else { return [:] }
        var previews: [Nav.Direction: Shown] = [:]
        for direction in Nav.Direction.allCases {
            guard let index = neighbour(direction), !scrollFirst(direction, next: index),
                  targets[index].rect != current.rect else { continue }
            previews[direction] = targets[index]
        }
        return previews
    }

    /// The next match in order, leaving any control reached with ⌘⇧ + arrows.
    func move(_ step: Int) {
        guard !targets.isEmpty else { return }
        lastStep = nil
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
        lastStep = nil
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func local(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX - screen.minX, y: screen.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if model.phase == .targeting && !model.locked {
                Marks(rects: model.targets.compactMap { shown in
                    guard shown.id != model.current?.id, shown.rect.intersects(screen) else { return nil }
                    return local(shown.rect)
                }, active: model.highlight.map(local),
                   destinations: model.arrowPreviews.mapValues { local($0.rect) })
                .equatable()
                .transition(.opacity)
            }
            if let box = model.highlight, let current = model.current {
                if box.intersects(screen) {
                    Highlight(rect: local(box), sample: current.target.exposed ?? current.target.frame,
                              pressing: model.phase == .pressing, edgeBump: model.edgeBump)
                        .transition(.opacity)
                }
                let anchor = current.windowAnchor ?? CGPoint(x: current.rect.midX, y: current.rect.midY)
                if screen.contains(anchor) {
                    let width = min(440, screen.width - 32)
                    let top = CGRect(x: (screen.width - width) / 2, y: 42, width: width, height: 52)
                    let avoid = current.target.kind != .scroll && current.target.kind != .window
                        && top.insetBy(dx: -8, dy: -8).intersects(local(box))
                    Chip(model: model, shown: current)
                        .frame(width: width, height: top.height)
                        .modifier(Shake(amount: reduceMotion ? 0 : CGFloat(model.shakes)))
                        .animation(.easeInOut(duration: 0.45), value: model.shakes)
                        .position(x: top.midX, y: avoid ? screen.height - 56 : top.midY)
                        .transition(.opacity)
                }
            } else {
                Bubble(model: model, rect: local(model.bubble))
            }
        }
        .frame(width: screen.width, height: screen.height)
        .animation(reduceMotion ? nil : spring, value: model.bubble)
        .animation(.easeOut(duration: 0.12), value: model.phase)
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

/// Keep context in one place so the label doesn't follow the selection across nearby controls.
private struct Chip: View {
    let model: Model
    let shown: Shown
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        HStack(spacing: 10) {
            if let icon = shown.icon {
                Image(nsImage: icon).resizable().frame(width: 30, height: 30)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(shown.target.label.isEmpty ? fallback : shown.target.label)
                    .font(.system(size: 14, weight: .semibold))
                Text(shown.target.detail ?? subtitle)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            if model.focus == nil {
                Text("\(model.selected + 1) / \(model.targets.count)\(model.searching ? "+" : "")")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.74))
            }
            Label(hint, systemImage: scrolls ? "arrow.up.arrow.down" : "return")
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 11).frame(height: 28)
                .background(.white.opacity(0.14), in: Capsule())
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 14).frame(maxHeight: .infinity)
        .foregroundStyle(.white)
        .background {
            if opaque { Capsule().fill(Color(white: 0.12)) }
            else {
                Capsule().fill(Color(white: 0.09).opacity(0.68))
                    .glassEffect(.regular.tint(.black.opacity(0.45)), in: Capsule())
            }
        }
        .overlay(Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
    }

    private var scrolls: Bool { shown.target.kind == .scroll && (model.mode != .scroll || model.locked) }

    private var hint: String {
        if model.mode == .windows { return "Search" }
        if shown.target.kind == .scroll { return "Scroll" }
        return "Click"
    }

    private var fallback: String {
        if shown.target.kind == .scroll { return "Scrollable area" }
        let role = shown.target.role
        return role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
    }

    private var subtitle: String {
        if !model.query.isEmpty { return "\(shown.target.appName) · “\(model.query)”" }
        if shown.target.tier == .icon { return "\(shown.target.appName) · Accessibility label" }
        return shown.target.appName
    }
}

struct Shake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 8 * sin(amount * .pi * 4), y: 0))
    }
}
