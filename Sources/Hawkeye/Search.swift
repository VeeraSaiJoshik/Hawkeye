import AppKit
import ApplicationServices

/// One pressable thing whose label matches the query.
struct Target {
    /// `scroll`: a scrollable area picked with ⌥←/→, scrolled rather than pressed.
    enum Kind { case control, menu, text, scroll, window }
    /// Match order: words you can read on screen first, then icons known only by their
    /// accessibility label or tooltip, then commands hidden in the menu bar.
    enum Tier: Int, Comparable {
        case text, icon, menu
        static func < (a: Tier, b: Tier) -> Bool { a.rawValue < b.rawValue }
    }

    /// The control or menu item. Nil for text found by OCR, which is clicked instead.
    let element: AXUIElement?
    let window: AXUIElement?
    let pid: pid_t
    let appName: String
    let label: String
    let role: String
    /// Global frame with a top-left origin (Accessibility and CGWindow coordinates).
    /// For a menu command, the frame of its menu in the menu bar.
    var frame: CGRect
    /// Window z-order: lower is nearer the front. The frontmost app always comes first.
    let rank: Int
    var quality: Int
    var kind: Kind = .control
    var tier: Tier = .text
    /// The menu path and shortcut, or where OCR text was found.
    var detail: String? = nil
    /// The visible part of the scrollable area this is in, if any.
    var scroller: CGRect? = nil
    /// Evidence for rechecking OCR-only text before a coordinate click.
    var word: ScreenText.Word? = nil
    /// Window navigation uses the exposed portion. The ring still outlines the whole window.
    var exposed: CGRect? = nil
    /// An element of a web page read by the Page Reader extension (no AX element): pressed by a
    /// click at its center, and followed after a scroll by asking the page where it went.
    var pageID: Int? = nil
    /// For a scrolling box in a page: a point where the wheel reaches it rather than a box inside.
    var aim: CGPoint? = nil
    /// For a page element: where to click it, as a fraction of its frame (so it survives a
    /// scroll), when its center is covered (by a sticky header, say). Nil: the center.
    var at: CGPoint? = nil

    /// Where a click lands on this target.
    var clickPoint: CGPoint {
        let at = at ?? CGPoint(x: 0.5, y: 0.5)
        return CGPoint(x: frame.minX + frame.width * at.x, y: frame.minY + frame.height * at.y)
    }
}

/// Picking a window's scrollable areas from candidate frames, kept free of Accessibility calls
/// so it can be tested. Candidates are native scroll areas, web pages and frames, and the
/// side-by-side columns of a web page (Chromium doesn't say which of its boxes scroll).
enum Panes {
    static let minWidth: CGFloat = 120
    static let minHeight: CGFloat = 80

    /// Children laid out as columns: at least two big boxes side by side, sharing most of their
    /// height. Boxes stacked top to bottom (messages in a chat, cards in a feed) are not panes.
    static func columns(_ frames: [CGRect]) -> [Int] {
        let big = frames.indices.filter { frames[$0].width >= 160 && frames[$0].height >= 200 }
        guard big.count >= 2 else { return [] }
        for a in big {
            for b in big where b > a {
                let x = frames[a].intersection(frames[b])
                let shared = min(frames[a].maxY, frames[b].maxY) - max(frames[a].minY, frames[b].minY)
                let overlapping = !x.isNull && x.width > 8
                if overlapping || shared < 0.5 * min(frames[a].height, frames[b].height) { return [] }
            }
        }
        return big
    }

    /// The areas to cycle through, in reading order (left to right, then top to bottom).
    /// A box that only wraps another (a scroll view around its web page, a panel around its
    /// frame) gives way to the inner one, and a box split into areas gives way to them.
    static func pick(_ frames: [CGRect]) -> [Int] {
        func area(_ r: CGRect) -> CGFloat { r.width * r.height }
        func inside(_ a: CGRect, _ b: CGRect) -> Bool { b.insetBy(dx: -4, dy: -4).contains(a) }
        var keep = frames.indices.filter { frames[$0].width >= minWidth && frames[$0].height >= minHeight }
        // Wrappers: the same area again, give or take a header.
        keep = keep.filter { i in
            !keep.contains { j in
                guard j != i, inside(frames[j], frames[i]), area(frames[j]) >= 0.85 * area(frames[i]) else { return false }
                return !inside(frames[i], frames[j]) || j > i // the same box twice: keep the later, inner one
            }
        }
        // Containers mostly covered by the areas inside them.
        keep = keep.filter { i in
            let covered = keep.filter { $0 != i && inside(frames[$0], frames[i]) }.map { area(frames[$0]) }.reduce(0, +)
            return covered < 0.7 * area(frames[i])
        }
        return keep.sorted { a, b in
            let x = frames[a], y = frames[b]
            return abs(x.minX - y.minX) > 8 ? x.minX < y.minX : x.minY < y.minY
        }
    }
}

/// Label matching and ordering, kept free of Accessibility calls so it can be tested.
enum Match {
    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// 3: the whole label. 2: starts a word. 1: anywhere. 0: no match.
    static func quality(_ label: String, _ query: String) -> Int {
        let q = normalize(query), text = normalize(label)
        guard !q.isEmpty, !text.isEmpty else { return 0 }
        let trimmed = text.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces).union(.symbols))
        if trimmed == q || text == q { return 3 }
        var best = 0
        var start = text.startIndex
        while let range = text.range(of: q, range: start..<text.endIndex) {
            if range.lowerBound == text.startIndex
                || !text[text.index(before: range.lowerBound)].isLetter && !text[text.index(before: range.lowerBound)].isNumber {
                best = 2
                break
            }
            best = 1
            start = text.index(after: range.lowerBound)
        }
        // A long passage that merely mentions the word is rarely what was meant.
        return text.count > 120 ? min(best, 1) : best
    }

    /// Each place the query appears in an OCR line, with the same quality scale.
    static func occurrences(of query: String, in line: String) -> [(range: Range<String.Index>, quality: Int)] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        let whole = quality(line, q) == 3
        var found: [(Range<String.Index>, Int)] = []
        var start = line.startIndex
        while found.count < 4,
              let range = line.range(of: q, options: [.caseInsensitive, .diacriticInsensitive], range: start..<line.endIndex) {
            let before = range.lowerBound == line.startIndex ? nil : line[line.index(before: range.lowerBound)]
            let wordStart = before.map { !$0.isLetter && !$0.isNumber } ?? true
            var score = whole ? 3 : wordStart ? 2 : 1
            if line.count > 120 { score = min(score, 1) }
            found.append((range, score))
            start = range.upperBound
        }
        return found
    }

    /// A menu shortcut as the menu shows it, e.g. ⇧⌘S. `modifiers` uses the AX bit flags:
    /// 1 shift, 2 option, 4 control, 8 no command.
    static func shortcut(_ key: String, modifiers: Int) -> String {
        guard !key.isEmpty else { return "" }
        var text = ""
        if modifiers & 4 != 0 { text += "⌃" }
        if modifiers & 2 != 0 { text += "⌥" }
        if modifiers & 1 != 0 { text += "⇧" }
        if modifiers & 8 == 0 { text += "⌘" }
        return text + key.uppercased()
    }

    /// Visible text before icons before menu commands; then front window first; inside a
    /// window, better matches, real controls, then reading order.
    static func ordered(_ targets: [Target]) -> [Target] {
        targets.sorted { a, b in
            if a.tier != b.tier { return a.tier < b.tier }
            if a.rank != b.rank { return a.rank < b.rank }
            if a.quality != b.quality { return a.quality > b.quality }
            let ca = Walker.controlRoles.contains(a.role), cb = Walker.controlRoles.contains(b.role)
            if ca != cb { return ca }
            if abs(a.frame.minY - b.frame.minY) > 4 { return a.frame.minY < b.frame.minY }
            return a.frame.minX < b.frame.minX
        }
    }
}

/// Arrow-key movement between controls, by position on screen.
enum Nav {
    enum Direction: Int, CaseIterable {
        case up, down, left, right
        var opposite: Direction {
            switch self {
            case .up: return .down
            case .down: return .up
            case .left: return .right
            case .right: return .left
            }
        }
    }

    /// The control to move to from `from`, or nil when nothing lies that way. Controls lined up
    /// with the current one (sharing a row for ←/→, a column for ↑/↓) win over nearer ones that
    /// are not; among those, the nearest center wins.
    static func pick(from: CGRect, _ direction: Direction, among candidates: [CGRect]) -> Int? {
        let center = CGPoint(x: from.midX, y: from.midY)
        var best: (index: Int, score: CGFloat)?
        for (index, c) in candidates.enumerated() {
            // Skip the control itself and anything wrapped around it (its row, its group).
            if c.contains(center) { continue }
            let along: CGFloat, gap: CGFloat, offset: CGFloat
            switch direction {
            case .right: along = c.midX - from.midX
            case .left: along = from.midX - c.midX
            case .down: along = c.midY - from.midY
            case .up: along = from.midY - c.midY
            }
            guard along > 1 else { continue }
            if direction == .left || direction == .right {
                gap = max(0, c.minY - from.maxY, from.minY - c.maxY)
                offset = abs(c.midY - from.midY)
            } else {
                gap = max(0, c.minX - from.maxX, from.minX - c.maxX)
                offset = abs(c.midX - from.midX)
            }
            let score = (gap > 0 ? 100_000 : 0) + along + 2 * gap + 0.2 * offset
            if best == nil || score < best!.score { best = (index, score) }
        }
        return best?.index
    }

    /// Where each arrow leads from each item: `links[item][direction.rawValue]`, nil at an edge.
    /// `pick` alone skips some items (one that always loses to a neighbour, one inside another),
    /// so those are spliced in: A→B becomes A→skipped→B. From any item, the arrows can then
    /// reach every other one.
    static func links(_ frames: [CGRect]) -> [[Int?]] {
        var links = frames.map { frame in Direction.allCases.map { pick(from: frame, $0, among: frames) } }
        guard frames.count > 1 else { return links }

        func distance(_ a: Int, _ b: Int) -> CGFloat {
            let dx = frames[b].midX - frames[a].midX, dy = frames[b].midY - frames[a].midY
            return dx * dx + dy * dy
        }
        func heading(_ a: Int, _ b: Int) -> Direction {
            let dx = frames[b].midX - frames[a].midX, dy = frames[b].midY - frames[a].midY
            return abs(dx) > abs(dy) ? (dx > 0 ? .right : .left) : (dy > 0 ? .down : .up)
        }
        /// Marks everything reachable from the item, along the links or (backward) against them.
        func spread(from start: Int, over next: [[Int]], into seen: inout [Bool]) {
            var stack = [start]
            seen[start] = true
            while let i = stack.popLast() {
                for j in next[i] where !seen[j] {
                    seen[j] = true
                    stack.append(j)
                }
            }
        }

        // Skipped items: put each on the way from its nearest reachable neighbour.
        var seen = [Bool](repeating: false, count: frames.count)
        spread(from: 0, over: links.map { $0.compactMap { $0 } }, into: &seen)
        while let skipped = seen.firstIndex(of: false) {
            let near = frames.indices.filter { seen[$0] }.min { distance($0, skipped) < distance($1, skipped) }!
            let way = heading(near, skipped)
            if let onward = links[near][way.rawValue] { links[skipped][way.rawValue] = onward }
            links[skipped][way.opposite.rawValue] = near
            links[near][way.rawValue] = skipped
            spread(from: skipped, over: links.map { $0.compactMap { $0 } }, into: &seen)
        }

        // Groups the arrows can enter but not leave: their topmost item has nothing above it, so
        // some arrow there leads nowhere. Let it lead to the nearest item outside.
        func returning() -> [Bool] {
            var back = [[Int]](repeating: [], count: frames.count)
            for (i, ways) in links.enumerated() { for j in ways { if let j { back[j].append(i) } } }
            var returns = [Bool](repeating: false, count: frames.count)
            spread(from: 0, over: back, into: &returns)
            return returns
        }
        var returns = returning()
        while let (item, way) = frames.indices.lazy.filter({ !returns[$0] }).compactMap({ i in
            links[i].firstIndex(where: { $0 == nil }).map { (i, $0) }
        }).first {
            links[item][way] = frames.indices.filter { returns[$0] }.min { distance($0, item) < distance($1, item) }
            returns = returning()
        }
        return links
    }
}

struct ElementKey: Hashable {
    let element: AXUIElement
    func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
    static func == (a: ElementKey, b: ElementKey) -> Bool { CFEqual(a.element, b.element) }
}

/// Walks the Accessibility trees of on-screen windows, front to back.
final class Walker {
    static let controlRoles: Set<String> = [
        "AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
        "AXDisclosureTriangle", "AXDockItem", "AXMenuItem", "AXMenuBarItem", "AXComboBox",
        "AXTextField", "AXSearchField", "AXColorWell"
    ]
    /// Containers that are clicked rather than pressed (sidebar and list rows).
    static let rowRoles: Set<String> = ["AXRow", "AXCell"]
    static let textRoles: Set<String> = ["AXTextField", "AXComboBox", "AXSearchField", "AXTextArea"]
    /// Roles that are clickable only if they say so: chats in Messages, icons in Finder, web
    /// elements with a click handler.
    private static let maybeRoles: Set<String> = ["AXGroup", "AXImage", "AXStaticText", "AXHeading", "AXUnknown",
                                                  "AXListItem", "AXGenericElement"]
    private static let clipRoles: Set<String> = ["AXScrollArea", "AXWebArea"]
    /// Title, description (an icon's accessibility label) and help (its tooltip) are all searched.
    private static let keys = ["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXHelp",
                               "AXPosition", "AXSize", "AXChildren"] as CFArray
    private static let menuKeys = ["AXTitle", "AXEnabled", "AXMenuItemCmdChar", "AXMenuItemCmdModifiers",
                                   "AXChildren"] as CFArray
    /// Menu commands of the frontmost app rank after its focused window, before its other windows.
    static let menuRank = -150_000

    struct Window {
        let element: AXUIElement
        let pid: pid_t
        let appName: String
        let frame: CGRect
        /// A visible piece of this window, even when its center is behind another window.
        let exposed: CGRect
        let rank: Int
        let cgIndex: Int
        /// The frontmost app's focused window: the one being worked in.
        var focused = false
    }

    private struct Ancestor {
        let element: AXUIElement
        let role: String
        let label: String
        let frame: CGRect
    }

    let query: String
    /// The page in the window being walked, read by the Page Reader: what it covers is taken from
    /// the page, so the walk leaves it out (and doesn't go into it at all if it was all read).
    var page: PageRead?
    /// Collect every visible control instead of matches, for arrow-key movement.
    private let everything: Bool
    private let deadline: Date
    private var cgFrames: [(index: Int, frame: CGRect)] = []
    private var displays: [CGRect] = []
    private var seen: Set<ElementKey> = []
    private var nodes = 0
    private var stopped = false

    init(query: String, everything: Bool = false, budget: TimeInterval = 3) {
        self.query = query
        self.everything = everything
        deadline = Date().addingTimeInterval(budget)
    }

    /// Ask Chromium and Electron apps to build their web accessibility trees. Their first
    /// answer can be partial, so this runs as soon as Hawkeye opens, while the query is typed.
    static func wake() {
        let mine = getpid()
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != mine {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.2)
            AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
    }

    /// On-screen windows of the current Space, frontmost app first, then by z-order. With the
    /// window scope, only the front app's focused window, unless it has none (the desktop, say):
    /// then every window.
    func windows(_ scope: Search.Scope = .screen) -> [Window] {
        allWindows(stopAtFocus: scope == .window)
    }

    /// Keep the full compositor list for occlusion, but don't wait on unrelated
    /// apps' AX servers when navigating controls inside a known app.
    func windows(of pid: pid_t) -> [Window] { allWindows(only: pid) }

    private func allWindows(only: pid_t? = nil, stopAtFocus: Bool = false) -> [Window] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let mine = getpid()
        var listed: [(pid: pid_t, frame: CGRect, index: Int)] = []
        for (index, entry) in info.enumerated() {
            let layer = entry[kCGWindowLayer as String] as? Int ?? 0
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t, pid != mine,
                  layer >= 0, layer < Int(CGWindowLevelForKey(.mainMenuWindow)),
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width > 24, frame.height > 24 else { continue }
            listed.append((pid, frame, index))
        }
        cgFrames = listed.map { ($0.index, $0.frame) }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        displays = ids.prefix(Int(count)).map { CGDisplayBounds($0) }

        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var pids: [pid_t] = (only ?? front).map { [$0] } ?? []
        if only == nil {
            for entry in listed where !pids.contains(entry.pid) { pids.append(entry.pid) }
        }

        var result: [Window] = []
        var used: Set<Int> = []
        for pid in pids {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.3)
            guard let axWindows = Self.attribute(app, "AXWindows") as? [AXUIElement] else { continue }
            let focused = Self.element(Self.attribute(app, "AXFocusedWindow"))
            let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "App"
            for window in axWindows {
                guard let frame = Self.frame(window),
                      let match = listed.first(where: {
                          $0.pid == pid && !used.contains($0.index) && Self.close($0.frame, frame)
                      }) else { continue } // minimized, hidden, or on another Space
                used.insert(match.index)
                // A window buried under others shows nothing to press.
                let covers = cgFrames.prefix { $0.index < match.index }.map(\.frame)
                guard let exposed = Self.exposedPart(of: frame, on: displays, behind: covers) else { continue }
                var rank = match.index
                let isFocused = pid == front && focused.map { CFEqual($0, window) } == true
                if pid == front { rank -= 100_000 }
                if isFocused { rank -= 100_000 }
                let candidate = Window(element: window, pid: pid, appName: name, frame: frame,
                                       exposed: exposed, rank: rank, cgIndex: match.index, focused: isFocused)
                if stopAtFocus && isFocused { return [candidate] }
                result.append(candidate)
            }
        }
        return result.sorted { $0.rank < $1.rank }
    }

    /// Matching targets in one window, best first. Only what can be seen counts: a target
    /// whose center is under another window, or off every display, is left out.
    func scan(_ window: Window) -> [Target] {
        guard Date() < deadline else { return [] }
        var found: [Target] = []
        let budget = min(deadline, Date().addingTimeInterval(1.2))
        nodes = 0
        stopped = false
        walk(window.element, depth: 0, clip: window.frame, scroller: nil, ancestor: nil, in: window, budget: budget, into: &found)
        found.removeAll { !visible(CGPoint(x: $0.frame.midX, y: $0.frame.midY), cgIndex: window.cgIndex) || fromPage($0.frame) }
        return Match.ordered(found)
    }

    /// Whether the page reader answers for what is here, instead of Accessibility.
    private func fromPage(_ frame: CGRect, scrolling: Bool = false) -> Bool {
        page?.covers(CGPoint(x: frame.midX, y: frame.midY), scrolling: scrolling) ?? false
    }

    /// The page's own elements that show: none hidden behind another window.
    func pageTargets(_ targets: [Target], in window: Window) -> [Target] {
        targets.filter { visible(CGPoint(x: $0.frame.midX, y: $0.frame.midY), cgIndex: window.cgIndex) }
    }

    /// True when the point is on a display and no window in front of this one covers it.
    func visible(_ point: CGPoint, cgIndex: Int) -> Bool {
        displays.contains { $0.contains(point) }
            && !cgFrames.contains { $0.index < cgIndex && $0.frame.contains(point) }
    }

    /// Subtract the windows in front from the on-display parts of a window. Sampling
    /// misses thin exposed edges. The largest remaining piece is a useful navigation anchor.
    static func exposedPart(of frame: CGRect, on displays: [CGRect], behind covers: [CGRect]) -> CGRect? {
        var parts = displays.map { frame.intersection($0) }.filter { !$0.isEmpty }
        for cover in covers where frame.intersects(cover) {
            var next: [CGRect] = []
            for part in parts {
                let cut = part.intersection(cover)
                if cut.isEmpty { next.append(part); continue }
                // Top and bottom strips span the full width. Left and right fill the middle.
                if cut.minY > part.minY {
                    next.append(CGRect(x: part.minX, y: part.minY, width: part.width, height: cut.minY - part.minY))
                }
                if cut.maxY < part.maxY {
                    next.append(CGRect(x: part.minX, y: cut.maxY, width: part.width, height: part.maxY - cut.maxY))
                }
                if cut.minX > part.minX {
                    next.append(CGRect(x: part.minX, y: cut.minY, width: cut.minX - part.minX, height: cut.height))
                }
                if cut.maxX < part.maxX {
                    next.append(CGRect(x: cut.maxX, y: cut.minY, width: part.maxX - cut.maxX, height: cut.height))
                }
            }
            parts = next
            if parts.isEmpty { return nil }
        }
        return parts.max { $0.width * $0.height < $1.width * $1.height }
    }

    private func walk(_ element: AXUIElement, depth: Int, clip: CGRect, scroller: CGRect?, ancestor: Ancestor?,
                      in window: Window, budget: Date, into found: inout [Target]) {
        nodes += 1
        if nodes >= 12_000 || nodes % 150 == 0 && Date() >= budget { stopped = true }
        guard !stopped, depth < 64 else { return }
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, Self.keys, AXCopyMultipleAttributeOptions(rawValue: 0), &raw) == .success,
              let values = raw as? [Any], values.count == 8 else { return }
        let role = values[0] as? String ?? ""
        let subrole = values[1] as? String ?? ""
        var frame = CGRect.null
        if let origin = Self.point(values[5]), let size = Self.size(values[6]) {
            frame = CGRect(origin: origin, size: size)
        }
        let sized = !frame.isNull && frame.width >= 2 && frame.height >= 2
        // Scrolled away or outside the window: nothing below is visible either.
        if sized && !frame.intersects(clip) { return }
        if role == "AXWebArea", let page, page.holes.isEmpty, page.replacesAX(), Self.close(frame, page.area) { return }

        // Each name with whether it is drawn as text (a title, a value, a placeholder) or only
        // describes an icon (its accessibility label or tooltip). Static text draws its label.
        let described: Target.Tier = role == "AXStaticText" ? .text : .icon
        var names: [(text: String, tier: Target.Tier)] = [(values[2], Target.Tier.text), (values[3], described),
                                                          (values[4], .icon)]
            .compactMap { value, tier in (value as? String).flatMap { $0.isEmpty ? nil : ($0, tier) } }
        if !everything, (values[2] as? String ?? "").isEmpty && (values[3] as? String ?? "").isEmpty {
            if role == "AXStaticText" || role == "AXPopUpButton" {
                if let value = Self.attribute(element, "AXValue") as? String, !value.isEmpty { names.insert((value, .text), at: 0) }
            } else if Self.textRoles.contains(role) && role != "AXTextArea" {
                if let hint = Self.attribute(element, "AXPlaceholderValue") as? String, !hint.isEmpty { names.append((hint, .text)) }
            }
        }
        let label = names.first?.text ?? ""
        // Whichever name matches best, preferring visible text on a tie.
        var matched = label, quality = 0, tier = Target.Tier.text
        for name in names where !everything {
            let score = Match.quality(name.text, query)
            if score > quality || score == quality && score > 0 && name.tier < tier {
                (matched, quality, tier) = (name.text, score, name.tier)
            }
        }

        let effectiveRole = subrole == "AXSearchField" ? "AXSearchField" : role
        let isControl = Self.controlRoles.contains(effectiveRole) || subrole == "AXTabButton"
        let isRow = Self.rowRoles.contains(role)
        var nextAncestor = ancestor
        if (isControl || isRow) && sized {
            nextAncestor = Ancestor(element: element, role: effectiveRole, label: label, frame: frame)
        }

        if everything {
            // Every control a press could reach; cells are left to their rows.
            if (isControl || role == "AXRow" || role == "AXTextArea") && sized && frame.intersects(clip) {
                add(element, role: effectiveRole, label: label, frame: frame, quality: 0, tier: .text,
                    scroller: scroller, in: window, into: &found)
            } else if ancestor == nil, sized, frame.intersects(clip), Self.maybeRoles.contains(role),
                      Self.plausible(role, label: label, frame: frame, in: window.frame) {
                let actions = Self.actions(element)
                if actions.contains("AXPress") || actions.contains("AXOpen") {
                    // Elements inside a scrolling list of a Catalyst app repeat its scroll actions.
                    let list = scroller == nil && actions.contains("AXScrollDownByPage")
                        ? Self.element(Self.attribute(element, "AXParent")).flatMap(Self.frame) : nil
                    add(element, role: role, label: label, frame: frame, quality: 0, tier: .text,
                        scroller: scroller ?? list, in: window, into: &found)
                    nextAncestor = Ancestor(element: element, role: role, label: label, frame: frame)
                }
            }
        } else if quality > 0, sized, frame.intersects(clip) {
            if isControl || isRow {
                add(element, role: effectiveRole, label: matched, frame: frame, quality: quality, tier: tier,
                    in: window, into: &found)
            } else if let ancestor, ancestor.frame.intersects(clip) {
                add(ancestor.element, role: ancestor.role, label: ancestor.label.isEmpty ? matched : ancestor.label,
                    frame: ancestor.frame, quality: quality, tier: tier, in: window, into: &found)
            } else if let pressable = Self.pressable(from: element) {
                add(pressable.element, role: pressable.role, label: matched, frame: pressable.frame,
                    quality: quality, tier: tier, in: window, into: &found)
            }
        }

        var childClip = clip
        if Self.clipRoles.contains(role) && sized { childClip = clip.intersection(frame) }
        if childClip.isNull { return }
        let childScroller = Self.clipRoles.contains(role) && sized ? childClip : scroller
        var children = values[7] as? [AXUIElement] ?? []
        if role == "AXTable" || role == "AXOutline" || role == "AXList" {
            // Long lists list every row; only the visible ones matter.
            if let visible = Self.attribute(element, "AXVisibleRows") as? [AXUIElement] { children = visible }
            else if let visible = Self.attribute(element, "AXVisibleChildren") as? [AXUIElement] { children = visible }
        }
        for child in children {
            walk(child, depth: depth + 1, clip: childClip, scroller: childScroller, ancestor: nextAncestor, in: window, budget: budget, into: &found)
        }
    }

    /// Whether something that may be clickable looks like one thing to click. Web apps put a click
    /// handler on the whole page, and Catalyst apps call every line of text pressable.
    private static func plausible(_ role: String, label: String, frame: CGRect, in window: CGRect) -> Bool {
        guard frame.width >= 12, frame.height >= 12,
              frame.width * frame.height <= 0.2 * window.width * window.height else { return false }
        return role != "AXStaticText" || (!label.isEmpty && frame.height >= 24)
    }

    private func add(_ element: AXUIElement, role: String, label: String, frame: CGRect, quality: Int,
                     tier: Target.Tier, scroller: CGRect? = nil, in window: Window, into found: inout [Target]) {
        let key = ElementKey(element: element)
        if seen.contains(key) {
            // A control matched through several texts keeps its best quality, and counts as
            // text if any of them is drawn (a button's visible caption beats its icon label).
            if let i = found.firstIndex(where: { $0.element.map { CFEqual($0, element) } ?? false }) {
                found[i].quality = max(found[i].quality, quality)
                found[i].tier = min(found[i].tier, tier)
            }
            return
        }
        seen.insert(key)
        found.append(Target(element: element, window: window.element, pid: window.pid, appName: window.appName,
                            label: label.trimmingCharacters(in: .whitespacesAndNewlines), role: role, frame: frame,
                            rank: window.rank, quality: quality, tier: tier, scroller: scroller))
    }

    /// Every visible control in a window, for moving between them with the arrow keys.
    func controls(_ window: Window) -> [Target] {
        var found: [Target] = []
        nodes = 0
        stopped = false
        walk(window.element, depth: 0, clip: window.frame, scroller: nil, ancestor: nil, in: window,
             budget: Date().addingTimeInterval(1.5), into: &found)
        return found.filter { visible(CGPoint(x: $0.frame.midX, y: $0.frame.midY), cgIndex: window.cgIndex) && !fromPage($0.frame) }
            + pageTargets(page?.items ?? [], in: window)
    }

    /// The scrollable areas of a window, visible and in reading order (see `Panes`).
    func scrollAreas(_ window: Window) -> [Target] {
        let keys = ["AXRole", "AXTitle", "AXDescription", "AXPosition", "AXSize", "AXChildren"] as CFArray
        typealias Node = (element: AXUIElement, role: String, label: String, frame: CGRect, children: [AXUIElement])
        func read(_ element: AXUIElement) -> Node? {
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, keys, AXCopyMultipleAttributeOptions(rawValue: 0), &raw) == .success,
                  let values = raw as? [Any], values.count == 6,
                  let origin = Self.point(values[3]), let size = Self.size(values[4]) else { return nil }
            let label = [values[1], values[2]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
            return (element, values[0] as? String ?? "", label, CGRect(origin: origin, size: size),
                    values[5] as? [AXUIElement] ?? [])
        }
        var found: [(element: AXUIElement, label: String, frame: CGRect)] = []
        let budget = Date().addingTimeInterval(1.2)
        nodes = 0
        stopped = false
        // Catalyst apps (Messages) have no AXScrollArea: a plain group that scrolls says so in its
        // actions. Everything inside repeats them, so only the outermost one counts.
        func scrolls(_ element: AXUIElement) -> Bool {
            !Self.actions(element).isDisjoint(with: ["AXScrollDownByPage", "AXScrollUpByPage",
                                                     "AXScrollLeftByPage", "AXScrollRightByPage"])
        }
        func visit(_ node: Node, depth: Int, clip: CGRect, web: Bool, inScroller: Bool) {
            nodes += 1
            if nodes >= 12_000 || nodes % 100 == 0 && Date() >= budget { stopped = true }
            guard !stopped, depth < 80 else { return }
            if node.role == "AXWebArea", let page = self.page, page.holes.isEmpty,
               page.replacesAX(scrolling: true), Self.close(node.frame, page.area) { return }
            let web = web || node.role == "AXWebArea"
            if node.role == "AXScrollArea" || node.role == "AXWebArea" { found.append((node.element, node.label, node.frame)) }
            var inScroller = inScroller || node.role == "AXScrollArea"
            if !web, !inScroller, node.role == "AXGroup", scrolls(node.element) {
                found.append((node.element, node.label, node.frame))
                inScroller = true
            }
            let clip = node.role == "AXScrollArea" || node.role == "AXWebArea" ? clip.intersection(node.frame) : clip
            guard !clip.isNull else { return }
            // Boxes too small to hold an area are not opened.
            let children = node.children.compactMap(read).filter {
                $0.frame.width >= Panes.minWidth && $0.frame.height >= Panes.minHeight && $0.frame.intersects(clip)
            }
            if web {
                for i in Panes.columns(children.map(\.frame)) {
                    found.append((children[i].element, children[i].label, children[i].frame))
                }
            }
            for child in children { visit(child, depth: depth + 1, clip: clip, web: web, inScroller: inScroller) }
        }
        if let root = read(window.element) { visit(root, depth: 0, clip: window.frame, web: false, inScroller: false) }
        // Only what is on screen: the part inside the window, with its center not covered.
        let shown = found.map { $0.frame.intersection(window.frame) }
        return Panes.pick(shown).compactMap { i in
            let frame = shown[i]
            guard visible(CGPoint(x: frame.midX, y: frame.midY), cgIndex: window.cgIndex),
                  !fromPage(frame, scrolling: true) else { return nil }
            return Target(element: found[i].element, window: window.element, pid: window.pid, appName: window.appName,
                          label: found[i].label, role: "AXScrollArea", frame: frame, rank: window.rank,
                          quality: 0, kind: .scroll)
        } + pageTargets(page?.areas ?? [], in: window)
    }

    /// Enabled commands in an app's menu bar whose titles match, searched through submenus.
    func menuCommands(pid: pid_t) -> [Target] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        guard let bar = Self.element(Self.attribute(app, "AXMenuBar")) else { return [] }
        let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "App"
        var found: [Target] = []
        nodes = 0
        for top in Self.attribute(bar, "AXChildren") as? [AXUIElement] ?? [] {
            guard let title = Self.attribute(top, "AXTitle") as? String, !title.isEmpty,
                  let frame = Self.frame(top) else { continue }
            collectMenu(top, path: [title], barFrame: frame, pid: pid, appName: name, depth: 0, into: &found)
        }
        return found.enumerated().sorted {
            ($0.element.quality, -$0.offset) > ($1.element.quality, -$1.offset)
        }.map(\.element)
    }

    private func collectMenu(_ parent: AXUIElement, path: [String], barFrame: CGRect, pid: pid_t,
                             appName: String, depth: Int, into found: inout [Target]) {
        guard depth < 4, Date() < deadline else { return }
        for menu in Self.attribute(parent, "AXChildren") as? [AXUIElement] ?? []
        where Self.attribute(menu, "AXRole") as? String == "AXMenu" {
            for item in Self.attribute(menu, "AXChildren") as? [AXUIElement] ?? [] {
                nodes += 1
                guard nodes < 3_000 else { return }
                var raw: CFArray?
                guard AXUIElementCopyMultipleAttributeValues(item, Self.menuKeys, AXCopyMultipleAttributeOptions(rawValue: 0), &raw) == .success,
                      let values = raw as? [Any], values.count == 5,
                      let title = values[0] as? String, !title.isEmpty else { continue } // separators
                if !(values[4] as? [AXUIElement] ?? []).isEmpty {
                    collectMenu(item, path: path + [title], barFrame: barFrame, pid: pid, appName: appName,
                                depth: depth + 1, into: &found)
                    continue
                }
                guard values[1] as? Bool != false else { continue }
                let quality = Match.quality(title, query)
                guard quality > 0 else { continue }
                let keys = Match.shortcut(values[2] as? String ?? "", modifiers: values[3] as? Int ?? 0)
                found.append(Target(element: item, window: nil, pid: pid, appName: appName, label: title,
                                    role: "AXMenuItem", frame: barFrame, rank: Self.menuRank, quality: quality,
                                    kind: .menu, tier: .menu,
                                    detail: "Menu: " + path.joined(separator: " › ") + (keys.isEmpty ? "" : "   " + keys)))
            }
        }
    }

    /// A clickable web element (a `div` with a click handler) around matching text.
    private static func pressable(from element: AXUIElement) -> (element: AXUIElement, role: String, frame: CGRect)? {
        var current: AXUIElement? = element
        for _ in 0..<4 {
            guard let node = current else { return nil }
            var names: CFArray?
            if AXUIElementCopyActionNames(node, &names) == .success,
               let actions = names as? [String], actions.contains("AXPress"),
               let frame = frame(node), frame.width >= 2 {
                return (node, attribute(node, "AXRole") as? String ?? "AXGroup", frame)
            }
            current = self.element(attribute(node, "AXParent"))
        }
        return nil
    }

    // MARK: Accessibility helpers

    static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    static func actions(_ element: AXUIElement) -> Set<String> {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return Set(names as? [String] ?? [])
    }

    static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let origin = point(attribute(element, "AXPosition")),
              let size = size(attribute(element, "AXSize")) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func point(_ value: Any?) -> CGPoint? {
        guard let value, CFGetTypeID(value as CFTypeRef) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
    }

    private static func size(_ value: Any?) -> CGSize? {
        guard let value, CFGetTypeID(value as CFTypeRef) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size : nil
    }

    static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 4 && abs(a.minY - b.minY) <= 4
            && abs(a.width - b.width) <= 4 && abs(a.height - b.height) <= 4
    }
}

/// Runs a search off the main thread. Each window's matches, the frontmost app's menu
/// commands and the OCR hits are delivered as they are ready; the model orders them.
final class Search {
    /// What a search covers: the window being worked in (the ⌘ double tap), or every visible
    /// window (a long hold of ⌘, or Esc twice).
    enum Scope { case window, screen }

    private let queue = DispatchQueue(label: "Hawkeye.search", qos: .userInitiated)
    private var generation = 0

    // Accessed on the main thread. Replacing the cache isolates a new session from
    // detached Vision work that may still be finishing for the previous one.
    private var cache = OCRCache()
    private var warmup: Task<Void, Never>?
    private var nextCheck: TimeInterval = 0

    func invalidateOCR() {
        warmup?.cancel()
        warmup = nil
        cache = OCRCache()
        nextCheck = 0
    }

    /// Check on activation and at most twice a second as the user edits. Never poll an
    /// idle window. Return always checks current pixels and can join the same Vision task.
    func prepareOCR(_ scope: Scope) {
        let now = ProcessInfo.processInfo.systemUptime
        guard warmup == nil, now >= nextCheck else { return }
        nextCheck = now + 0.5
        warmup = Task.detached(priority: .userInitiated) { [weak self, cache] in
            if !Task.isCancelled, Permissions.screenRecording {
                let windows = scope == .window ? Walker(query: "").windows(scope) : []
                let region = windows.count == 1 ? windows.first?.frame : nil
                _ = await ScreenText.find(nil, windows: [], region: region, cache: cache)
            }
            await MainActor.run { [weak self] in
                if !Task.isCancelled { self?.warmup = nil }
            }
        }
    }

    func run(_ query: String, scope: Scope, found: @escaping ([Target]) -> Void, done: @escaping () -> Void) {
        warmup?.cancel()
        warmup = nil
        generation += 1
        let token = generation
        queue.async { [weak self, cache] in
            let deliver = { (matches: [Target]) in
                guard !matches.isEmpty else { return }
                DispatchQueue.main.async { if self?.generation == token { found(matches) } }
            }
            let walker = Walker(query: query)
            let windows = walker.windows(scope)
            // In a window, only what shows of that window counts, so the read is cropped to it
            // and text covered by another window is dropped.
            let only = scope == .window && windows.count == 1 ? windows.first : nil
            // OCR runs alongside the Accessibility walk and finds text it can't see.
            let ocr = DispatchGroup()
            ocr.enter()
            Task.detached { [weak self] in
                defer { ocr.leave() }
                guard await MainActor.run(body: { [weak self] in self?.generation == token }) else { return }
                var hits = await ScreenText.find(query, windows: windows, region: only?.frame, cache: cache)
                if let only {
                    hits.removeAll { hit in
                        !(hit.window.map { CFEqual($0, only.element) } ?? false)
                            || !walker.visible(CGPoint(x: hit.frame.midX, y: hit.frame.midY), cgIndex: only.cgIndex)
                    }
                }
                deliver(hits)
            }
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            var menusDone = front == nil
            for window in windows {
                if !menusDone && window.rank > Walker.menuRank, let front {
                    menusDone = true
                    deliver(walker.menuCommands(pid: front))
                }
                walker.page = Pages.read("find", query: query, pid: window.pid, window: window.element,
                                         appName: window.appName, rank: window.rank)
                deliver(walker.pageTargets(walker.page?.matches ?? [], in: window) + walker.scan(window))
                walker.page = nil
            }
            if !menusDone, let front { deliver(walker.menuCommands(pid: front)) }
            // Let a new query or a scroll refresh use the AX queue immediately. Only the
            // first of completion and timeout can close this generation on the main queue.
            let finish = { [weak self] in
                guard let self, self.generation == token else { return }
                self.generation += 1
                done()
            }
            ocr.notify(queue: .main, execute: finish)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: finish)
        }
    }

    func cancel() { generation += 1 }

    /// Where each target is now, after a scroll: nil when it can't be followed (OCR text) or
    /// has left its window. Menu commands and scrollable areas stay put.
    func reframe(_ targets: [Target], done: @escaping ([CGRect?]) -> Void) {
        queue.async {
            // Elements of a page: asked where they went, one request per browser window.
            var moved: [Int: CGRect?] = [:]
            let pages = Dictionary(grouping: targets.filter { $0.pageID != nil && $0.kind != .scroll }) { $0.pid }
            for (pid, group) in pages {
                guard let window = group.first?.window,
                      let page = Pages.read("frames", ids: group.compactMap(\.pageID), pid: pid, window: window,
                                            appName: group[0].appName, rank: group[0].rank) else { continue }
                moved.merge(page.frames) { $1 }
            }
            let frames = targets.map { target -> CGRect? in
                if target.kind == .menu || target.kind == .scroll { return target.frame }
                if let id = target.pageID { return moved[id] ?? nil }
                guard let element = target.element, let frame = Walker.frame(element) else { return nil }
                if let window = target.window, let bounds = Walker.frame(window),
                   !bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) { return nil }
                return frame
            }
            DispatchQueue.main.async { done(frames) }
        }
    }

    /// ⌘⇧Tab uses the same visibility rules as screen search. Keep individual windows
    /// of one app separate and retain the AX reference so Return raises the exact one.
    func visibleWindows(done: @escaping ([Target]) -> Void) {
        queue.async {
            let targets = Self.switchableWindows().map(Self.windowTarget)
            DispatchQueue.main.async { done(targets) }
        }
    }

    /// The visible windows ⌃⌘ + arrow moves between, the one it starts from, and where each arrow
    /// leads, by the same exposed pieces ⌘⇧Tab moves between.
    struct WindowMap {
        var windows: [Target] = []
        /// The frontmost app's focused window, else its first one. Nil on the desktop, say.
        var current: Int?
        /// `links[window][direction.rawValue]`, nil at an edge.
        var links: [[Int?]] = []

        /// Where an arrow leads from the current window. With none, the frontmost window.
        func next(_ direction: Nav.Direction) -> Target? {
            guard let current else { return windows.first }
            return links[current][direction.rawValue].map { windows[$0] }
        }

        /// The windows one arrow press reaches from the current window, and by which arrows.
        var arrows: [Int: [Nav.Direction]] {
            guard let current else { return [:] }
            var arrows: [Int: [Nav.Direction]] = [:]
            for direction in Nav.Direction.allCases {
                if let i = links[current][direction.rawValue], i != current { arrows[i, default: []].append(direction) }
            }
            return arrows
        }
    }

    func windowMap(done: @escaping (WindowMap) -> Void) {
        queue.async {
            let windows = Self.switchableWindows()
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let map = WindowMap(windows: windows.map(Self.windowTarget),
                                current: windows.firstIndex(where: \.focused) ?? (windows.first?.pid == front ? 0 : nil),
                                links: Nav.links(windows.map(\.exposed)))
            DispatchQueue.main.async { done(map) }
        }
    }

    /// Windows you can switch to: not minimized, and of an app with a Dock icon. Background
    /// helpers (Grammarly's invisible overlay, say) draw windows nobody means to switch to.
    private static func switchableWindows() -> [Walker.Window] {
        Walker(query: "").windows(.screen).filter {
            NSRunningApplication(processIdentifier: $0.pid)?.activationPolicy == .regular
                && Walker.attribute($0.element, "AXMinimized") as? Bool != true
        }
    }

    /// Keeps the AX window, so focusing raises that exact window even among one app's windows.
    private static func windowTarget(_ window: Walker.Window) -> Target {
        let title = Walker.attribute(window.element, "AXTitle") as? String ?? ""
        return Target(element: window.element, window: window.element, pid: window.pid,
                      appName: window.appName, label: title.isEmpty ? window.appName : title,
                      role: "AXWindow", frame: window.frame, rank: window.rank, quality: 0,
                      kind: .window, detail: title.isEmpty ? "Window" : window.appName, exposed: window.exposed)
    }

    /// The front app's focused window, every visible control in it, and where to start moving
    /// from: its focused control if that is a small, visible one.
    /// `following`: an element whose new frame is reported as `start` instead, after a scroll.
    func frontControls(following: Target? = nil,
                       done: @escaping (_ window: AXUIElement?, _ bounds: CGRect, _ start: CGRect?, _ items: [Target]) -> Void) {
        queue.async {
            let walker = Walker(query: "", everything: true)
            guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  let window = walker.windows(of: pid).first else {
                DispatchQueue.main.async { done(nil, .zero, nil, []) }
                return
            }
            walker.page = Self.snapshot(window)
            let items = walker.controls(window)
            if let following {
                let frame = following.pageID.map { id in items.first { $0.pageID == id }?.frame }
                    ?? following.element.flatMap(Walker.frame)
                DispatchQueue.main.async { done(window.element, window.frame, frame, items) }
                return
            }
            var start: CGRect?
            let app = AXUIElementCreateApplication(pid)
            if let focused = Walker.element(Walker.attribute(app, "AXFocusedUIElement")),
               let frame = Walker.frame(focused), frame.height < 200, frame.width < 800,
               window.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                start = frame
            }
            DispatchQueue.main.async { done(window.element, window.frame, start, items) }
        }
    }

    /// The front app's focused window and its scrollable areas, for ⌥←/→.
    func scrollAreas(done: @escaping (_ window: AXUIElement?, _ areas: [Target]) -> Void) {
        queue.async {
            let walker = Walker(query: "", everything: true)
            guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  let window = walker.windows(of: pid).first else {
                DispatchQueue.main.async { done(nil, []) }
                return
            }
            walker.page = Self.snapshot(window)
            let areas = walker.scrollAreas(window)
            DispatchQueue.main.async { done(window.element, areas) }
        }
    }

    /// Every visible control in one window, for the arrow keys.
    func controls(in window: AXUIElement, done: @escaping ([Target]) -> Void) {
        queue.async {
            let walker = Walker(query: "", everything: true)
            var items: [Target] = []
            var pid: pid_t = 0
            if AXUIElementGetPid(window, &pid) == .success,
               let found = walker.windows(of: pid).first(where: { CFEqual($0.element, window) }) {
                walker.page = Self.snapshot(found)
                items = walker.controls(found)
            }
            DispatchQueue.main.async { done(items) }
        }
    }

    /// The clickable elements and scrolling boxes of the page in a browser window, if its reader answers.
    static func snapshot(_ window: Walker.Window) -> PageRead? {
        Pages.read("snapshot", pid: window.pid, window: window.element, appName: window.appName, rank: window.rank)
    }
}
