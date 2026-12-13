import AppKit
import ApplicationServices

/// One pressable thing whose label matches the query.
struct Target {
    enum Kind { case control, menu, text }

    /// The control or menu item. Nil for text found by OCR, which is clicked instead.
    let element: AXUIElement?
    let window: AXUIElement?
    let pid: pid_t
    let appName: String
    let label: String
    let role: String
    /// Global frame with a top-left origin (Accessibility and CGWindow coordinates).
    /// For a menu command, the frame of its menu in the menu bar.
    let frame: CGRect
    /// Window z-order: lower is nearer the front. The frontmost app always comes first.
    let rank: Int
    var quality: Int
    var kind: Kind = .control
    var occluded = false
    /// The menu path and shortcut, or where OCR text was found.
    var detail: String? = nil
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

    /// Front window first; inside a window, better matches, real controls, then reading order.
    static func ordered(_ targets: [Target]) -> [Target] {
        targets.sorted { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            if a.quality != b.quality { return a.quality > b.quality }
            let ca = Walker.controlRoles.contains(a.role), cb = Walker.controlRoles.contains(b.role)
            if ca != cb { return ca }
            if abs(a.frame.minY - b.frame.minY) > 4 { return a.frame.minY < b.frame.minY }
            return a.frame.minX < b.frame.minX
        }
    }
}

private struct ElementKey: Hashable {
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
        let rank: Int
        let cgIndex: Int
    }

    private struct Ancestor {
        let element: AXUIElement
        let role: String
        let label: String
        let frame: CGRect
    }

    let query: String
    private let deadline: Date
    private var cgFrames: [(index: Int, frame: CGRect)] = []
    private var seen: Set<ElementKey> = []
    private var nodes = 0
    private var stopped = false

    init(query: String, budget: TimeInterval = 3) {
        self.query = query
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

    /// On-screen windows of the current Space, frontmost app first, then by z-order.
    func windows() -> [Window] {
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

        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var pids: [pid_t] = front.map { [$0] } ?? []
        for entry in listed where !pids.contains(entry.pid) { pids.append(entry.pid) }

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
                var rank = match.index
                if pid == front {
                    rank -= 100_000
                    if let focused, CFEqual(focused, window) { rank -= 100_000 }
                }
                result.append(Window(element: window, pid: pid, appName: name, frame: frame,
                                     rank: rank, cgIndex: match.index))
            }
        }
        return result.sorted { $0.rank < $1.rank }
    }

    /// Matching targets in one window, best first.
    func scan(_ window: Window) -> [Target] {
        guard Date() < deadline else { return [] }
        var found: [Target] = []
        let budget = min(deadline, Date().addingTimeInterval(1.2))
        nodes = 0
        stopped = false
        walk(window.element, depth: 0, clip: window.frame, ancestor: nil, in: window, budget: budget, into: &found)
        for i in found.indices {
            let center = CGPoint(x: found[i].frame.midX, y: found[i].frame.midY)
            found[i].occluded = cgFrames.contains { $0.index < window.cgIndex && $0.frame.contains(center) }
        }
        return Match.ordered(found)
    }

    private func walk(_ element: AXUIElement, depth: Int, clip: CGRect, ancestor: Ancestor?,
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

        var names = [values[2], values[3], values[4]].compactMap { $0 as? String }.filter { !$0.isEmpty }
        if (values[2] as? String ?? "").isEmpty && (values[3] as? String ?? "").isEmpty {
            if role == "AXStaticText" || role == "AXPopUpButton" {
                if let value = Self.attribute(element, "AXValue") as? String, !value.isEmpty { names.insert(value, at: 0) }
            } else if Self.textRoles.contains(role) && role != "AXTextArea" {
                if let hint = Self.attribute(element, "AXPlaceholderValue") as? String, !hint.isEmpty { names.append(hint) }
            }
        }
        let label = names.first ?? ""
        // Whichever name matches best: the visible title, an icon's label, or its tooltip.
        var matched = label, quality = 0
        for name in names {
            let score = Match.quality(name, query)
            if score > quality { (matched, quality) = (name, score) }
        }

        let effectiveRole = subrole == "AXSearchField" ? "AXSearchField" : role
        let isControl = Self.controlRoles.contains(effectiveRole) || subrole == "AXTabButton"
        let isRow = Self.rowRoles.contains(role)
        var nextAncestor = ancestor
        if (isControl || isRow) && sized {
            nextAncestor = Ancestor(element: element, role: effectiveRole, label: label, frame: frame)
        }

        if quality > 0, sized, frame.intersects(clip) {
            if isControl || isRow {
                add(element, role: effectiveRole, label: matched, frame: frame, quality: quality, in: window, into: &found)
            } else if let ancestor, ancestor.frame.intersects(clip) {
                add(ancestor.element, role: ancestor.role, label: ancestor.label.isEmpty ? matched : ancestor.label,
                    frame: ancestor.frame, quality: quality, in: window, into: &found)
            } else if let pressable = Self.pressable(from: element) {
                add(pressable.element, role: pressable.role, label: matched, frame: pressable.frame,
                    quality: quality, in: window, into: &found)
            }
        }

        var childClip = clip
        if Self.clipRoles.contains(role) && sized { childClip = clip.intersection(frame) }
        if childClip.isNull { return }
        var children = values[7] as? [AXUIElement] ?? []
        if role == "AXTable" || role == "AXOutline" || role == "AXList" {
            // Long lists list every row; only the visible ones matter.
            if let visible = Self.attribute(element, "AXVisibleRows") as? [AXUIElement] { children = visible }
            else if let visible = Self.attribute(element, "AXVisibleChildren") as? [AXUIElement] { children = visible }
        }
        for child in children {
            walk(child, depth: depth + 1, clip: childClip, ancestor: nextAncestor, in: window, budget: budget, into: &found)
        }
    }

    private func add(_ element: AXUIElement, role: String, label: String, frame: CGRect, quality: Int,
                     in window: Window, into found: inout [Target]) {
        let key = ElementKey(element: element)
        if seen.contains(key) {
            // Keep the best label quality for a control matched through several texts.
            if let i = found.firstIndex(where: { $0.element.map { CFEqual($0, element) } ?? false }),
               found[i].quality < quality {
                found[i].quality = quality
            }
            return
        }
        seen.insert(key)
        found.append(Target(element: element, window: window.element, pid: window.pid, appName: window.appName,
                            label: label.trimmingCharacters(in: .whitespacesAndNewlines), role: role, frame: frame,
                            rank: window.rank, quality: quality))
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
                                    kind: .menu,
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

    private static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 4 && abs(a.minY - b.minY) <= 4
            && abs(a.width - b.width) <= 4 && abs(a.height - b.height) <= 4
    }
}

/// Runs a search off the main thread. Each window's matches, the frontmost app's menu
/// commands and the OCR hits are delivered as they are ready; the model orders them.
final class Search {
    private let queue = DispatchQueue(label: "Hawkeye.search", qos: .userInitiated)
    private var generation = 0

    func run(_ query: String, found: @escaping ([Target]) -> Void, done: @escaping () -> Void) {
        generation += 1
        let token = generation
        queue.async { [weak self] in
            let deliver = { (matches: [Target]) in
                guard !matches.isEmpty else { return }
                DispatchQueue.main.async { if self?.generation == token { found(matches) } }
            }
            let walker = Walker(query: query)
            let windows = walker.windows()
            // OCR runs alongside the Accessibility walk and finds text it can't see.
            let ocr = DispatchGroup()
            ocr.enter()
            Task.detached {
                deliver(await ScreenText.find(query, windows: windows))
                ocr.leave()
            }
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            var menusDone = front == nil
            for window in windows {
                if !menusDone && window.rank > Walker.menuRank, let front {
                    menusDone = true
                    deliver(walker.menuCommands(pid: front))
                }
                deliver(walker.scan(window))
            }
            if !menusDone, let front { deliver(walker.menuCommands(pid: front)) }
            _ = ocr.wait(timeout: .now() + 5)
            DispatchQueue.main.async { if self?.generation == token { done() } }
        }
    }

    func cancel() { generation += 1 }
}
