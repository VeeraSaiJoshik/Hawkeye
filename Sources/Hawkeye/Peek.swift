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

    private func local(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX - screen.minX, y: screen.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    var body: some View {
        let active = model.windows.first { $0.id == model.active }
        ZStack(alignment: .topLeading) {
            Color.clear
            // Overlapping windows should not accumulate opaque fills.
            Frames(rects: model.windows.filter { $0.id != model.active }.map { local($0.rect).insetBy(dx: 4, dy: 4) })
            if let active {
                let rect = local(active.rect).insetBy(dx: 3, dy: 3)
                Highlight(rect: rect, pressing: false)
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.cyan, lineWidth: 3)
                    .shadow(color: .cyan.opacity(0.9), radius: 10)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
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
        .environment(\.colorScheme, .dark)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: model.active)
        .animation(.easeInOut(duration: 0.45), value: model.shakes)
    }
}

/// The other windows: a clear outline that reads on light and dark windows alike.
private struct Frames: View {
    let rects: [CGRect]

    var body: some View {
        Canvas { context, _ in
            for rect in rects {
                let path = Path(roundedRect: rect, cornerRadius: 10, style: .continuous)
                context.stroke(path, with: .color(.black.opacity(0.5)), lineWidth: 5)
                context.stroke(path, with: .color(.white.opacity(0.85)), lineWidth: 2)
            }
        }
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
                Image(nsImage: icon).resizable().frame(width: 28, height: 28)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(target.label)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .frame(maxWidth: 300, alignment: .leading)
                Text(active ? "Active · \(target.appName)" : (target.label == target.appName ? "Window" : target.appName))
                    .font(.system(size: 12, weight: active ? .bold : .medium))
                    .foregroundStyle(active ? Color.cyan : Color.white.opacity(0.65))
            }
            if !arrows.isEmpty {
                Text("⌃⌘ " + arrows.compactMap { Self.glyphs[$0] }.joined(separator: " "))
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.cyan))
            } else if active {
                Text("⌃⌘ ← ↑ ↓ →")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Capsule().fill(Color.black.opacity(active ? 0.82 : 0.72)))
        .overlay(Capsule().strokeBorder(active ? Color.cyan : Color.white.opacity(0.35), lineWidth: active ? 2 : 1))
        .shadow(color: .black.opacity(0.4), radius: 8, y: 2)
    }
}
