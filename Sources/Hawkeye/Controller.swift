import AppKit
import ApplicationServices

/// Hawkeye mode: double tap ⌘ → type a word → Return → arrow keys through the matches (⌘⇧ +
/// arrow to any nearby control) → Return presses, then the bubble returns for the next command until Esc.
/// The double tap searches the window being worked in; a long hold of ⌘, or Esc twice, the
/// whole screen. ⌃⌘S highlights the window's scrollable areas instead: arrows choose one, Return
/// locks onto it, and then the arrows scroll it.
final class Controller {
    let tap = KeyTap()
    let model = Model()
    private let overlay = Overlay()
    private let search = Search()
    private var closing: DispatchWorkItem?
    /// Every visible control of the window the arrows are moving in, fetched on the first arrow.
    private var navWindow: AXUIElement?
    private var navItems: [Target] = []
    private var navLoading = false
    private var reframing: DispatchWorkItem?
    /// The front window's scrollable areas, fetched on the first ⌥←/→. Kept across scrolls
    /// (they don't move when their content does); dropped on a press, a search or closing.
    private var areas: [Target] = []
    private var areasLoading = false
    /// Counts requests for a window's scrollable areas, so a late answer is dropped.
    private var collecting = 0

    init() {
        tap.onActivate = { [weak self] scope in self?.activate(scope) }
        tap.onCommand = { [weak self] command in self?.handle(command) }
        tap.onEnter = { [weak self] mode in self?.enter(mode) }
        tap.takesArrows = { [weak self] in
            guard let self else { return false }
            return self.model.phase == .targeting || self.model.mode != .search
        }
    }

    var isOpen: Bool { model.phase != .hidden && model.phase != .leaving }
    /// The scrollable area the arrow keys scroll, if any: one picked with ⌥←/→, or locked with Return.
    private var selectedArea: Target? {
        guard model.phase == .targeting, model.mode != .scroll || model.locked, let target = model.current?.target, target.kind == .scroll else { return nil }
        return target
    }
    /// Screen Recording is asked for once per launch, not on every double tap.
    private var askedForScreen = false
    /// Set when the double tap asked for Accessibility, so Screen Recording is asked for next.
    private(set) var settingUp = false

    /// The query that was open when Esc closed Hawkeye, for a second Esc to search again with.
    private var closedQuery = ""

    /// The ⌘ double tap (`.window`) or long hold (`.screen`). Missing permissions are asked for
    /// first: Accessibility (without it nothing works), then Screen Recording (no OCR without it).
    func activate(_ scope: Search.Scope) {
        guard Permissions.accessibility, tap.running else {
            settingUp = true
            notice("Turn on Hawkeye in Accessibility")
            Permissions.requestAccessibility()
            return
        }
        open(scope)
        askForScreenRecording()
    }

    /// After Accessibility comes on: continue with Screen Recording if it is missing.
    func accessibilityGranted() {
        guard settingUp else { return }
        settingUp = false
        askForScreenRecording()
    }

    private func askForScreenRecording() {
        guard !Permissions.screenRecording, !askedForScreen else { return }
        askedForScreen = true
        if isOpen { model.message = "OCR needs Screen Recording" }
        Permissions.requestScreenRecording()
    }

    /// A bubble with one line of text that closes by itself, for when Hawkeye can't run yet.
    private func notice(_ text: String) {
        guard !isOpen else { return }
        closing?.cancel()
        model.begin(on: NSScreen.main ?? NSScreen.screens[0])
        model.notice = text
        overlay.show(model)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [model] in
            if model.phase == .emerging { model.phase = .typing }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            guard let self, self.model.notice == text, self.isOpen else { return }
            self.close()
        }
    }

    func open(_ scope: Search.Scope = .window) {
        guard !isOpen else { return }
        closing?.cancel()
        tap.capturing = true
        model.begin(on: NSScreen.main ?? NSScreen.screens[0])
        model.scope = scope
        overlay.show(model)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [model] in
            if model.phase == .emerging { model.phase = .typing }
        }
        DispatchQueue.global(qos: .userInitiated).async { Walker.wake() }
    }

    /// ⌃⌘S: highlight every scrollable area of the window being worked in. Again to close.
    func enter(_ mode: Model.Mode) {
        guard Permissions.accessibility else { return }
        if isOpen && model.mode == mode { return close() }
        if isOpen {
            clearSearch()
            model.scope = .window
        } else {
            open(.window)
        }
        model.query = ""
        model.message = nil
        model.locked = false
        model.mode = mode
        model.searching = true
        collecting += 1
        let token = collecting
        search.scrollAreas { [weak self] _, found in
            guard let self, self.collecting == token, self.isOpen, self.model.mode == .scroll else { return }
            self.model.searching = false
            self.showAreas(found)
        }
    }

    private func showAreas(_ found: [Target]) {
        guard !found.isEmpty else {
            model.message = "Nothing scrolls here"
            model.shakes += 1
            return
        }
        // Start on the area under the pointer (the innermost, if they nest), else the largest.
        func size(_ i: Int) -> CGFloat { found[i].frame.width * found[i].frame.height }
        let mouse = CGEvent(source: nil)?.location ?? .zero
        let start = found.indices.filter { found[$0].frame.contains(mouse) }.min { size($0) < size($1) }
            ?? found.indices.max { size($0) < size($1) }!
        model.show(found.enumerated().map { i, area in
            var area = area
            area.detail = "\(area.appName) · scroll area \(i + 1) of \(found.count)"
            return area
        }, selecting: start)
        model.phase = .targeting
        if found.count == 1 { lockArea() } // nothing to choose between
    }

    /// Return on an area: from here the arrow keys scroll it, and so does the trackpad.
    private func lockArea() {
        guard let area = model.current?.target else { return }
        model.locked = true
        point(at: area.frame)
    }

    /// Drop the results and go back to the query bar.
    private func clearSearch() {
        search.cancel()
        collecting += 1
        model.searching = false
        model.clearResults()
        model.locked = false
        forgetControls()
        areas = []
        model.phase = .typing
    }

    func handle(_ command: KeyCommand) {
        switch (model.phase, command) {
        case (.typing, .type(let text)), (.emerging, .type(let text)):
            if model.mode != .search { // typing always searches
                clearSearch()
                model.mode = .search
            }
            model.query += text
            model.message = nil
        case (.typing, .backspace):
            if !model.query.isEmpty { model.query.removeLast() }
            model.message = nil
        case (.typing, .clear):
            model.query = ""
            model.message = nil
        case (.typing, .submit):
            submit()
        case (.typing, .arrow(let direction)), (.targeting, .arrow(let direction)):
            if model.mode == .search { step(direction) } else { move(direction) }
        case (.typing, .area(let offset)), (.targeting, .area(let offset)):
            if model.mode == .search { cycleArea(offset) }
        case (.targeting, .move(let direction)):
            move(direction)
        case (_, .scrolled):
            scrolled()
        case (.targeting, .submit) where model.mode == .scroll:
            if !model.locked { lockArea() }
        case (.targeting, .submit):
            if selectedArea != nil { model.shakes += 1 } else { pressSelected() } // areas aren't clicked
        case (.targeting, .backspace), (.targeting, .clear), (.targeting, .type):
            // Back to the query: edit it and search again.
            clearSearch()
            model.mode = .search
            if case .type(let text) = command { model.query += text }
            if command == .backspace, !model.query.isEmpty { model.query.removeLast() }
            if command == .clear { model.query = "" }
        case (.pressing, .type(let text)):
            // Already typing the next command while the press animates.
            model.reset()
            model.phase = .typing
            model.query = text
        case (_, .escape):
            if model.locked, model.targets.count > 1 {
                model.locked = false // back to choosing an area
                return
            }
            guard model.mode == .search else { return close() }
            // In a window, a second Esc right away searches the whole screen instead.
            let scope = model.scope
            closedQuery = model.query
            close()
            if scope == .window { tap.awaitSecondEscape() }
        case (_, .widen):
            widen()
        case (_, .cancel):
            close()
        default:
            break
        }
    }

    /// Search the whole screen: Esc twice, or a long hold of ⌘ while Hawkeye is open. The query
    /// is kept and searched again; after Esc, Hawkeye opens again with it.
    private func widen() {
        let query = isOpen ? model.query : closedQuery
        if isOpen {
            guard model.scope == .window else { return }
            clearSearch()
            model.mode = .search
        } else {
            guard Permissions.accessibility, tap.running else { return }
            open(.screen)
        }
        model.scope = .screen
        model.message = nil
        model.query = query
        if !query.trimmingCharacters(in: .whitespaces).isEmpty { submit() }
    }

    func submit() {
        let query = model.query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        model.clearResults()
        forgetControls()
        areas = []
        model.message = nil
        model.searching = true
        search.run(query, scope: model.scope, found: { [weak self] matches in
            guard let self, self.model.searching else { return }
            self.model.add(matches)
            if self.model.phase == .typing { self.model.phase = .targeting }
        }, done: { [weak self] in
            guard let self, self.model.searching else { return }
            self.model.searching = false
            if self.model.targets.isEmpty {
                if !Permissions.screenRecording {
                    self.model.message = "No match · OCR needs Screen Recording"
                } else {
                    self.model.message = self.model.scope == .window ? "Not in this window · esc esc for all" : "No match on screen"
                }
                self.model.shakes += 1
            }
        })
    }

    /// Press, pulse the ring, then fly back to the notch for the next command. Keys stay
    /// captured the whole time; only Esc (or a double tap of ⌘) ends the chain.
    private func pressSelected() {
        guard let target = model.current?.target else { return }
        search.cancel()
        model.searching = false
        model.phase = .pressing
        forgetControls() // the press may change what is on screen
        areas = []
        Presser.press(target)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [model] in
            guard model.phase == .pressing else { return }
            model.reset()
            model.phase = .typing
        }
    }

    /// A plain arrow key: the nearest highlighted match that way. Menu commands have no place of
    /// their own on screen: they follow past the edge of the matches, one after the other, and
    /// lead back to the best match. On a scrollable area, scroll it.
    private func move(_ direction: Nav.Direction) {
        guard model.phase == .targeting, let current = model.current else { return }
        if selectedArea != nil { return scroll(direction) }
        if current.target.kind == .menu {
            model.move(direction == .down || direction == .right ? 1 : -1) // menus sort last, so this wraps to the best match
        } else if let i = model.neighbour(direction) ?? model.targets.firstIndex(where: { $0.target.kind == .menu }) {
            model.select(i)
        } else if model.focus != nil {
            model.move(1) // back to the match the ⌘⇧ arrows started from
        } else {
            model.shakes += 1 // nothing further that way
        }
    }

    /// ⌘⇧ + arrow: move the ring to the nearest control that way, in the same window. With
    /// nothing selected yet (the query bubble is up), start in the front app's window, from its
    /// focused control, else the mouse pointer, else a corner. Menu commands have no window, so
    /// there the arrows step through the matches instead.
    private func step(_ direction: Nav.Direction) {
        guard model.phase == .typing || model.phase == .targeting else { return }
        if model.phase == .targeting, let from = model.current?.target {
            guard from.kind != .menu, let window = from.window else {
                model.move(direction == .down || direction == .right ? 1 : -1)
                return
            }
            // From a scrollable area, start at its edge, so the arrows move to the controls inside it.
            let start = from.kind == .scroll ? Self.corner(of: from.frame, for: direction) : from.frame
            if let navWindow, CFEqual(navWindow, window) { return land(direction, from: start) }
            guard !navLoading else { return }
            navLoading = true
            search.controls(in: window) { [weak self] items in
                guard let self else { return }
                self.navLoading = false
                self.navWindow = window
                self.navItems = items
                guard self.model.phase == .targeting, self.model.current?.target.frame == from.frame else { return }
                self.land(direction, from: start)
            }
            return
        }
        guard !navLoading else { return }
        navLoading = true
        search.frontControls { [weak self] window, bounds, start, items in
            guard let self else { return }
            self.navLoading = false
            guard let window, self.model.phase == .typing else { return }
            self.navWindow = window
            self.navItems = items
            let mouse = CGEvent(source: nil)?.location ?? .zero
            let from = start ?? (bounds.contains(mouse) ? CGRect(origin: mouse, size: CGSize(width: 1, height: 1))
                                                        : Self.corner(of: bounds, for: direction))
            self.land(direction, from: from)
        }
    }

    /// A point just inside the corner the arrows move away from.
    private static func corner(of bounds: CGRect, for direction: Nav.Direction) -> CGRect {
        let point = direction == .up || direction == .left
            ? CGPoint(x: bounds.maxX - 1, y: bounds.maxY - 1) : CGPoint(x: bounds.minX, y: bounds.minY)
        return CGRect(origin: point, size: CGSize(width: 1, height: 1))
    }

    /// ⌥←/→: put the ring on the front window's previous or next scrollable area. The first
    /// press picks the area under the pointer (else the first or last one); then it cycles.
    private func cycleArea(_ offset: Int) {
        guard model.phase == .typing || model.phase == .targeting else { return }
        if !areas.isEmpty { return selectArea(offset) }
        guard !areasLoading else { return }
        areasLoading = true
        search.scrollAreas { [weak self] _, found in
            guard let self else { return }
            self.areasLoading = false
            guard self.model.phase == .typing || self.model.phase == .targeting else { return }
            self.areas = found
            self.selectArea(offset)
        }
    }

    private func selectArea(_ offset: Int) {
        guard !areas.isEmpty else {
            model.message = "No scrollable area here"
            model.shakes += 1
            return
        }
        let index: Int
        if let current = selectedArea, let i = areas.firstIndex(where: { $0.frame == current.frame }) {
            index = (i + offset + areas.count) % areas.count
        } else {
            let mouse = CGEvent(source: nil)?.location ?? .zero
            index = areas.firstIndex { $0.frame.contains(mouse) } ?? (offset > 0 ? 0 : areas.count - 1)
        }
        var area = areas[index]
        area.detail = "\(area.appName) · scroll area \(index + 1) of \(areas.count)"
        model.message = nil
        model.land(on: area)
        model.phase = .targeting
        // Scrolling goes to what is under the pointer, so the trackpad scrolls this area too.
        point(at: area.frame)
    }

    private func point(at frame: CGRect) {
        guard let mouse = CGEvent(source: nil)?.location, !frame.insetBy(dx: 8, dy: 8).contains(mouse) else { return }
        CGWarpMouseCursorPosition(CGPoint(x: frame.midX, y: frame.midY))
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    /// An arrow on a selected area: a short burst of small scroll steps there, so held keys glide.
    private func scroll(_ direction: Nav.Direction) {
        guard let area = selectedArea else { return }
        point(at: area.frame)
        let location = CGEvent(source: nil)?.location ?? CGPoint(x: area.frame.midX, y: area.frame.midY)
        let step: Int32 = direction == .down || direction == .right ? -15 : 15
        let sideways = direction == .left || direction == .right
        for i in 0..<6 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.012) {
                guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                          wheel1: sideways ? 0 : step, wheel2: sideways ? step : 0, wheel3: 0) else { return }
                event.location = location
                event.setIntegerValueField(.eventSourceUserData, value: KeyTap.marker)
                event.post(tap: .cghidEventTap)
            }
        }
        scrolled()
    }

    private func land(_ direction: Nav.Direction, from: CGRect) {
        guard let i = Nav.pick(from: from, direction, among: navItems.map(\.frame)) else {
            model.shakes += 1 // nothing further that way
            return
        }
        model.land(on: navItems[i])
        model.phase = .targeting
    }

    /// The app scrolled under Hawkeye: once it settles, move the highlights with their controls.
    private func scrolled() {
        guard model.mode != .scroll else { return } // areas stay put when their content moves
        forgetControls()
        reframing?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.model.phase == .targeting else { return }
            let shown = self.model.targets + (self.model.focus.map { [$0] } ?? [])
            self.search.reframe(shown.map(\.target)) { [weak self] frames in
                guard let self, self.model.phase == .targeting else { return }
                self.model.reframe(shown, frames)
            }
        }
        reframing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    private func forgetControls() {
        navWindow = nil
        navItems = []
    }

    func close() {
        guard model.phase != .hidden else { return }
        areas = []
        collecting += 1
        tap.capturing = false
        search.cancel()
        model.searching = false
        model.phase = .leaving
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.model.phase == .leaving else { return }
            self.model.phase = .hidden
            self.overlay.hide()
        }
        closing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }
}
