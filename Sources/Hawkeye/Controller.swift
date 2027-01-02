import AppKit
import ApplicationServices

/// Hawkeye mode: double tap ⌘ → type a word → Return → arrow keys through the matches (⌘⇧ +
/// arrow to any nearby control) → Return presses, then the bubble returns for the next command until Esc.
/// The double tap searches the window being worked in; a long hold of ⌘, or Esc twice, the
/// whole screen. ⌃⌘S highlights the window's scrollable areas instead: arrows choose one, Return
/// locks onto it, and then the arrows scroll it. A triple tap of ⌘ highlights every clickable
/// element: arrows move, Return clicks, and it stays open for the next one.
final class Controller {
    static let continuousClickingKey = "continuousClicking"
    private var continuousClicking: Bool { UserDefaults.standard.bool(forKey: Self.continuousClickingKey) }
    private var repeatPress: Task<Void, Never>?
    var onWillOpen: (() -> Void)?
    let tap = KeyTap()
    let model = Model()
    private let overlay = Overlay()
    private let search = Search()
    private var closing: DispatchWorkItem?
    private var textPress: Task<Void, Never>?
    private var windowFocus: Task<Void, Never>?
    private var pendingArrows: [Nav.Direction] = []
    /// Every visible control of the window the arrows are moving in, fetched on the first arrow.
    private var navWindow: AXUIElement?
    private var navItems: [Target] = []
    private var navLoading = false
    private var reframing: DispatchWorkItem?
    /// The front window's scrollable areas, fetched on the first ⌥←/→. Kept across scrolls
    /// (they don't move when their content does); dropped on a press, a search or closing.
    private var areas: [Target] = []
    private var areasLoading = false
    private var scrollProbe: Task<ScrollProbe?, Never>?
    private var arrowCheck: (direction: Nav.Direction, task: Task<Void, Never>)?
    /// Counts requests for a window's scrollable areas or clickable elements, so a late answer is dropped.
    private var collecting = 0
    private var refreshing: DispatchWorkItem?
    /// True while an arrow key at the edge of the page scrolls it to find more.
    private var reaching = false
    /// ⌃⌘ + arrow presses waiting for the window before them to come forward.
    private var focusQueue: [Nav.Direction] = []
    private var focusing = false
    /// The map of windows ⌃⌘ + arrow can reach, shown while ⌃⌘ is held.
    private let windowPeek = Peek()
    private var peekDelay: DispatchWorkItem?
    /// Counts requests for the window map, so a late answer is dropped.
    private var peekToken = 0

    init() {
        tap.onActivate = { [weak self] scope in self?.activate(scope) }
        tap.onCommand = { [weak self] command in self?.handle(command) }
        tap.onFocus = { [weak self] direction in self?.focusWindow(direction) }
        tap.onPeek = { [weak self] event in self?.peek(event) }
        tap.onEnter = { [weak self] mode in
            guard let self, self.ready() else { return }
            self.enter(mode)
        }
        tap.choosingWindow = { [weak self] in self?.model.mode == .windows }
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
    /// Set when Hawkeye asked for Accessibility, so Screen Recording is asked for as soon as it comes on.
    private(set) var settingUp = false

    /// The query that was open when Esc closed Hawkeye, for a second Esc to search again with.
    private var closedQuery = ""

    /// The ⌘ double tap (`.window`) or long hold (`.screen`). Opens only once every permission is on.
    func activate(_ scope: Search.Scope) {
        guard ready() else { return }
        open(scope)
    }

    /// Asks for the first missing permission, every time Hawkeye is activated without it:
    /// Accessibility (without it nothing works), then Screen Recording (no OCR without it).
    /// Hawkeye doesn't open meanwhile: the Settings pane comes to the front, so a window search
    /// would land in it, and the overlay would hold the keyboard while the switch is turned on.
    private func ready() -> Bool {
        onWillOpen?()
        guard Permissions.accessibility, tap.running else {
            settingUp = true
            notice("Turn on Hawkeye in Accessibility")
            Permissions.requestAccessibility()
            return false
        }
        guard Permissions.screenRecording else {
            // macOS reports a new grant only to a fresh launch, so this shows until a relaunch.
            notice("Turn on Screen Recording, then relaunch")
            Permissions.requestScreenRecording()
            return false
        }
        return true
    }

    /// After Accessibility comes on: continue with Screen Recording if it is missing.
    func accessibilityGranted() {
        guard settingUp else { return }
        settingUp = false
        guard !Permissions.screenRecording else { return }
        notice("Turn on Screen Recording, then relaunch")
        Permissions.requestScreenRecording()
    }

    /// A bubble with one line of text that closes by itself, for when Hawkeye can't run yet.
    /// A bubble already showing a notice takes the new text.
    private func notice(_ text: String) {
        if isOpen {
            guard model.notice != nil else { return }
            model.notice = text
        } else {
            closing?.cancel()
            model.begin(on: NSScreen.main ?? NSScreen.screens[0])
            model.notice = text
            overlay.show(model)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [model] in
                if model.phase == .emerging { model.phase = .typing }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            guard let self, self.model.notice == text, self.isOpen else { return }
            self.close()
        }
    }

    func open(_ scope: Search.Scope = .window, mode: Model.Mode = .search) {
        guard !isOpen else { return }
        closing?.cancel()
        tap.capturing = true
        model.begin(on: NSScreen.main ?? NSScreen.screens[0])
        model.scope = scope
        model.mode = mode
        overlay.show(model)
        if mode == .search {
            search.prepareOCR(scope)
            prepareScrollProbe()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [model] in
            if model.phase == .emerging { model.phase = .typing }
        }
        DispatchQueue.global(qos: .userInitiated).async { Walker.wake() }
    }

    /// Enter a keyboard navigation mode. Repeating its shortcut closes the overlay.
    func enter(_ mode: Model.Mode) {
        guard Permissions.accessibility else { return }
        if isOpen && model.mode == mode { return close() }
        if isOpen {
            clearSearch()
            search.invalidateOCR()
            model.scope = .window
        } else {
            open(.window, mode: mode)
        }
        model.query = ""
        model.notice = nil
        model.message = nil
        model.locked = false
        model.mode = mode
        model.searching = true
        if mode == .windows { return collectWindows() }
        if mode == .click {
            return collectClickables(initial: true)
        }
        collecting += 1
        let token = collecting
        search.scrollAreas { [weak self] _, found in
            guard let self, self.collecting == token, self.isOpen, self.model.mode == .scroll else { return }
            self.model.searching = false
            self.showAreas(found)
        }
    }

    /// ⌃⌘ + arrow: focus the nearest visible window that way, straight away, without opening
    /// Hawkeye. It needs only Accessibility, which the tap already has. Bringing a window forward
    /// takes a moment, so quick presses wait their turn and each starts from the last one's window.
    func focusWindow(_ direction: Nav.Direction) {
        guard Permissions.accessibility, focusQueue.count < 4 else { return }
        peekDelay?.cancel()
        windowPeek.wanted = true
        focusQueue.append(direction)
        if !focusing { focusNext() }
    }

    private func focusNext() {
        guard !focusQueue.isEmpty else {
            focusing = false
            return refreshPeek() // the ring follows to the window now in front
        }
        focusing = true
        let direction = focusQueue.removeFirst()
        search.windowMap { [weak self] map in
            guard let self else { return }
            if self.windowPeek.wanted { self.windowPeek.show(map) }
            guard let target = map.next(direction) else {
                self.windowPeek.bump()
                return self.focusNext() // nothing that way
            }
            // Off the main thread: bringing an app forward waits on the main queue.
            Task { @MainActor [weak self] in
                _ = await Presser.focusWindow(target)
                self?.focusNext()
            }
        }
    }

    /// Holding ⌃⌘ alone for a moment shows every window ⌃⌘ + arrow can reach, the active one
    /// ringed. The wait keeps it from flashing up for ⌃⌘ shortcuts (⌃⌘S, ⌃⌘Q, ⌃⌘F, ⌃⌘Space).
    private func peek(_ event: KeyTap.Peek) {
        peekDelay?.cancel()
        switch event {
        case .hold:
            guard !isOpen, tap.switching == .off else { return }
            let delay = DispatchWorkItem { [weak self] in
                guard let self, !self.isOpen, self.tap.switching == .off else { return }
                self.windowPeek.wanted = true
                self.refreshPeek()
            }
            peekDelay = delay
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: delay)
        case .other, .release:
            peekToken += 1
            windowPeek.hide()
        }
    }

    /// `--peek-demo`: the window map, as holding ⌃⌘ shows it, for screenshots.
    func showPeek() {
        windowPeek.wanted = true
        refreshPeek()
    }

    private func refreshPeek() {
        guard windowPeek.wanted, !focusing else { return }
        peekToken += 1
        let token = peekToken
        search.windowMap { [weak self] map in
            guard let self, self.peekToken == token, self.windowPeek.wanted, !self.focusing else { return }
            self.windowPeek.show(map)
        }
    }

    /// ⌘⇧Tab outlines windows in place. Other apps keep focus until Return.
    private func collectWindows() {
        collecting += 1
        let token = collecting
        search.visibleWindows { [weak self] windows in
            guard let self, self.collecting == token, self.isOpen, self.model.mode == .windows else { return }
            self.model.searching = false
            guard !windows.isEmpty else {
                self.model.notice = "No visible windows"
                self.model.shakes += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    if self?.collecting == token { self?.close() }
                }
                return
            }
            self.model.show(windows, selecting: 0)
            self.model.phase = .targeting
            for direction in self.pendingArrows { self.move(direction) }
            self.pendingArrows.removeAll()
        }
    }

    private func chooseWindow() {
        guard let shown = model.current, shown.target.kind == .window else { return }
        model.phase = .pressing
        model.searching = true
        windowFocus = Task { @MainActor [weak self] in
            let focused = await Presser.focusWindow(shown.target)
            guard let self, !Task.isCancelled, self.model.phase == .pressing,
                  self.model.current?.id == shown.id else { return }
            self.windowFocus = nil
            self.model.searching = false
            guard focused else {
                // A window may have closed or refused focus since the picker was opened.
                self.model.clearResults()
                self.model.query = ""
                self.model.phase = .typing
                self.model.message = "Window unavailable"
                self.model.shakes += 1
                self.model.searching = true
                return self.collectWindows()
            }
            let query = self.model.query
            let screen = shown.windowAnchor.flatMap { point in NSScreen.screens.first { $0.frame.contains(point) } }
            self.model.begin(on: screen ?? NSScreen.main ?? NSScreen.screens[0])
            self.model.scope = .window
            self.model.phase = .typing
            self.model.query = query
            self.search.prepareOCR(.window)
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

    /// Highlight every clickable element. The ring stays on `current` if it is still there, else
    /// goes to what is nearest to it; at first, to the focused control or the mouse pointer.
    private func collectClickables(keeping current: Target? = nil, initial: Bool = false) {
        collecting += 1
        let token = collecting
        search.frontControls { [weak self] _, bounds, focused, items in
            guard let self, self.collecting == token, self.isOpen, self.model.mode == .click else { return }
            // A cold AX tree can take over a second. Starting the follow-up scan
            // earlier invalidates the first result before it ever reaches the UI.
            if initial { self.refreshClickables(after: 1) }
            self.model.searching = false
            guard !items.isEmpty else {
                self.pendingArrows.removeAll()
                self.model.clearResults()
                self.model.phase = .typing
                self.model.message = "Nothing to click here"
                self.model.shakes += 1
                return
            }
            self.model.message = nil
            let mouse = CGEvent(source: nil)?.location ?? .zero
            let pointer = CGRect(origin: bounds.contains(mouse) ? mouse : CGPoint(x: bounds.midX, y: bounds.midY), size: .zero)
            let same = current?.element.flatMap { element in
                items.firstIndex { $0.element.map { CFEqual($0, element) } ?? false }
            } ?? current?.pageID.flatMap { id in items.firstIndex { $0.pageID == id } }
            self.model.show(items, selecting: same ?? Self.nearest(to: current?.frame ?? focused ?? pointer, among: items))
            self.model.phase = .targeting
            for direction in self.pendingArrows { self.move(direction) }
            self.pendingArrows.removeAll()
        }
    }

    private static func nearest(to frame: CGRect, among items: [Target]) -> Int {
        items.indices.min { a, b in
            hypot(items[a].frame.midX - frame.midX, items[a].frame.midY - frame.midY)
                < hypot(items[b].frame.midX - frame.midX, items[b].frame.midY - frame.midY)
        } ?? 0
    }

    /// Look again shortly: the page scrolled, or a click may have changed what is there.
    private func refreshClickables(after delay: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isOpen, self.model.mode == .click, !self.reaching else { return }
            self.collectClickables(keeping: self.model.current?.target)
        }
        refreshing?.cancel()
        refreshing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// ↑/↓ among the clickable elements, where the next one that way would leave the scrolling page
    /// or list (or there is none): scroll it half a page first, and go on to what comes into view.
    /// If it was already at its end, go to `next`.
    private func reach(_ direction: Nav.Direction, else next: Int?) {
        guard let current = model.current?.target, current.element != nil || current.pageID != nil else { return }
        reaching = true
        let saved = CGEvent(source: nil)?.location
        let distance = (current.scroller?.height ?? 800) / 2 * (direction == .down ? -1 : 1)
        let visible = current.scroller.map { $0.intersection(current.frame) } ?? current.frame
        let spot = visible.isNull ? current.frame : visible
        // Scrolling goes to what is under the pointer; it is put back afterwards.
        CGWarpMouseCursorPosition(CGPoint(x: spot.midX, y: spot.midY))
        CGAssociateMouseAndMouseCursorPosition(1)
        wheel(at: CGPoint(x: spot.midX, y: spot.midY), by: Int32(distance / 8), sideways: false, times: 8)
        collecting += 1
        let token = collecting
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.search.frontControls(following: current) { [weak self] _, _, frame, items in
                guard let self else { return }
                self.reaching = false
                if let saved {
                    CGWarpMouseCursorPosition(saved)
                    CGAssociateMouseAndMouseCursorPosition(1)
                }
                guard self.collecting == token, self.model.mode == .click, self.model.phase == .targeting else { return }
                if let frame, abs(frame.minY - current.frame.minY) < 2 {
                    if let next { self.model.select(next) } else { self.model.shakes += 1 }
                    return
                }
                guard !items.isEmpty else { return }
                // A list may recycle a row that scrolled out: then go by how far it scrolled.
                let from = frame ?? current.frame.offsetBy(dx: 0, dy: distance)
                self.model.show(items, selecting: Nav.pick(from: from, direction, among: items.map(\.frame))
                    ?? Self.nearest(to: from, among: items))
            }
        }
    }

    /// Return on an area: from here the arrow keys scroll it, and so does the trackpad.
    private func lockArea() {
        guard let area = model.current?.target else { return }
        model.locked = true
        point(at: area)
    }

    /// Drop the results and go back to the query bar.
    private func clearSearch() {
        forgetButton()
        cancelScrollProbe()
        cancelWindowSelection()
        cancelTextPress()
        search.cancel()
        collecting += 1
        model.searching = false
        model.clearResults()
        model.locked = false
        forgetControls()
        areas = []
        model.phase = .typing
    }

    private func cancelWindowSelection() {
        windowFocus?.cancel()
        windowFocus = nil
        pendingArrows.removeAll()
    }

    func handle(_ command: KeyCommand) {
        if command != .submit { forgetButton() }
        if case .appArrow(let direction) = command {
            scrolled()
            detectScroll(direction)
            return
        }
        cancelScrollProbe()
        if case .cycle(let step) = command {
            // Co-located or nested controls may never be the nearest in a sector.
            if model.phase == .targeting && !model.locked && !reaching { model.move(step) }
            return
        }
        if model.mode == .click, model.searching, case .move(let direction, let heldFor) = command {
            if heldFor == 0 && pendingArrows.count < 4 { pendingArrows.append(direction) }
            return
        }
        if model.mode == .windows {
            switch command {
            case .escape, .cancel: close()
            case .move(let direction, _):
                if model.phase == .targeting { move(direction) }
                else if model.searching && model.phase != .pressing { pendingArrows.append(direction) }
            case .submit where model.phase == .targeting: chooseWindow()
            case .type(let text) where model.phase == .pressing: model.query += text
            case .backspace where model.phase == .pressing:
                if !model.query.isEmpty { model.query.removeLast() }
            default: break
            }
            return
        }
        switch (model.phase, command) {
        case (.typing, .type), (.emerging, .type), (.typing, .backspace), (.typing, .clear),
             (.targeting, .backspace), (.targeting, .clear), (.targeting, .type):
            // Edits invalidate the submitted query, but the same pixels can serve the next one.
            if model.phase == .targeting || model.searching || model.mode != .search { clearSearch() }
            model.mode = .search
            if case .type(let text) = command { model.query += text }
            if command == .backspace, !model.query.isEmpty { model.query.removeLast() }
            if command == .clear { model.query = "" }
            model.message = nil
            search.prepareOCR(model.scope)
        case (.typing, .submit):
            submit()
        case (.typing, .arrow(let direction)), (.targeting, .arrow(let direction)):
            if model.mode == .search { step(direction) } else { move(direction) }
        case (.typing, .area(let offset)), (.targeting, .area(let offset)):
            if model.mode == .search { cycleArea(offset) }
        case (.targeting, .move(let direction, let heldFor)):
            move(direction, heldFor: heldFor)
        case (_, .scrolled):
            scrolled()
        case (.targeting, .submit) where model.mode == .scroll:
            if !model.locked { lockArea() }
        case (.targeting, .submit):
            if selectedArea != nil { model.shakes += 1 } else { pressSelected() } // areas aren't clicked
        case (.pressing, .submit) where model.repeatButton != nil:
            // A second tap can arrive before the first press animation finishes.
            model.reset(repeating: model.repeatButton)
            model.phase = .typing
            submit()
        case (.pressing, .type(let text)):
            // Already typing the next command while the press animates.
            refreshing?.cancel()
            collecting += 1
            model.reset()
            model.mode = .search
            model.phase = .typing
            model.query = text
            search.prepareOCR(model.scope)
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
            search.invalidateOCR()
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
        else { search.prepareOCR(.screen) }
    }

    func submit() {
        let query = model.query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return repeatClick() }
        forgetButton()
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

    private func forgetButton() {
        repeatPress?.cancel()
        repeatPress = nil
        if model.repeatButton != nil { model.repeatButton = nil }
    }

    private func repeatClick() {
        guard model.mode == .search, model.phase == .typing, !model.searching,
              let button = model.repeatButton, repeatPress == nil else { return }
        guard continuousClicking else { return forgetButton() }
        repeatPress = Task { @MainActor [weak self] in
            let pressed = await Presser.repeatClick(button)
            guard let self, !Task.isCancelled else { return }
            self.repeatPress = nil
            guard let pressed else {
                self.model.repeatButton = nil
                self.model.message = "Button unavailable"
                self.model.shakes += 1
                return
            }
            self.search.invalidateOCR()
            self.forgetControls()
            self.areas = []
            self.model.repeatButton = pressed
            self.model.land(on: pressed)
            self.model.phase = .pressing
            self.resetAfterPress()
        }
    }

    private static let takesOver = Walker.textRoles.union(["AXPopUpButton", "AXMenuButton"])

    /// Press, pulse the ring, then fly back to the notch for the next command. Keys stay
    /// captured the whole time; only Esc (or a double tap of ⌘) ends the chain.
    private func pressSelected() {
        guard let shown = model.current else { return }
        let target = shown.target
        cancelTextPress()
        search.cancel()
        search.invalidateOCR()
        model.searching = false
        model.phase = .pressing
        forgetControls() // the press may change what is on screen
        areas = []
        if target.kind == .text {
            textPress = Task { @MainActor [weak self] in
                let pressed = await Presser.pressText(target)
                guard let self, !Task.isCancelled else { return }
                self.textPress = nil
                guard self.model.phase == .pressing, self.model.current?.id == shown.id else { return }
                if pressed {
                    self.resetAfterPress()
                } else {
                    self.clearSearch()
                    self.model.message = "Text changed · Return to search again"
                    self.model.shakes += 1
                    self.search.prepareOCR(self.model.scope)
                }
            }
            return
        }
        Presser.press(target)
        if model.mode == .search && target.canRepeatClick && continuousClicking {
            model.repeatButton = target
        }
        if model.mode == .click {
            if Self.takesOver.contains(target.role) {
                // Typing, or a menu's own arrow keys, come next: they belong to the app.
                tap.capturing = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                    if self?.model.phase == .pressing { self?.close() }
                }
                return
            }
            // Stay for the next click, once what this one changed shows up; a page may load slowly.
            refreshClickables(after: 0.45)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
                if self?.model.phase == .targeting { self?.refreshClickables(after: 0) }
            }
            return
        }
        resetAfterPress()
    }

    private func cancelTextPress() {
        textPress?.cancel()
        textPress = nil
    }

    private func resetAfterPress() {
        guard let id = model.current?.id else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.model.phase == .pressing, self.model.current?.id == id else { return }
            self.model.reset(repeating: self.model.repeatButton)
            self.model.phase = .typing
            self.prepareScrollProbe()
            self.search.prepareOCR(self.model.scope)
        }
    }

    /// A plain arrow key: the nearest highlighted match that way. Menu commands have no place of
    /// their own on screen: they follow past the edge of the matches, one after the other, and
    /// lead back to the best match. On a scrollable area, scroll it.
    private func move(_ direction: Nav.Direction, heldFor: TimeInterval = 0) {
        guard model.phase == .targeting, let current = model.current else { return }
        if selectedArea != nil { return scroll(direction, heldFor: heldFor) }
        if model.mode == .click {
            guard !reaching else { return }
            let next = model.neighbour(direction)
            let leaves = next.map { i in
                let frame = model.targets[i].target.frame
                return current.target.scroller.map { !$0.contains(CGPoint(x: frame.midX, y: frame.midY)) } ?? false
            } ?? true
            if leaves && (direction == .up || direction == .down) { return reach(direction, else: next) }
            if let next { model.select(next) } else { model.shakes += 1 }
            return
        }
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

    private func prepareScrollProbe() {
        guard scrollProbe == nil else { return }
        scrollProbe = Task.detached(priority: .userInitiated) { ScrollProbe() }
    }

    private func cancelScrollProbe() {
        arrowCheck?.task.cancel()
        arrowCheck = nil
        scrollProbe?.cancel()
        scrollProbe = nil
    }

    /// Leave the first arrow with the app. Only subsequent events scroll through Hawkeye.
    private func detectScroll(_ direction: Nav.Direction) {
        guard model.mode == .search, model.phase == .typing || model.phase == .emerging,
              !areasLoading, !navLoading, arrowCheck?.direction != direction else { return }
        prepareScrollProbe()
        arrowCheck?.task.cancel()
        let check = Task { @MainActor [weak self, scrollProbe] in
            let probe = await scrollProbe?.value
            try? await Task.sleep(for: .milliseconds(110))
            let index = await probe?.moved(direction)
            guard let self, !Task.isCancelled else { return }
            self.arrowCheck = nil
            guard let probe, let index, self.model.phase == .typing, self.model.mode == .search,
                  self.tap.capturing, !self.model.searching,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == probe.areas[index].pid else { return }
            self.cancelScrollProbe()
            self.areas = probe.areas
            self.selectArea(at: index)
        }
        arrowCheck = (direction, check)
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
        selectArea(at: index)
    }

    private func selectArea(at index: Int) {
        var area = areas[index]
        area.detail = "\(area.appName) · scroll area \(index + 1) of \(areas.count)"
        model.message = nil
        model.land(on: area)
        model.phase = .targeting
        // Scrolling goes to what is under the pointer, so the trackpad scrolls this area too.
        point(at: area)
    }

    /// Put the pointer over an area, where the wheel reaches it: a page's box says where that is
    /// (its middle may belong to a box inside it).
    private func point(at area: Target) {
        guard let mouse = CGEvent(source: nil)?.location else { return }
        if let aim = area.aim {
            guard hypot(mouse.x - aim.x, mouse.y - aim.y) > 1 else { return }
            CGWarpMouseCursorPosition(aim)
        } else {
            guard !area.frame.insetBy(dx: 8, dy: 8).contains(mouse) else { return }
            CGWarpMouseCursorPosition(CGPoint(x: area.frame.midX, y: area.frame.midY))
        }
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    /// Keep the first half second precise, then ramp to triple speed after two seconds.
    static func scrollStep(_ direction: Nav.Direction, heldFor: TimeInterval) -> Int32 {
        let progress = min(1, max(0, (heldFor - 0.5) / 1.5))
        let pixels = Int32((15 + 30 * progress).rounded())
        return direction == .down || direction == .right ? -pixels : pixels
    }

    /// An arrow on a selected area: a short burst of small scroll steps there, so held keys glide.
    private func scroll(_ direction: Nav.Direction, heldFor: TimeInterval) {
        guard let area = selectedArea else { return }
        point(at: area)
        let location = CGEvent(source: nil)?.location ?? CGPoint(x: area.frame.midX, y: area.frame.midY)
        let step = Self.scrollStep(direction, heldFor: heldFor)
        let sideways = direction == .left || direction == .right
        // A tap gets its full burst. Repeats stop as soon as the press ends.
        wheel(at: location, by: step, sideways: sideways, times: 6,
              heldSince: heldFor > 0 ? tap.arrowPressedAt : nil)
        scrolled()
    }

    private func wheel(at location: CGPoint, by step: Int32, sideways: Bool, times: Int,
                       heldSince: TimeInterval? = nil) {
        for i in 0..<times {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.012) { [weak self] in
                if let heldSince, self?.tap.arrowPressedAt != heldSince { return }
                guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                          wheel1: sideways ? 0 : step, wheel2: sideways ? step : 0, wheel3: 0) else { return }
                event.location = location
                event.setIntegerValueField(.eventSourceUserData, value: KeyTap.marker)
                event.post(tap: .cghidEventTap)
            }
        }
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
        if model.mode == .click {
            // Hide the outlines while the page moves under them, then find what is there now.
            if model.phase == .targeting { model.phase = .typing }
            return refreshClickables(after: 0.2)
        }
        if textPress != nil {
            cancelTextPress()
            if model.phase == .pressing { clearSearch() }
        }
        forgetControls()
        search.invalidateOCR()
        if model.searching {
            search.cancel()
            model.searching = false
        }
        reframing?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.model.mode == .search else { return }
            if self.model.phase == .typing, !self.model.searching {
                self.prepareScrollProbe()
                return self.search.prepareOCR(self.model.scope)
            }
            guard self.model.phase == .targeting else { return }
            let shown = self.model.targets + (self.model.focus.map { [$0] } ?? [])
            self.search.reframe(shown.map(\.target)) { [weak self] frames in
                guard let self, self.model.phase == .targeting else { return }
                self.model.reframe(shown, frames)
                if self.model.phase == .typing { self.search.prepareOCR(self.model.scope) }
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
        forgetButton()
        refreshing?.cancel()
        cancelScrollProbe()
        areas = []
        collecting += 1
        tap.capturing = false
        cancelWindowSelection()
        cancelTextPress()
        reframing?.cancel()
        search.cancel()
        search.invalidateOCR()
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
