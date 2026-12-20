import AppKit
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let controller = Controller()
    var statusItem: NSStatusItem!
    var access: NSMenuItem!
    var screen: NSMenuItem!
    var poll: Timer?
    var demo: String?
    var navDemo: [String]?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "scope", accessibilityDescription: "Hawkeye")
        statusItem.button?.toolTip = "Hawkeye: double tap ⌘ for this window, hold ⌘ for the whole screen"
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: "Open Hawkeye", action: #selector(openHawkeye), keyEquivalent: "").target = self
        let hint = menu.addItem(withTitle: "Or double tap ⌘ (this window)", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        let wide = menu.addItem(withTitle: "Hold ⌘, or esc esc: whole screen", action: nil, keyEquivalent: "")
        wide.isEnabled = false
        menu.addItem(.separator())
        access = menu.addItem(withTitle: "", action: #selector(requestAccess), keyEquivalent: "")
        access.target = self
        screen = menu.addItem(withTitle: "", action: #selector(requestScreen), keyEquivalent: "")
        screen.target = self
        menu.addItem(withTitle: "Relaunch Hawkeye", action: #selector(relaunch), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Hawkeye", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu

        if demo == nil && navDemo == nil {
            // Without Accessibility, the ⌘ double tap still works: it asks for what is missing.
            startWhenTrusted()
        }

        if let steps = navDemo {
            // `--nav-demo down,right`: open and move with ⌘⇧ + arrows, without the keyboard.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.controller.open() }
            for (i, step) in steps.enumerated() {
                let direction: Nav.Direction = ["up": .up, "down": .down, "left": .left][step] ?? .right
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8 + Double(i) * 1.5) {
                    // `area+` / `area-`: ⌥→ / ⌥←.
                    if step.hasPrefix("area") { return self.controller.handle(.area(step.hasSuffix("-") ? -1 : 1)) }
                    self.controller.handle(.arrow(direction))
                }
            }
            return
        }
        if let demo {
            // `--demo <word>`: open, type and search without touching the keyboard, for screenshots.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                self.controller.open()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                    for character in demo { self.controller.handle(.type(String(character))) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        self.controller.handle(.submit)
                        // `--press`: then press the first match, as Return would.
                        guard CommandLine.arguments.contains("--press") else { return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.controller.handle(.submit) }
                    }
                }
            }
        }
    }

    private func startWhenTrusted() {
        if AXIsProcessTrusted() && controller.tap.start() { return }
        controller.tap.watchWithoutAccess()
        poll?.invalidate()
        poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let self, AXIsProcessTrusted(), self.controller.tap.start() else { return }
            timer.invalidate()
            self.controller.accessibilityGranted()
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let trusted = AXIsProcessTrusted()
        access.title = trusted
            ? (controller.tap.running ? "Accessibility access granted" : "Starting keyboard watcher…")
            : "Grant Accessibility Access…"
        access.isEnabled = !trusted
        let recording = Permissions.screenRecording
        screen.title = recording ? "Screen Recording granted (OCR on)" : "Allow Screen Recording for OCR…"
        screen.isEnabled = !recording
    }

    @objc func requestScreen() { Permissions.requestScreenRecording() }

    /// macOS applies a new Screen Recording grant only to a fresh launch.
    @objc func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-n", Bundle.main.bundlePath]
        try? task.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
    }

    @objc func openHawkeye() {
        // Without the tap, Esc and clicks would never reach Hawkeye and the overlay would stick.
        guard controller.tap.running else { return requestAccess() }
        // Let the menu close first so the frontmost app is the one you were using.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.controller.open(.screen) }
    }

    @objc func requestAccess() { Permissions.requestAccessibility() }
}

/// `Hawkeye --dump <word> [--window]`: print the ranked matches and exit, without any UI.
/// `--window` searches only the front app's focused window, as the ⌘ double tap does.
func dump(_ query: String) -> Never {
    guard AXIsProcessTrusted() else {
        print("Not trusted for Accessibility. Grant access to the app running this command.")
        exit(1)
    }
    let walker = Walker(query: query, budget: 6)
    let windows = walker.windows(CommandLine.arguments.contains("--window") ? .window : .screen)
    let only = CommandLine.arguments.contains("--window") && windows.count == 1 ? windows.first : nil
    print("\(windows.count) windows, front to back")
    var index = 0
    func show(_ match: Target) {
        index += 1
        let f = match.frame
        print(String(format: "  %2d. %@ q%d %@ \"%@\" at (%.0f, %.0f) %.0f×%.0f%@", index, "\(match.tier)",
                     match.quality, match.role, String(match.label.prefix(60)), f.minX, f.minY, f.width, f.height,
                     match.detail.map { " — \($0)" } ?? ""))
    }
    if let front = NSWorkspace.shared.frontmostApplication {
        let menus = walker.menuCommands(pid: front.processIdentifier)
        print("· \(front.localizedName ?? "") menu bar — \(menus.count) matches")
        menus.forEach(show)
    }
    for window in windows {
        let start = Date()
        let matches = walker.scan(window)
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        let f = window.frame
        print(String(format: "· %@ rank %d at (%.0f, %.0f) %.0f×%.0f — %d matches in %d ms", window.appName,
                     window.rank, f.minX, f.minY, f.width, f.height, matches.count, ms))
        matches.forEach(show)
    }
    let start = Date()
    let done = DispatchSemaphore(value: 0)
    var text: [Target] = []
    Task.detached {
        text = await ScreenText.find(query, windows: windows, region: only?.frame)
        done.signal()
    }
    done.wait()
    let ms = Int(Date().timeIntervalSince(start) * 1000)
    print("· OCR — \(text.count) matches in \(ms) ms\(CGPreflightScreenCaptureAccess() ? "" : " (no Screen Recording access)")")
    text.forEach(show)
    exit(0)
}

/// `Hawkeye --controls`: list the controls the arrow keys can reach in the front window.
func controls() -> Never {
    let walker = Walker(query: "", everything: true)
    guard let window = walker.windows().first else { print("no window"); exit(1) }
    let start = Date()
    let items = walker.controls(window)
    print("\(window.appName): \(items.count) controls in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    for item in items.prefix(40) {
        print(String(format: "  %@ \"%@\" at (%.0f, %.0f) %.0f×%.0f", item.role, String(item.label.prefix(40)),
                     item.frame.minX, item.frame.minY, item.frame.width, item.frame.height))
    }
    if let first = items.first {
        for direction in [Nav.Direction.right, .down] {
            let next = Nav.pick(from: first.frame, direction, among: items.map(\.frame)).map { items[$0].label } ?? "nothing"
            print("from \"\(first.label)\" \(direction) → \"\(next)\"")
        }
    }
    exit(0)
}

/// `Hawkeye --areas`: list the scrollable areas ⌥←/→ cycles through in the front window.
func areas() -> Never {
    let walker = Walker(query: "", everything: true)
    guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
          let window = walker.windows().first(where: { $0.pid == pid }) else { print("no window"); exit(1) }
    let start = Date()
    let items = walker.scrollAreas(window)
    print("\(window.appName): \(items.count) scrollable areas in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    for item in items {
        print(String(format: "  \"%@\" at (%.0f, %.0f) %.0f×%.0f", String(item.label.prefix(40)),
                     item.frame.minX, item.frame.minY, item.frame.width, item.frame.height))
    }
    exit(0)
}

let arguments = CommandLine.arguments
if let i = arguments.firstIndex(of: "--dump"), i + 1 < arguments.count { dump(arguments[i + 1]) }
if arguments.contains("--controls") { controls() }
if arguments.contains("--areas") { areas() }

let app = NSApplication.shared
let delegate = AppDelegate()
if let i = arguments.firstIndex(of: "--demo"), i + 1 < arguments.count { delegate.demo = arguments[i + 1] }
if let i = arguments.firstIndex(of: "--nav-demo"), i + 1 < arguments.count {
    delegate.navDemo = arguments[i + 1].split(separator: ",").map(String.init)
}
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
