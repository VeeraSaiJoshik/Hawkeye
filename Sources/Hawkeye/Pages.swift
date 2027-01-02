import AppKit
import ApplicationServices

/// A web page as the Hawkeye Page Reader extension reads it, placed on screen. Inside `area`
/// (the page's viewport) Hawkeye takes clickable elements, scrolling boxes and matches from the
/// page instead of the Accessibility tree, except in `holes`: frames from other sites, which the
/// extension can't read.
struct PageRead {
    /// The page's viewport on screen, from its AXWebArea.
    let area: CGRect
    let holes: [CGRect]
    var partial = false
    var items: [Target] = []
    var areas: [Target] = []
    var offsets: [Int: ScrollPosition] = [:]
    var matches: [Target] = []
    /// Where elements asked for with `frames` are now, nil for those gone.
    var frames: [Int: CGRect?] = [:]

    func button(matching original: Target) -> Target? {
        guard let document = original.buttonDocument, let id = original.pageID else { return nil }
        return items.first { $0.canRepeatClick && $0.buttonDocument == document && $0.pageID == id }
    }

    /// A loading shell can answer with a viewport but no controls. A scroll box
    /// alone must not hide buttons (or vice versa) from the Accessibility walk.
    func replacesAX(scrolling: Bool = false) -> Bool {
        !partial && (scrolling ? !areas.isEmpty : !items.isEmpty || !matches.isEmpty)
    }

    func covers(_ point: CGPoint, scrolling: Bool = false) -> Bool {
        guard area.contains(point), !holes.contains(where: { $0.contains(point) }) else { return false }
        if !partial { return replacesAX(scrolling: scrolling) }
        // A time-limited read owns only the controls it actually returned.
        if scrolling { return areas.contains { $0.frame.contains(point) } }
        return items.contains { $0.frame.contains(point) } || matches.contains { $0.frame.contains(point) }
    }
}

/// Positions arrive in CSS pixels of the page's viewport. The viewport's place on screen comes
/// from Accessibility (Dia's sidebar and the toolbar can't be seen from the page), and the ratio
/// of its width in points to the page's width in CSS pixels is the page zoom.
struct PageGeometry: Equatable {
    let area: CGRect
    let scale: CGFloat

    /// The viewport that shows a page of this size: the one with the page's URL, else the only one
    /// shaped like it. Nil if none fits, as when the reader answered for another window.
    static func match(viewport: CGSize, url: String, among webAreas: [(frame: CGRect, url: String?)]) -> PageGeometry? {
        guard viewport.width > 0, viewport.height > 0 else { return nil }
        let bare = { (s: String) in s.split(separator: "#", maxSplits: 1).first.map(String.init) ?? s }
        func fit(_ frame: CGRect) -> PageGeometry? {
            let scale = frame.width / viewport.width
            guard scale > 0.2, scale < 6, abs(frame.height - viewport.height * scale) <= max(3, 0.01 * frame.height) else { return nil }
            return PageGeometry(area: frame, scale: scale)
        }
        if let same = webAreas.first(where: { $0.url.map(bare) == bare(url) }), let geometry = fit(same.frame) { return geometry }
        let shaped = webAreas.compactMap { fit($0.frame) }
        return shaped.count == 1 ? shaped[0] : nil
    }

    /// Some desktop hosts expose only the title bar to AX. Use the content
    /// below it only if Chromium and macOS agree on the enclosing window.
    static func desktop(viewport: CGSize, outer: [String: Any]?, window: CGRect?) -> PageGeometry? {
        guard let window, let outer, let x = number(outer["x"]), let y = number(outer["y"]),
              let w = number(outer["w"]), let h = number(outer["h"]),
              Walker.close(CGRect(x: x, y: y, width: w, height: h), window),
              viewport.width > 0, viewport.height > 0 else { return nil }
        let scale = window.width / viewport.width
        let height = viewport.height * scale
        guard (0.2...6).contains(scale), (-2...90).contains(window.height - height) else { return nil }
        return PageGeometry(area: CGRect(x: window.minX, y: window.maxY - height,
                                         width: window.width, height: height), scale: scale)
    }

    func screen(_ value: Any?) -> CGRect? {
        guard let r = value as? [String: Any], let x = Self.number(r["x"]), let y = Self.number(r["y"]),
              let w = Self.number(r["w"]), let h = Self.number(r["h"]) else { return nil }
        return CGRect(x: area.minX + x * scale, y: area.minY + y * scale, width: w * scale, height: h * scale)
    }

    func screenPoint(_ value: Any?) -> CGPoint? {
        guard let p = value as? [String: Any], let x = Self.number(p["x"]), let y = Self.number(p["y"]) else { return nil }
        return CGPoint(x: area.minX + x * scale, y: area.minY + y * scale)
    }

    static func number(_ value: Any?) -> CGFloat? { (value as? NSNumber).map { CGFloat($0.doubleValue) } }
}

enum Pages {
    /// Past this, Hawkeye goes on with Accessibility alone. Reading takes about 20 ms.
    static let timeout: TimeInterval = 0.4

    /// Asks the reader in a browser window's active tab. Only a browser's main window is asked:
    /// the reader answers for the active tab of the last focused window.
    static func read(_ op: String, query: String? = nil, ids: [Int] = [], pid: pid_t, window: AXUIElement,
                     appName: String, rank: Int) -> PageRead? {
        let desktop = DesktopReader.reader(for: pid)
        if desktop != nil {
            // Some embedded windows never report AXMain. Match the exact
            // focused window of the active application instead.
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let focused = Walker.element(Walker.attribute(AXUIElementCreateApplication(pid), "AXFocusedWindow")),
                  CFEqual(focused, window) else { return nil }
        } else {
            guard PageLink.available(for: pid), Walker.attribute(window, "AXMain") as? Bool == true else { return nil }
        }
        var body: [String: Any] = ["op": op]
        if let query { body["query"] = query }
        if !ids.isEmpty { body["ids"] = ids }
        // Ask the page while finding where it is on screen.
        let answered = DispatchSemaphore(value: 0)
        let box = Box()
        DispatchQueue.global(qos: .userInitiated).async {
            if let desktop {
                box.reply = desktop.request(body, timeout: timeout)
            } else {
                box.reply = PageLink.request(pid, body, timeout: timeout)
            }
            answered.signal()
        }
        // Usually the page is what is in the middle of the window: one hit test. Else, look for it.
        let likely = Self.webAreaAtCenter(of: window, pid: pid)
        guard answered.wait(timeout: .now() + timeout) == .success, let reply = box.reply, reply["error"] == nil,
              let viewport = reply["viewport"] as? [String: Any],
              let width = PageGeometry.number(viewport["w"]), let height = PageGeometry.number(viewport["h"]) else { return nil }
        let size = CGSize(width: width, height: height), url = reply["url"] as? String ?? ""
        guard let geometry = likely.flatMap({ PageGeometry.match(viewport: size, url: url, among: [$0]) })
                ?? PageGeometry.match(viewport: size, url: url, among: Self.webAreas(window))
                ?? desktop.flatMap({ _ in PageGeometry.desktop(viewport: size, outer: reply["outer"] as? [String: Any],
                                                               window: Walker.frame(window)) }) else { return nil }
        let page = build(reply, geometry, query: query, pid: pid, window: window, appName: appName, rank: rank)
        if let desktop, op == "snapshot", !page.items.isEmpty {
            DispatchQueue.main.async { desktop.onControls?() }
        }
        return page
    }

    private final class Box: @unchecked Sendable { var reply: [String: Any]? }

    /// Scrolls a box (or the page) by `dy` points, through the page itself.
    static func scroll(_ target: Target, dx: CGFloat, dy: CGFloat) {
        guard let id = target.pageID else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            _ = PageLink.request(target.pid, ["op": "scroll", "target": id, "dx": dx, "dy": dy], timeout: timeout)
        }
    }

    static func build(_ reply: [String: Any], _ geometry: PageGeometry, query: String?, pid: pid_t, window: AXUIElement,
                      appName: String, rank: Int) -> PageRead {
        var page = PageRead(area: geometry.area,
                            holes: (reply["holes"] as? [Any] ?? []).compactMap { geometry.screen($0) },
                            partial: reply["partial"] as? Bool == true)
        func target(_ item: [String: Any], role: String, frame: CGRect, kind: Target.Kind = .control) -> Target {
            var t = Target(element: nil, window: window, pid: pid, appName: appName,
                           label: item["label"] as? String ?? "", role: role, frame: frame, rank: rank,
                           quality: 0, kind: kind)
            t.pageID = (item["id"] as? NSNumber)?.intValue
            t.buttonDocument = item["buttonDocument"] as? String
            if let at = item["at"] as? [NSNumber], at.count == 2 {
                t.at = CGPoint(x: at[0].doubleValue, y: at[1].doubleValue)
            }
            return t
        }
        var boxes: [Int: CGRect] = [:]
        var edges: [Int: (top: Bool, bottom: Bool)] = [:]
        for case let item as [String: Any] in reply["areas"] as? [Any] ?? [] {
            guard let frame = geometry.screen(item["frame"])?.intersection(geometry.area), !frame.isNull else { continue }
            var area = target(item, role: "AXScrollArea", frame: frame, kind: .scroll)
            area.aim = geometry.screenPoint(item["aim"])
            if let id = area.pageID {
                boxes[id] = frame
                page.offsets[id] = ScrollPosition(x: PageGeometry.number(item["left"]), y: PageGeometry.number(item["top"]))
                if let top = page.offsets[id]?.y, let limit = PageGeometry.number(item["max"]), limit > 0, top >= 0 {
                    edges[id] = (top == 0, top >= limit)
                }
            }
            page.areas.append(area)
        }
        // Inner boxes first, in reading order, then the page itself.
        page.areas.sort { a, b in
            if (a.label == "Page") != (b.label == "Page") { return b.label == "Page" }
            return (a.frame.minY, a.frame.minX) < (b.frame.minY, b.frame.minX)
        }
        for case let item as [String: Any] in reply["items"] as? [Any] ?? [] {
            guard let frame = geometry.screen(item["shown"])?.intersection(geometry.area), !frame.isNull else { continue }
            var t = target(item, role: item["role"] as? String ?? "AXButton", frame: frame)
            if let id = (item["scroller"] as? NSNumber)?.intValue {
                t.scroller = boxes[id]
                t.scrollEdges = edges[id]
            }
            page.items.append(t)
        }
        if let query {
            // One match per element: the text that matches it best.
            var best: [Int: Int] = [:]
            for case let item as [String: Any] in reply["matches"] as? [Any] ?? [] {
                guard let frame = geometry.screen(item["frame"])?.intersection(geometry.area), !frame.isNull else { continue }
                var t = target(item, role: item["role"] as? String ?? "AXStaticText", frame: frame)
                t.quality = max(1, Match.quality(item["text"] as? String ?? "", query), Match.quality(t.label, query))
                t.tier = item["tier"] as? String == "icon" ? .icon : .text
                if let id = t.pageID, let i = best[id] {
                    let old = page.matches[i]
                    if (t.quality, -t.tier.rawValue) > (old.quality, -old.tier.rawValue) { page.matches[i] = t }
                    continue
                }
                if let id = t.pageID { best[id] = page.matches.count }
                page.matches.append(t)
            }
        }
        if let frames = reply["frames"] as? [String: Any] {
            for (key, value) in frames {
                guard let id = Int(key) else { continue }
                // Scrolled out of view counts as gone. (Assigning nil would drop the key instead.)
                let frame = geometry.screen(value)?.intersection(geometry.area)
                page.frames.updateValue(frame.flatMap { $0.isNull ? nil : $0 }, forKey: id)
            }
        }
        return page
    }

    /// The web page at the middle of a window, found by asking what is there and going up.
    static func webAreaAtCenter(of window: AXUIElement, pid: pid_t) -> (frame: CGRect, url: String?)? {
        guard let bounds = Walker.frame(window) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(bounds.midX), Float(bounds.midY), &hit) == .success else { return nil }
        var element = hit
        for _ in 0..<60 {
            guard let current = element else { return nil }
            if Walker.attribute(current, "AXRole") as? String == "AXWebArea" {
                // Frames inside a page are web areas too: the page is the outermost.
                var outer = current
                var parent = Walker.element(Walker.attribute(current, "AXParent"))
                for _ in 0..<60 {
                    guard let p = parent else { break }
                    if Walker.attribute(p, "AXRole") as? String == "AXWebArea" { outer = p }
                    if Walker.attribute(p, "AXRole") as? String == "AXWindow" { break }
                    parent = Walker.element(Walker.attribute(p, "AXParent"))
                }
                guard let frame = Walker.frame(outer) else { return nil }
                return (frame, Walker.attribute(outer, "AXURL").flatMap { ($0 as? URL)?.absoluteString ?? ($0 as? String) })
            }
            element = Walker.element(Walker.attribute(current, "AXParent"))
        }
        return nil
    }

    /// A window's web pages, without going into them: the browser's own controls hold only a few
    /// hundred elements.
    static func webAreas(_ window: AXUIElement) -> [(frame: CGRect, url: String?)] {
        let keys = ["AXRole", "AXChildren"] as CFArray
        var found: [(frame: CGRect, url: String?)] = []
        var stack: [(AXUIElement, Int)] = [(window, 0)]
        var nodes = 0
        while let (element, depth) = stack.popLast(), nodes < 4000 {
            nodes += 1
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, keys, AXCopyMultipleAttributeOptions(rawValue: 0), &raw) == .success,
                  let values = raw as? [Any], values.count == 2 else { continue }
            if values[0] as? String == "AXWebArea" {
                if let frame = Walker.frame(element) {
                    let url = Walker.attribute(element, "AXURL").flatMap { ($0 as? URL)?.absoluteString ?? ($0 as? String) }
                    found.append((frame, url))
                }
                continue
            }
            guard depth < 40 else { continue }
            for child in (values[1] as? [AXUIElement] ?? []).reversed() { stack.append((child, depth + 1)) }
        }
        return found
    }
}
