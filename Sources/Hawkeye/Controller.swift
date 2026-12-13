import AppKit
import ApplicationServices

/// Hawkeye mode: chord → type a word → Return → Tab through matches → Return presses.
final class Controller {
    let tap = KeyTap()
    let model = Model()
    private let overlay = Overlay()
    private let search = Search()
    private var closing: DispatchWorkItem?

    init() {
        tap.onChord = { [weak self] leaked in self?.open(leaked: leaked) }
        tap.onCommand = { [weak self] command in self?.handle(command) }
    }

    var isOpen: Bool { model.phase != .hidden && model.phase != .leaving }

    func open(leaked: Int = 0) {
        guard !isOpen else { return }
        closing?.cancel()
        if leaked > 0 { erase(leaked) }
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
            model.targets = []
            model.selected = 0
            model.phase = .typing
            if case .type(let text) = command { model.query += text }
            if command == .backspace, !model.query.isEmpty { model.query.removeLast() }
            if command == .clear { model.query = "" }
        case (_, .cancel):
            close(pressed: false)
        default:
            break
        }
    }

    func submit() {
        let query = model.query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        model.targets = []
        model.selected = 0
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
                self.model.message = "No match on screen"
                self.model.shakes += 1
            }
        })
    }

    private func pressSelected() {
        guard let target = model.current?.target else { return }
        close(pressed: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { Presser.press(target) }
    }

    func close(pressed: Bool) {
        guard model.phase != .hidden else { return }
        tap.capturing = false
        search.cancel()
        model.searching = false
        model.pressed = pressed
        model.phase = .leaving
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.model.phase == .leaving else { return }
            self.model.phase = .hidden
            self.overlay.hide()
        }
        closing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    /// Up to two chord keys reach the app before the chord is recognized. Remove them,
    /// but only when they went into a text field.
    private func erase(_ count: Int) {
        DispatchQueue.global(qos: .userInitiated).async {
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system, 0.15)
            guard let focused = Walker.element(Walker.attribute(system, "AXFocusedUIElement")),
                  let role = Walker.attribute(focused, "AXRole") as? String else { return }
            var settable: DarwinBoolean = false
            let editable = Walker.textRoles.contains(role)
                || AXUIElementIsAttributeSettable(focused, "AXValue" as CFString, &settable) == .success && settable.boolValue
            guard editable else { return }
            DispatchQueue.main.async { KeyTap.backspace(count) }
        }
    }
}
