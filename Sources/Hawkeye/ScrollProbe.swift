import AppKit
import ApplicationServices

/// Offsets in one view's own units. A missing reading is different from zero.
struct ScrollPosition {
    var x: CGFloat?
    var y: CGFloat?
    var anchor: CGPoint?

    /// Only take over when exactly one view moved in the requested direction.
    static func moved(_ direction: Nav.Direction, from before: [Self], to after: [Self]) -> Int? {
        let vertical = direction == .up || direction == .down
        let forward = direction == .down || direction == .right
        var match: Int?
        for (index, (old, new)) in zip(before, after).enumerated() {
            let delta: CGFloat
            if let a = vertical ? old.y : old.x, let b = vertical ? new.y : new.x {
                delta = b - a
            } else if let a = old.anchor, let b = new.anchor {
                // Content travels opposite the scroll. Never compare pixels to a bar's fraction.
                delta = vertical ? a.y - b.y : a.x - b.x
                guard abs(delta) >= 2 else { continue }
            } else { continue }
            guard forward ? delta > 0 : delta < 0 else { continue }
            guard match == nil else { return nil }
            match = index
        }
        return match
    }
}

/// Sample once as search opens, then only in response to plain arrows that reached the app.
/// All Accessibility and Page Reader calls run off the event tap's main thread.
struct ScrollProbe {
    private let window: Walker.Window
    let areas: [Target]
    private let anchors: [AXUIElement?]
    private let before: [ScrollPosition]

    init?() {
        let walker = Walker(query: "", everything: true)
        guard let window = walker.windows(.window).first, window.focused,
              Self.acceptsArrows(window), !Task.isCancelled else { return nil }
        walker.page = Search.snapshot(window)
        guard !Task.isCancelled else { return nil }
        let areas = walker.scrollAreas(window)
        guard !areas.isEmpty, !Task.isCancelled else { return nil }
        self.window = window
        self.areas = areas
        // For views without exposed scroll bars, follow the content under the center.
        let app = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        let anchors = areas.map { area -> AXUIElement? in
            guard let element = area.element else { return nil }
            var hit: AXUIElement?
            let frame = area.frame
            guard AXUIElementCopyElementAtPosition(app, Float(frame.midX), Float(frame.midY), &hit) == .success,
                  let hit, !CFEqual(hit, element) else { return nil }
            return hit
        }
        self.anchors = anchors
        before = Self.positions(areas, anchors: anchors, page: walker.page)
    }

    private static func acceptsArrows(_ window: Walker.Window) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid else { return false }
        let app = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let current = Walker.element(Walker.attribute(app, "AXFocusedWindow")), CFEqual(current, window.element),
              let frame = Walker.frame(current), Walker.close(frame, window.frame) else { return false }
        if let focus = Walker.element(Walker.attribute(app, "AXFocusedUIElement")),
           let role = Walker.attribute(focus, "AXRole") as? String,
           Walker.textRoles.contains(role) || ["AXSlider", "AXMenu", "AXMenuItem", "AXPopUpButton"].contains(role) {
            return false
        }
        return true
    }

    private static func positions(_ areas: [Target], anchors: [AXUIElement?], page: PageRead?) -> [ScrollPosition] {
        zip(areas, anchors).map { area, anchor in
            if let id = area.pageID {
                guard let current = page?.areas.first(where: { $0.pageID == id }),
                      Walker.close(area.frame, current.frame) else { return ScrollPosition() }
                return page?.offsets[id] ?? ScrollPosition()
            }
            guard let element = area.element else { return ScrollPosition() }
            func bar(_ name: String) -> CGFloat? {
                guard let bar = Walker.element(Walker.attribute(element, name)),
                      let value = Walker.attribute(bar, "AXValue") as? NSNumber else { return nil }
                return CGFloat(value.doubleValue)
            }
            return ScrollPosition(x: bar("AXHorizontalScrollBar"), y: bar("AXVerticalScrollBar"),
                                  anchor: anchor.flatMap(Walker.frame)?.origin)
        }
    }

    func moved(_ direction: Nav.Direction) async -> Int? {
        guard !Task.isCancelled, Self.acceptsArrows(window) else { return nil }
        let page = areas.contains { $0.pageID != nil } ? Search.snapshot(window) : nil
        let after = Self.positions(areas, anchors: anchors, page: page)
        guard Self.acceptsArrows(window) else { return nil }
        return ScrollPosition.moved(direction, from: before, to: after)
    }
}
