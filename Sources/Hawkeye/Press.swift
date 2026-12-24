import AppKit
import ApplicationServices

/// Presses a target: menu commands through Accessibility, controls with AXPress (raising
/// their window first if needed), and OCR text with a click.
enum Presser {
    private static let queue = DispatchQueue(label: "Hawkeye.press", qos: .userInitiated)

    static func press(_ target: Target) {
        queue.async {
            switch target.kind {
            case .menu:
                // Menu bar commands can be pressed without opening the menu.
                if let item = target.element { AXUIElementPerformAction(item, kAXPressAction as CFString) }
            case .control:
                bringForward(target, raise: true)
                perform(target)
            case .scroll, .text, .window:
                break // areas, OCR words and desktop windows have dedicated actions
            }
        }
    }

    /// Activation can itself rearrange windows. Check the word after bringing its app
    /// forward, and fail closed if the display, owner or word has disappeared.
    static func pressText(_ target: Target) async -> Bool {
        guard let word = target.word, !Task.isCancelled else { return false }
        await withCheckedContinuation { continuation in
            queue.async {
                bringForward(target, raise: false)
                continuation.resume()
            }
        }
        let center = CGPoint(x: word.rect.midX, y: word.rect.midY)
        if let window = target.window, Walker.frame(window)?.contains(center) != true { return false }
        guard await word.isVisible(), !Task.isCancelled,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else { return false }
        queue.async { click(center) }
        return true
    }

    /// Raising and activating are asynchronous from the window server's perspective.
    /// Wait for AX to report the exact window, including when switching within one app.
    /// Called off the main thread so a slow app cannot block the keyboard tap.
    static func focusWindow(_ target: Target) async -> Bool {
        guard let window = target.window, !Task.isCancelled, Walker.frame(window) != nil,
              Walker.attribute(window, "AXMinimized") as? Bool != true else { return false }
        bringForward(target, raise: true)
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        let deadline = ProcessInfo.processInfo.systemUptime + 0.8
        repeat {
            guard !Task.isCancelled else { return false }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
               let focused = Walker.element(Walker.attribute(app, "AXFocusedWindow")),
               CFEqual(focused, window) { return true }
            try? await Task.sleep(for: .milliseconds(25))
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }

    private static func bringForward(_ target: Target, raise: Bool) {
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid
        let focused = Walker.element(Walker.attribute(app, "AXFocusedWindow"))
        let behind = target.window.map { window in focused.map { !CFEqual($0, window) } ?? true } ?? false
        guard !frontmost || (raise && behind) else { return }
        // Accessibility can bring an app forward even when a background app may not.
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        if raise, let window = target.window {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        DispatchQueue.main.sync { _ = NSRunningApplication(processIdentifier: target.pid)?.activate() }
        usleep(180_000)
    }

    private static func perform(_ target: Target) {
        // An element of a web page, read by the Page Reader: click it where it shows.
        guard let element = target.element else {
            if target.pageID != nil || target.kind == .control { click(CGPoint(x: target.frame.midX, y: target.frame.midY)) }
            return
        }
        if Walker.textRoles.contains(target.role) {
            if AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success { return }
        } else if !Walker.rowRoles.contains(target.role) {
            var names: CFArray?
            if AXUIElementCopyActionNames(element, &names) == .success,
               let actions = names as? [String], actions.contains(kAXPressAction),
               AXUIElementPerformAction(element, kAXPressAction as CFString) == .success { return }
        }
        // Rows, cells and anything without a press action: click its center.
        guard let frame = Walker.frame(element) else { return } // never click a vanished element's old frame
        click(CGPoint(x: frame.midX, y: frame.midY))
    }

    private static func click(_ point: CGPoint) {
        let saved = CGEvent(source: nil)?.location
        let source = CGEventSource(stateID: .hidSystemState)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                      mouseCursorPosition: point, mouseButton: .left) else { continue }
            event.setIntegerValueField(.eventSourceUserData, value: KeyTap.marker)
            event.post(tap: .cghidEventTap)
            usleep(15_000)
        }
        if let saved {
            usleep(30_000)
            CGWarpMouseCursorPosition(saved)
            CGAssociateMouseAndMouseCursorPosition(1)
        }
    }
}
