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
            case .text:
                // Visible text belongs to the frontmost window under it; bring its app forward
                // so the click acts instead of only focusing the window.
                bringForward(target, raise: false)
                click(CGPoint(x: target.frame.midX, y: target.frame.midY))
            case .control:
                bringForward(target, raise: true)
                perform(target)
            case .scroll:
                break // scroll areas are scrolled, never clicked
            }
        }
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
        guard let element = target.element else { return }
        if Walker.textRoles.contains(target.role) {
            if AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success { return }
        } else if !Walker.rowRoles.contains(target.role) {
            var names: CFArray?
            if AXUIElementCopyActionNames(element, &names) == .success,
               let actions = names as? [String], actions.contains(kAXPressAction),
               AXUIElementPerformAction(element, kAXPressAction as CFString) == .success { return }
        }
        // Rows, cells and anything without a press action: click its center.
        let frame = Walker.frame(element) ?? target.frame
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
