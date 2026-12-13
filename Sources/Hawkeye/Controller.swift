import AppKit
import ApplicationServices

/// Hawkeye mode: double tap ⌘ → type a word → Return → Tab through matches (or arrow to any
/// nearby control) → Return presses, then the bubble returns for the next command until Esc.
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

    init() {
        tap.onActivate = { [weak self] in self?.activate() }
        tap.onCommand = { [weak self] command in self?.handle(command) }
    }

    var isOpen: Bool { model.phase != .hidden && model.phase != .leaving }
    /// Screen Recording is asked for once per launch, not on every double tap.
    private var askedForScreen = false
    /// Set when the double tap asked for Accessibility, so Screen Recording is asked for next.
    private(set) var settingUp = false

    /// The ⌘ double tap. Missing permissions are asked for first: Accessibility (without it
    /// nothing works), then Screen Recording (without it there is no OCR).
    func activate() {
        guard Permissions.accessibility, tap.running else {
            settingUp = true
            notice("Turn on Hawkeye in Accessibility")
            Permissions.requestAccessibility()
            return
        }
        open()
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

    func open() {
        guard !isOpen else { return }
        closing?.cancel()
        tap.capturing = true
        model.begin(on: NSScreen.main ?? NSScreen.screens[0])
        overlay.show(model)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [model] in
            if model.phase == .emerging { model.phase = .typing }
        }
        DispatchQueue.global(qos: .userInitiated).async { Walker.wake() }
    }

    func handle(_ command: KeyCommand) {
        switch (model.phase, command) {
        case (.typing, .type(let text)), (.emerging, .type(let text)):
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
        case (.typing, .next), (.typing, .previous):
            if !model.targets.isEmpty { model.phase = .targeting }
        case (.typing, .arrow(let direction)), (.targeting, .arrow(let direction)):
            step(direction)
        case (_, .scrolled):
            scrolled()
        case (.targeting, .next):
            model.move(1)
        case (.targeting, .previous):
            model.move(-1)
        case (.targeting, .submit):
            pressSelected()
        case (.targeting, .backspace), (.targeting, .clear), (.targeting, .type):
            // Back to the query: edit it and search again.
            search.cancel()
            model.searching = false
            model.clearResults()
            model.phase = .typing
            if case .type(let text) = command { model.query += text }
            if command == .backspace, !model.query.isEmpty { model.query.removeLast() }
            if command == .clear { model.query = "" }
        case (.pressing, .type(let text)):
            // Already typing the next command while the press animates.
            model.reset()
            model.phase = .typing
            model.query = text
        case (_, .cancel):
            close()
        default:
            break
        }
    }

    func submit() {
        let query = model.query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        model.clearResults()
        forgetControls()
        model.message = nil
        model.searching = true
        search.run(query, found: { [weak self] matches in
            guard let self, self.model.searching else { return }
            self.model.add(matches)
            if self.model.phase == .typing { self.model.phase = .targeting }
        }, done: { [weak self] in
            guard let self, self.model.searching else { return }
            self.model.searching = false
            if self.model.targets.isEmpty {
                self.model.message = Permissions.screenRecording ? "No match on screen" : "No match · OCR needs Screen Recording"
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
        Presser.press(target)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [model] in
            guard model.phase == .pressing else { return }
            model.reset()
            model.phase = .typing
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
            if let navWindow, CFEqual(navWindow, window) { return land(direction, from: from.frame) }
            guard !navLoading else { return }
            navLoading = true
            search.controls(in: window) { [weak self] items in
                guard let self else { return }
                self.navLoading = false
                self.navWindow = window
                self.navItems = items
                guard self.model.phase == .targeting, self.model.current?.target.frame == from.frame else { return }
                self.land(direction, from: from.frame)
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
            let corner = direction == .up || direction == .left
                ? CGPoint(x: bounds.maxX, y: bounds.maxY) : CGPoint(x: bounds.minX, y: bounds.minY)
            let from = start ?? CGRect(origin: bounds.contains(mouse) ? mouse : corner, size: CGSize(width: 1, height: 1))
            self.land(direction, from: from)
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
