import AppKit
import ApplicationServices

/// The two permissions Hawkeye needs. An app can't switch them on itself, so Hawkeye asks
/// macOS for them and opens the right System Settings pane each time Hawkeye is activated without them.
enum Permissions {
    /// To watch the keyboard and press controls.
    static var accessibility: Bool { AXIsProcessTrusted() }
    /// For OCR. macOS only reports a new grant to a fresh launch of Hawkeye.
    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }

    static func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        open("Privacy_Accessibility")
    }

    static func requestScreenRecording() {
        CGRequestScreenCaptureAccess()
        open("Privacy_ScreenCapture")
    }

    private static func open(_ pane: String) {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
        NSWorkspace.shared.open(url)
    }
}
