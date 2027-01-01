import AppKit
import ApplicationServices
import Carbon

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let controller = Controller()
    lazy var appAccess = AppAccess()
    lazy var switcher = Switcher(tap: controller.tap)
    var commandTab: NSMenuItem!
    var switcherDemo: String?
    var peekDemo = false
    /// Hawkeye's ⌘Tab in place of macOS's, on unless turned off in the menu.
    var wantsCommandTab: Bool {
        get { UserDefaults.standard.object(forKey: "replaceCommandTab") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "replaceCommandTab") }
    }
    var statusItem: NSStatusItem!
    let mouseTime = MouseTime()
    var mouseToday: NSMenuItem!
    var mouseWeek: NSMenuItem!
    var mouseAll: NSMenuItem!
    var mouseInMenuBar: NSMenuItem!
    var mouseTitle: Timer?
    /// Today's mouse share beside the menu bar icon, on unless turned off in the menu.
    var showsMouseShare: Bool {
        get { UserDefaults.standard.object(forKey: "showMouseShare") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "showMouseShare") }
    }
    var access: NSMenuItem!
    var screen: NSMenuItem!
    var poll: Timer?
    /// Watches for secure input (password fields, Terminal's Secure Keyboard Entry), which hides
    /// keys from the tap: macOS's ⌘Tab gets the key back meanwhile, so ⌘Tab always works.
    var secureWatch: Timer?
    var secureInput = false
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
        for title in ["⌘⇧Tab: choose a visible window to search", "Hold ⌃⌘: see the windows; arrows focus one", "Triple tap ⌘: arrow through clickable elements", "⌃⌘S: arrow through scrollable areas"] {
            menu.addItem(withTitle: title, action: nil, keyEquivalent: "").isEnabled = false
        }
        menu.addItem(.separator())
        mouseToday = menu.addItem(withTitle: "", action: nil, keyEquivalent: "")
        mouseWeek = menu.addItem(withTitle: "", action: nil, keyEquivalent: "")
        mouseAll = menu.addItem(withTitle: "", action: nil, keyEquivalent: "")
        for item in [mouseToday, mouseWeek, mouseAll] { item?.isEnabled = false }
        mouseInMenuBar = menu.addItem(withTitle: "Show Today's Mouse Share in the Menu Bar",
                                      action: #selector(toggleMouseShare), keyEquivalent: "")
        mouseInMenuBar.target = self
        menu.addItem(.separator())
        let apps = menu.addItem(withTitle: "App Access", action: nil, keyEquivalent: "")
        apps.submenu = appAccess.menu
        access = menu.addItem(withTitle: "", action: #selector(requestAccess), keyEquivalent: "")
        access.target = self
        screen = menu.addItem(withTitle: "", action: #selector(requestScreen), keyEquivalent: "")
        screen.target = self
        commandTab = menu.addItem(withTitle: "Replace ⌘Tab", action: #selector(toggleCommandTab), keyEquivalent: "")
        commandTab.target = self
        menu.addItem(withTitle: "Relaunch Hawkeye", action: #selector(relaunch), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Hawkeye", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu

        if peekDemo {
            // `--peek-demo`: the ⌃⌘ window map for a few seconds, then quit.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.controller.showPeek() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { NSApp.terminate(nil) }
            return
        }
        if demo == nil && navDemo == nil && switcherDemo == nil {
            // A crash may have left macOS's ⌘Tab off; it comes back until Hawkeye's is ready.
            SystemSwitcher.restore()
            // Without Accessibility, the ⌘ double tap still works: it asks for what is missing.
            startWhenTrusted()
        }

        if let stage = switcherDemo {
            // `--switcher-demo apps|windows`: show a grid for screenshots, then quit. Nothing is
            // switched: the app grid closes without committing, and the window grid shows the
            // front app's windows without raising any.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if stage == "windows", let front = NSWorkspace.shared.frontmostApplication {
                    self.switcher.offerWindows(of: front)
                } else {
                    self.switcher.handle(.start)
                    self.switcher.handle(.step(1))
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.switcher.hide(); NSApp.terminate(nil) }
            return
        }

        if let steps = navDemo {
            // `--nav-demo scroll,right,return`: the arrow modes, without the keyboard. Quits at the end.
            if let mode = Self.demoModes[steps[0]] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.controller.enter(mode) }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.controller.open() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8 + Double(steps.count) * 1.5) { NSApp.terminate(nil) }
            for (i, step) in steps.enumerated() {
                let directions: [String: Nav.Direction] = ["up": .up, "down": .down, "left": .left, "right": .right]
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8 + Double(i) * 1.5) {
                    // `area+` / `area-`: ⌥→ / ⌥←.
                    if step.hasPrefix("area") { return self.controller.handle(.area(step.hasSuffix("-") ? -1 : 1)) }
                    if step.hasPrefix("find:") {
                        self.controller.handle(.type(String(step.dropFirst(5))))
                        return self.controller.handle(.submit)
                    }
                    if step == "return" { return self.controller.handle(.submit) }
                    if step == "esc" { return self.controller.handle(.escape) }
                    if let direction = directions[step] { return self.controller.handle(.move(direction)) }
                    // `near-down`: ⌘⇧ + ↓, to any control nearby.
                    if let direction = directions[String(step.dropFirst(5))] { self.controller.handle(.arrow(direction)) }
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

    private static let demoModes: [String: Model.Mode] = ["scroll": .scroll, "click": .click, "windows": .windows]

    private func startWhenTrusted() {
        if AXIsProcessTrusted() && controller.tap.start() { startMouseTime(); return applyCommandTab() }
        controller.tap.watchWithoutAccess()
        poll?.invalidate()
        poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let self, AXIsProcessTrusted(), self.controller.tap.start() else { return }
            timer.invalidate()
            self.startMouseTime()
            self.applyCommandTab()
            self.controller.accessibilityGranted()
        }
    }

    /// macOS's ⌘Tab goes off only once the tap that replaces it runs, so it never goes missing.
    private func applyCommandTab() {
        let on = wantsCommandTab && controller.tap.running && !secureInput
        _ = switcher
        controller.tap.takesCommandTab = on
        if on {
            SystemSwitcher.replace()
        } else {
            if controller.isOpen && controller.model.mode == .windows { controller.close() }
            SystemSwitcher.restore()
        }
        guard secureWatch == nil, controller.tap.running else { return }
        secureWatch = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            let secure = IsSecureEventInputEnabled()
            guard secure != self.secureInput else { return }
            self.secureInput = secure
            if secure { self.switcher.hide() }
            self.applyCommandTab()
        }
    }

    /// Counts mouse seconds against keyboard-and-mouse seconds while Hawkeye runs.
    private func startMouseTime() {
        controller.tap.onKeyInput = { [weak self] in self?.mouseTime.keyPressed() }
        mouseTime.start()
        mouseTitle?.invalidate()
        mouseTitle = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.showMouseShare() }
        showMouseShare()
    }

    private func showMouseShare() {
        let today = mouseTime.today
        let title = showsMouseShare && today.active > 0 ? " \(today.share)" : ""
        if statusItem.button?.title != title { statusItem.button?.title = title }
        statusItem.button?.imagePosition = .imageLeading
        statusItem.button?.toolTip = "Hawkeye: double tap ⌘ for this window, hold ⌘ for the whole screen\n"
            + "Mouse today: \(InputTally.duration(today.mouse)), \(today.share) of the time you used the keyboard or mouse"
    }

    @objc func toggleMouseShare() {
        showsMouseShare.toggle()
        showMouseShare()
    }

    private func describe(_ tally: InputTally, _ when: String) -> String {
        tally.active == 0 ? "Mouse \(when): nothing yet"
            : "Mouse \(when): \(InputTally.duration(tally.mouse)) · \(tally.share) of active time"
    }

    @objc func toggleCommandTab() {
        wantsCommandTab.toggle()
        applyCommandTab()
    }

    func applicationWillTerminate(_ notification: Notification) {
        mouseTime.save()
        SystemSwitcher.restore()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        appAccess.refresh()
        let trusted = AXIsProcessTrusted()
        access.title = trusted
            ? (controller.tap.running ? "Accessibility access granted" : "Starting keyboard watcher…")
            : "Grant Accessibility Access…"
        access.isEnabled = !trusted
        let recording = Permissions.screenRecording
        screen.title = recording ? "Screen Recording granted (OCR on)" : "Allow Screen Recording for OCR…"
        screen.isEnabled = !recording
        commandTab.state = wantsCommandTab ? .on : .off
        mouseToday.title = describe(mouseTime.today, "today")
        mouseWeek.title = describe(mouseTime.week, "in the last 7 days")
        let since = mouseTime.firstDay.flatMap { Self.since($0) } ?? "so far"
        mouseAll.title = describe(mouseTime.ledger.allTime, since)
        mouseInMenuBar.state = showsMouseShare ? .on : .off
    }

    /// "2026-12-22" → "since Dec 22".
    private static func since(_ day: String) -> String? {
        let parse = DateFormatter()
        parse.dateFormat = "yyyy-MM-dd"
        guard let date = parse.date(from: day) else { return nil }
        let show = DateFormatter()
        show.setLocalizedDateFormatFromTemplate("MMMd")
        return "since \(show.string(from: date))"
    }

    @objc func requestScreen() { Permissions.requestScreenRecording() }

    /// macOS applies a new Screen Recording grant only to a fresh launch.
    @objc func relaunch() {
        // Start the new copy only after this one has quit, so this one turning macOS's ⌘Tab
        // back on as it quits can't undo the new one turning it off.
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.6; /usr/bin/open -n \"$0\"", Bundle.main.bundlePath]
        try? task.run()
        NSApp.terminate(nil)
    }

    @objc func openHawkeye() {
        // Let the menu close first so the frontmost app is the one you were using. Like the ⌘
        // double tap, it asks for any missing permission instead of opening.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.controller.activate(.screen) }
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

/// The front app's window, or the named app's (`--areas Messages`) without bringing it forward.
func inspected(_ flag: String, _ walker: Walker) -> Walker.Window {
    let i = arguments.firstIndex(of: flag)!
    let name = i + 1 < arguments.count ? arguments[i + 1] : NSWorkspace.shared.frontmostApplication?.localizedName
    guard let window = walker.windows().first(where: { $0.appName == name }) else { print("no visible window"); exit(1) }
    return window
}

/// The Page Reader's view of a browser window's page, unless `--no-page`.
func readPage(_ window: Walker.Window) -> PageRead? {
    if arguments.contains("--no-page") { return nil }
    return Pages.read("snapshot", pid: window.pid, window: window.element, appName: window.appName, rank: window.rank)
}

/// `Hawkeye --controls [app]`: list the controls the arrow keys can reach in a window.
func controls() -> Never {
    let walker = Walker(query: "", everything: true)
    let window = inspected("--controls", walker)
    let start = Date()
    walker.page = readPage(window)
    let items = walker.controls(window)
    print("\(window.appName): \(items.count) controls in \(Int(Date().timeIntervalSince(start) * 1000)) ms"
          + (walker.page.map { " (page: \($0.items.count) from the Page Reader)" } ?? ""))
    for item in items.prefix(60) {
        print(String(format: "  %@%@ \"%@\" at (%.0f, %.0f) %.0f×%.0f", item.pageID == nil ? "" : "page ", item.role,
                     String(item.label.prefix(40)), item.frame.minX, item.frame.minY, item.frame.width, item.frame.height))
    }
    let linking = Date()
    let links = Nav.links(items.map(\.frame))
    print("arrow links: \(links.joined().compactMap { $0 }.count) in \(Int(Date().timeIntervalSince(linking) * 1000)) ms")
    exit(0)
}

/// `Hawkeye --areas [app]`: list a window's scrollable areas, as ⌃⌘S highlights them.
func areas() -> Never {
    let walker = Walker(query: "", everything: true)
    let window = inspected("--areas", walker)
    let start = Date()
    walker.page = readPage(window)
    let items = walker.scrollAreas(window)
    print("\(window.appName): \(items.count) scrollable areas in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    for item in items {
        print(String(format: "  %@\"%@\" at (%.0f, %.0f) %.0f×%.0f%@", item.pageID == nil ? "" : "page ", String(item.label.prefix(40)),
                     item.frame.minX, item.frame.minY, item.frame.width, item.frame.height,
                     item.aim.map { String(format: ", aim (%.0f, %.0f)", $0.x, $0.y) } ?? ""))
    }
    exit(0)
}

/// `Hawkeye --mouse-stats`: the mouse-time counts the running app last saved (every 30 s).
func mouseStats() -> Never {
    let ledger = MouseTime().ledger
    for day in ledger.days.keys.sorted() {
        let t = ledger.days[day]!
        print("\(day)  mouse \(InputTally.duration(t.mouse))  of \(InputTally.duration(t.active)) active  (\(t.share))")
    }
    let all = ledger.allTime
    print("all    mouse \(InputTally.duration(all.mouse))  of \(InputTally.duration(all.active)) active  (\(all.share))")
    exit(0)
}

/// `Hawkeye --dom [ping | snapshot | find <word>]`: ask the page reader in the frontmost browser
/// (or the first one found), and print its answer with the round trip time.
func dom() -> Never {
    let i = arguments.firstIndex(of: "--dom")!
    let op = i + 1 < arguments.count ? arguments[i + 1] : "ping"
    var body: [String: Any] = ["op": op]
    if op == "find", i + 2 < arguments.count { body["query"] = arguments[i + 2] }
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
    let sockets = (try? FileManager.default.contentsOfDirectory(atPath: PageLink.directory)) ?? []
    let pids = sockets.compactMap { pid_t($0.replacingOccurrences(of: ".sock", with: "")) }
    guard let pid = pids.first(where: { $0 == front }) ?? pids.first else {
        print("No page reader connected. Load the extension in the browser (see README).")
        exit(1)
    }
    let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "pid \(pid)"
    let start = Date()
    guard let reply = PageLink.request(pid, body, timeout: 2) else { print("\(name): no answer"); exit(1) }
    let ms = Int(Date().timeIntervalSince(start) * 1000)
    let data = try! JSONSerialization.data(withJSONObject: reply, options: [.prettyPrinted, .sortedKeys])
    print("\(name) answered in \(ms) ms")
    print(String(decoding: data, as: UTF8.self))
    exit(0)
}

// Started by a browser as the page reader's helper: nothing else of Hawkeye runs (no ⌘Tab
// watcher, no menu bar item). The first argument is the extension's origin.
if CommandLine.arguments.dropFirst().first?.hasPrefix("chrome-extension://") == true { PageLink.serve() }
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--hold-app-pipe",
   let pid = pid_t(CommandLine.arguments[2]), pid > 0 { AppPipe.hold(until: pid) }

let arguments = CommandLine.arguments
if let i = arguments.firstIndex(of: "--watch-cmd-tab"), i + 1 < arguments.count, let pid = pid_t(arguments[i + 1]) {
    SystemSwitcher.watch(pid)
}
if arguments.contains("--restore-cmd-tab") {
    // Turn macOS's ⌘Tab back on, should a crash have left it off.
    SystemSwitcher.restore()
    print("macOS ⌘Tab is on again.")
    exit(0)
}
if let i = arguments.firstIndex(of: "--dump"), i + 1 < arguments.count { dump(arguments[i + 1]) }
if arguments.contains("--controls") { controls() }
if arguments.contains("--areas") { areas() }
if arguments.contains("--mouse-stats") { mouseStats() }
if arguments.contains("--dom") { dom() }

let app = NSApplication.shared
let delegate = AppDelegate()
if let i = arguments.firstIndex(of: "--demo"), i + 1 < arguments.count { delegate.demo = arguments[i + 1] }
if let i = arguments.firstIndex(of: "--nav-demo"), i + 1 < arguments.count {
    delegate.navDemo = arguments[i + 1].split(separator: ",").map(String.init)
}
if let i = arguments.firstIndex(of: "--switcher-demo") {
    delegate.switcherDemo = i + 1 < arguments.count ? arguments[i + 1] : "apps"
}
delegate.peekDemo = arguments.contains("--peek-demo")
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
