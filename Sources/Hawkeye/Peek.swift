import AppKit
import Observation
import SwiftUI

/// What the window map shows: every window ⌃⌘ + arrow can reach, the active one, and which
/// arrow leads to each of its neighbours.
@Observable
final class PeekModel {
    var windows: [Shown] = []
    /// The `id` of the active window, if one has focus.
    var active: Int?
    /// The windows one press reaches from the active one, by `id`.
    var arrows: [Int: [Nav.Direction]] = [:]
    /// Bumped when an arrow leads nowhere, to shake the active window's label.
    var shakes = 0
}

/// While ⌃⌘ is held: outlines every visible window that ⌃⌘ + arrow can switch to, rings the
/// active one, and labels each with its app and title. Click-through, and it never takes focus.
final class Peek {
    private let model = PeekModel()
    private var panels: [NSPanel] = []
    /// Windows keep their `id` between refreshes, so the ring glides to the next one.
    private var ids: [ElementKey: Int] = [:]
    private var nextID = 0
    /// True from ⌃⌘ being held (after the wait) or an arrow pressed, until ⌃⌘ is let go.
    var wanted = false

    func show(_ map: Search.WindowMap) {
        guard wanted else { return }
        let shown = map.windows.map { target -> Shown in
            Shown(id: target.window.map { id(for: $0) } ?? next(), target: target)
        }
        model.windows = shown
        model.active = map.current.map { shown[$0].id }
        model.arrows = Dictionary(uniqueKeysWithValues: map.arrows.map { (shown[$0.key].id, $0.value) })
        if panels.isEmpty { open() }
    }

    func bump() { model.shakes += 1 }

    func hide() {
        wanted = false
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()
    }

    private func id(for window: AXUIElement) -> Int {
        let key = ElementKey(element: window)
        if let id = ids[key] { return id }
        let id = next()
        ids[key] = id
        return id
    }

    private func next() -> Int {
        defer { nextID += 1 }
        return nextID
    }

    private func open() {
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
            let host = NSHostingView(rootView: PeekOverlay(model: model, screen: screen.frame))
            host.sizingOptions = []
            panel.contentView = host
            panel.setFrame(screen.frame, display: false)
            panel.orderFrontRegardless()
            panels.append(panel)
        }
    }
}

private struct PeekOverlay: View {
    let model: PeekModel
    let screen: CGRect
    @State private var appeared = false

    private func local(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX - screen.minX, y: screen.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    var body: some View {
        let active = model.windows.first { $0.id == model.active }
        ZStack(alignment: .topLeading) {
            Color.clear
            // Overlapping windows should not accumulate opaque fills.
            Marks(rects: model.windows.filter { $0.id != model.active }.map { local($0.rect).insetBy(dx: 5, dy: 5) })
            if let active {
                Highlight(rect: local(active.rect).insetBy(dx: 3, dy: 3), pressing: false)
            }
            ForEach(model.windows) { shown in
                if let anchor = shown.windowAnchor, screen.contains(anchor) {
                    let isActive = shown.id == model.active
                    PeekChip(shown: shown, active: isActive, arrows: model.arrows[shown.id] ?? [])
                        .fixedSize()
                        .modifier(Shake(amount: isActive ? CGFloat(model.shakes) : 0))
                        .position(x: min(max(anchor.x - screen.minX, 180), screen.width - 180),
                                  y: min(max(screen.maxY - anchor.y, 40), screen.height - 40))
                        .zIndex(isActive ? 1 : 0)
                }
            }
        }
        .frame(width: screen.width, height: screen.height)
        .opacity(appeared ? 1 : 0)
        .onAppear { withAnimation(.easeOut(duration: 0.12)) { appeared = true } }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: model.active)
        .animation(.easeInOut(duration: 0.45), value: model.shakes)
    }
}

private struct PeekChip: View {
    let shown: Shown
    let active: Bool
    let arrows: [Nav.Direction]

    private static let glyphs: [Nav.Direction: String] = [.left: "←", .up: "↑", .down: "↓", .right: "→"]

    var body: some View {
        let target = shown.target
        HStack(spacing: 10) {
            if let icon = shown.icon {
                Image(nsImage: icon).resizable().frame(width: 22, height: 22)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(target.label)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .frame(maxWidth: 260, alignment: .leading)
                Text(active ? "Active · \(target.appName)" : (target.label == target.appName ? "Window" : target.appName))
                    .font(.system(size: 11, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? AnyShapeStyle(.cyan) : AnyShapeStyle(.secondary))
            }
            if !arrows.isEmpty {
                Divider().frame(height: 22)
                Text("⌃⌘" + arrows.compactMap { Self.glyphs[$0] }.joined())
                    .font(.system(size: 14, weight: .bold).monospaced())
                    .foregroundStyle(.cyan)
            } else if active {
                Divider().frame(height: 22)
                Text("⌃⌘ ← ↑ ↓ → switch")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(active ? .regular.tint(.cyan.opacity(0.3)) : .regular, in: Capsule())
    }
}
