import AppKit
import ApplicationServices
import Observation
import ScreenCaptureKit
import SwiftUI

// Private WindowServer calls, the same ones app switchers such as AltTab use. There is no
// public way to turn off macOS's own ⌘Tab, or to get a window's number from Accessibility.
@_silgen_name("CGSSetSymbolicHotKeyEnabled")
private func CGSSetSymbolicHotKeyEnabled(_ hotKey: Int32, _ enabled: Bool) -> Int32
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> Int32

/// macOS's own app switcher. While Hawkeye's replaces it, the system one is off; it is turned
/// back on whenever Hawkeye quits, is killed (build.sh does), or crashes. A force quit can't be
/// caught, so a small watcher process (`Hawkeye --watch-cmd-tab <pid>`) turns it back on when
/// Hawkeye exits in any way. `Hawkeye --restore-cmd-tab` also turns it back on by hand.
enum SystemSwitcher {
    /// Symbolic hot keys 1 and 2: ⌘Tab and ⌘⇧Tab.
    private static let hotKeys: [Int32] = [1, 2]
    private(set) static var replaced = false
    private static var signalSources: [DispatchSourceSignal] = []

    static func replace() {
        installRestoreOnExit()
        startWatcher()
        for key in hotKeys { _ = CGSSetSymbolicHotKeyEnabled(key, false) }
        replaced = true
    }

    static func restore() {
        for key in hotKeys { _ = CGSSetSymbolicHotKeyEnabled(key, true) }
        replaced = false
    }

    private static var watcher: Process?

    /// A copy of Hawkeye's executable that waits for this process to exit, then restores ⌘Tab.
    private static func startWatcher() {
        guard watcher?.isRunning != true, let executable = Bundle.main.executableURL else { return }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--watch-cmd-tab", String(getpid())]
        try? process.run()
        watcher = process
    }

    /// The watcher itself: restore ⌘Tab once `pid` has exited, then exit.
    static func watch(_ pid: pid_t) -> Never {
        if kill(pid, 0) != 0 { restore(); exit(0) }
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler {
            restore()
            exit(0)
        }
        source.resume()
        withExtendedLifetime(source) { dispatchMain() }
    }

    private static func installRestoreOnExit() {
        guard signalSources.isEmpty else { return }
        atexit { SystemSwitcher.restore() }
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { exit(0) } // atexit restores
            source.resume()
            signalSources.append(source)
        }
        // A crash: best effort, then crash as usual.
        for number in [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE] {
            signal(number) { number in
                SystemSwitcher.restore()
                signal(number, SIG_DFL)
                raise(number)
            }
        }
    }
}

/// Apps in the order they were last used, like macOS's switcher: the frontmost app first.
final class AppOrder {
    private var pids: [pid_t] = []

    init() {
        // Seed from the windows on screen, front to back, then the remaining apps.
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for entry in info where entry[kCGWindowLayer as String] as? Int == 0 {
            if let pid = entry[kCGWindowOwnerPID as String] as? pid_t, !pids.contains(pid) { pids.append(pid) }
        }
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier { used(front) }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.used(app.processIdentifier)
        }
        center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.pids.removeAll { $0 == app.processIdentifier }
        }
    }

    private func used(_ pid: pid_t) {
        pids.removeAll { $0 == pid }
        pids.insert(pid, at: 0)
    }

    /// Regular (Dock) apps, most recently used first; Hawkeye itself is left out.
    func apps() -> [NSRunningApplication] {
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier { used(front) }
        let mine = getpid()
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != mine && !$0.isTerminated
        }
        let rank = Dictionary(uniqueKeysWithValues: pids.enumerated().map { ($1, $0) })
        return running.enumerated().sorted { a, b in
            (rank[a.element.processIdentifier] ?? pids.count + a.offset) < (rank[b.element.processIdentifier] ?? pids.count + b.offset)
        }.map(\.element)
    }
}

/// Moving the selection in a grid with the arrow keys: left and right run through every tile
/// and wrap around; up and down move a whole row and stop at the edges.
enum GridNav {
    static func move(_ index: Int, count: Int, columns: Int, _ direction: Nav.Direction) -> Int {
        guard count > 0 else { return 0 }
        switch direction {
        case .left: return (index - 1 + count) % count
        case .right: return (index + 1) % count
        case .up: return index - columns >= 0 ? index - columns : index
        case .down: return index + columns < count ? index + columns : index
        }
    }

    /// Columns for a grid: apps in rows of up to 8, windows in rows of up to 4, kept square-ish.
    static func columns(count: Int, windows: Bool) -> Int {
        guard windows else { return max(1, min(count, 8)) }
        if count <= 3 { return max(count, 1) }
        if count == 4 { return 2 }
        return min(4, Int(Double(count).squareRoot().rounded(.up)))
    }
}

struct Tile: Identifiable {
    let id: Int
    let title: String
    var subtitle: String?
    let icon: NSImage?
    /// A window's picture, filled in once captured.
    var image: CGImage?
}

@Observable
final class SwitcherModel {
    enum Stage { case hidden, apps, windows }
    var stage: Stage = .hidden
    var tiles: [Tile] = []
    var selected = 0
    var columns = 1
    /// The app whose windows are shown.
    var appName = ""
    var appIcon: NSImage?
}

/// Hawkeye's ⌘Tab. Hold ⌘ and press Tab: a grid of apps, most recently used first, with the
/// previous app selected. Tab, ⇧Tab and the arrow keys move; releasing ⌘ switches. If the app
/// has more than one window, a second grid shows them; the arrow keys pick one and Return opens
/// it. Esc, a click or any other key leaves the app's front window as it is.
/// Used on the main thread only; background work hops back to it (hence `@unchecked Sendable`).
final class Switcher: @unchecked Sendable {
    let model = SwitcherModel()
    private let tap: KeyTap
    private let order = AppOrder()
    private var panel: NSPanel?
    private var apps: [NSRunningApplication] = []
    private var windows: [(element: AXUIElement, minimized: Bool)] = []
    private var windowsApp: NSRunningApplication?
    private var showing: DispatchWorkItem?
    /// Bumped on every switch, so slow window lookups and captures from an older one are dropped.
    private var generation = 0
    private let queue = DispatchQueue(label: "Hawkeye.switcher", qos: .userInteractive)

    init(tap: KeyTap) {
        self.tap = tap
        tap.onSwitch = { [weak self] key in self?.handle(key) }
    }

    func handle(_ key: SwitchKey) {
        switch (tap.switching, key) {
        case (_, .start(let reverse)): start(reverse: reverse)
        case (.apps, .step(let offset)): select((model.selected + offset + apps.count) % max(apps.count, 1))
        case (.windows, .step(let offset)): select((model.selected + offset + windows.count) % max(windows.count, 1))
        case (.apps, .arrow(let direction)), (.windows, .arrow(let direction)):
            select(GridNav.move(model.selected, count: model.tiles.count, columns: model.columns, direction))
        case (.apps, .commit): commit()
        case (.windows, .commit): choose()
        case (_, .cancel): hide()
        default: break
        }
    }

    // MARK: Apps

    private func start(reverse: Bool) {
        generation += 1
        apps = order.apps()
        guard !apps.isEmpty else { return hide() }
        tap.switching = .apps
        model.stage = .apps
        model.tiles = apps.enumerated().map { i, app in
            Tile(id: i, title: app.localizedName ?? "App", subtitle: app.isHidden ? "Hidden" : nil, icon: app.icon)
        }
        model.columns = GridNav.columns(count: apps.count, windows: false)
        model.selected = apps.count > 1 ? (reverse ? apps.count - 1 : 1) : 0
        // A quick ⌘Tab switches without the grid flashing up; holding ⌘ shows it.
        showing?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.show() }
        showing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func select(_ index: Int) {
        guard model.tiles.indices.contains(index) else { return }
        model.selected = index
        if panel == nil { show() } // pressing Tab again means looking for an app
    }

    private func commit() {
        guard apps.indices.contains(model.selected) else { return hide() }
        let app = apps[model.selected]
        hide()
        activate(app)
        offerWindows(of: app, unlessInputSince: tap.inputs)
    }

    private func activate(_ app: NSRunningApplication) {
        if app.isHidden { app.unhide() }
        app.activate()
        // A background app's activate() can be ignored; Accessibility brings it forward anyway.
        let pid = app.processIdentifier
        queue.async {
            let element = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(element, 0.5)
            AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
    }

    // MARK: Windows

    /// After switching: if the app has several windows, show them to pick from. A lone
    /// minimized window is brought back instead, since there is nothing else to show. If a key
    /// or click came after `inputs` while the windows were looked up, the grid isn't shown: it
    /// would take a Return or an arrow already meant for the app.
    func offerWindows(of app: NSRunningApplication, unlessInputSince inputs: Int? = nil) {
        let token = generation
        let pid = app.processIdentifier
        queue.async { [weak self] in
            let found = Self.windows(of: pid)
            DispatchQueue.main.async {
                guard let self, self.generation == token, self.tap.switching == .off else { return }
                if let inputs, self.tap.inputs != inputs { return }
                if found.count == 1, found[0].minimized {
                    return self.raise(found[0].element, minimized: true, pid: pid)
                }
                guard found.count > 1 else { return }
                self.present(found, of: app)
            }
        }
    }

    private func present(_ found: [(element: AXUIElement, minimized: Bool, title: String, id: CGWindowID)],
                         of app: NSRunningApplication) {
        windows = found.map { ($0.element, $0.minimized) }
        windowsApp = app
        tap.switching = .windows
        model.stage = .windows
        model.appName = app.localizedName ?? "App"
        model.appIcon = app.icon
        model.tiles = found.enumerated().map { i, window in
            Tile(id: i, title: window.title.isEmpty ? model.appName : window.title,
                 subtitle: window.minimized ? "Minimized" : nil, icon: app.icon)
        }
        model.columns = GridNav.columns(count: found.count, windows: true)
        model.selected = 0 // the front window: Return keeps it
        show()
        capture(found.map(\.id))
    }

    private func choose() {
        guard windows.indices.contains(model.selected), let app = windowsApp else { return hide() }
        let window = windows[model.selected]
        hide()
        raise(window.element, minimized: window.minimized, pid: app.processIdentifier)
    }

    private func raise(_ window: AXUIElement, minimized: Bool, pid: pid_t) {
        queue.async {
            if minimized { AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            let element = AXUIElementCreateApplication(pid)
            AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
    }

    /// The app's standard windows on this Space, front to back, minimized ones included.
    private static func windows(of pid: pid_t) -> [(element: AXUIElement, minimized: Bool, title: String, id: CGWindowID)] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let list = Walker.attribute(app, "AXWindows") as? [AXUIElement] else { return [] }
        return list.compactMap { window in
            guard Walker.attribute(window, "AXSubrole") as? String == "AXStandardWindow" else { return nil }
            var id: CGWindowID = 0
            _ = _AXUIElementGetWindow(window, &id)
            return (window, Walker.attribute(window, "AXMinimized") as? Bool ?? false,
                    Walker.attribute(window, "AXTitle") as? String ?? "", id)
        }
    }

    /// Pictures of the windows, small, filled into their tiles as they arrive. Needs Screen
    /// Recording; without it the tiles keep the app icon. Minimized windows can't be captured.
    private func capture(_ ids: [CGWindowID]) {
        let token = generation
        guard CGPreflightScreenCaptureAccess() else { return }
        Task.detached { [self] in
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            else { return }
            await withTaskGroup(of: (Int, CGImage)?.self) { group in
                for (index, id) in ids.enumerated() {
                    guard id != 0, let window = content.windows.first(where: { $0.windowID == id }),
                          window.frame.width > 1, window.frame.height > 1 else { continue }
                    group.addTask {
                        let filter = SCContentFilter(desktopIndependentWindow: window)
                        let config = SCStreamConfiguration()
                        let scale = min(1, 520 / window.frame.width)
                        config.width = Int(window.frame.width * scale)
                        config.height = Int(window.frame.height * scale)
                        config.showsCursor = false
                        config.ignoreShadowsSingleWindow = true
                        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                        else { return nil }
                        return (index, image)
                    }
                }
                for await result in group {
                    guard let (index, image) = result else { continue }
                    await MainActor.run {
                        guard self.generation == token, self.model.tiles.indices.contains(index) else { return }
                        self.model.tiles[index].image = image
                    }
                }
            }
        }
    }

    // MARK: Panel

    private func show() {
        showing?.cancel()
        showing = nil
        guard panel == nil, model.stage != .hidden else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true // keyboard only; a click closes it and goes to the app
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: SwitcherView(model: model))
        host.sizingOptions = []
        panel.contentView = host
        panel.setFrame(screen.frame, display: false)
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func hide() {
        showing?.cancel()
        showing = nil
        tap.switching = .off
        model.stage = .hidden
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct SwitcherView: View {
    let model: SwitcherModel

    var body: some View {
        let windows = model.stage == .windows
        let tileWidth: CGFloat = windows ? 240 : 96
        VStack(spacing: 14) {
            if windows {
                HStack(spacing: 8) {
                    if let icon = model.appIcon { Image(nsImage: icon).resizable().frame(width: 22, height: 22) }
                    Text("\(model.appName) · \(model.tiles.count) windows").font(.system(size: 14, weight: .semibold))
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(tileWidth), spacing: 12), count: model.columns),
                      spacing: 12) {
                ForEach(model.tiles) { tile in
                    TileView(tile: tile, selected: tile.id == model.selected, windows: windows, width: tileWidth)
                }
            }
            Text(windows ? "arrows to pick  ↩ open  esc keep" : "⇥ or arrows  release ⌘ to switch  esc cancel")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .fixedSize() // a lazy grid would otherwise stretch the glass across the screen
        .padding(20)
        .glassEffect(.regular.tint(.black.opacity(0.35)), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.1), value: model.selected)
    }
}

private struct TileView: View {
    let tile: Tile
    let selected: Bool
    let windows: Bool
    let width: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: windows ? 14 : 18, style: .continuous)
        VStack(spacing: 6) {
            if windows {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.black.opacity(0.18))
                    if let image = tile.image {
                        Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    } else if let icon = tile.icon {
                        Image(nsImage: icon).resizable().frame(width: 56, height: 56).opacity(0.85)
                    }
                }
                .frame(width: width - 16, height: (width - 16) * 0.62)
            } else if let icon = tile.icon {
                Image(nsImage: icon).resizable().frame(width: 64, height: 64)
            }
            Text(tile.title)
                .font(.system(size: windows ? 12 : 11, weight: selected ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: width - 12)
            if let subtitle = tile.subtitle {
                Text(subtitle).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .frame(width: width)
        .background(shape.fill(selected ? Color.white.opacity(0.2) : .clear))
        .overlay(shape.strokeBorder(selected ? Color.cyan : .clear, lineWidth: 2))
        .opacity(tile.subtitle == "Hidden" && !selected ? 0.6 : 1)
    }
}
