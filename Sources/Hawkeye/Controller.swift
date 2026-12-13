import AppKit
import ApplicationServices

/// Hawkeye mode: double tap ⌘ → type a word → Return → Tab through matches → Return presses,
/// then the bubble returns for the next command until Esc.
final class Controller {
    let tap = KeyTap()
    let model = Model()
    private let overlay = Overlay()
    private let search = Search()
    private var closing: DispatchWorkItem?

    init() {
        tap.onActivate = { [weak self] in self?.open() }
        tap.onCommand = { [weak self] command in self?.handle(command) }
    }

    var isOpen: Bool { model.phase != .hidden && model.phase != .leaving }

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

    /// Press, pulse the ring, then fly back to the notch for the next command. Keys stay
    /// captured the whole time; only Esc (or a double tap of ⌘) ends the chain.
    private func pressSelected() {
        guard let target = model.current?.target else { return }
        search.cancel()
        model.searching = false
        model.phase = .pressing
        Presser.press(target)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [model] in
            guard model.phase == .pressing else { return }
            model.reset()
            model.phase = .typing
        }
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
