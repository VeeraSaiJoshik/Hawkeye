import AppKit
import ApplicationServices

/// Brings a target's window forward if needed, then presses, focuses or clicks it.
enum Presser {
    private static let queue = DispatchQueue(label: "Hawkeye.press", qos: .userInitiated)

    static func press(_ target: Target) {
        queue.async {
            let app = AXUIElementCreateApplication(target.pid)
            AXUIElementSetMessagingTimeout(app, 0.5)
            let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid
            let focused = Walker.element(Walker.attribute(app, "AXFocusedWindow"))
            let raise = !frontmost || target.occluded || focused.map { !CFEqual($0, target.window) } ?? true
            if raise {
                // Accessibility can bring an app forward even when a background app may not.
                AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                AXUIElementPerformAction(target.window, kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(target.window, kAXMainAttribute as CFString, kCFBooleanTrue)
                DispatchQueue.main.sync { _ = NSRunningApplication(processIdentifier: target.pid)?.activate() }
                usleep(180_000)
            }
            perform(target)
        }
    }

    private static func perform(_ target: Target) {
        let element = target.element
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
