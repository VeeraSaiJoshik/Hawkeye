import AppKit

/// Bundled frameworks identify candidates. Only a successful page read verifies CDP.
struct AccessApp {
    enum Engine: String { case electron = "Electron", cef = "CEF", chrome = "Chromium", dia = "Dia" }
    let url: URL
    let id: String
    let name: String
    let engine: Engine
    let version: String
    var verificationKey: String { "cdpVerified.\(id)" }

    init?(_ url: URL) {
        guard url.pathExtension == "app", let bundle = Bundle(url: url),
              let id = bundle.bundleIdentifier, let executable = bundle.executableURL,
              FileManager.default.isExecutableFile(atPath: executable.path),
              bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool != true else { return nil }
        let frameworks = url.appendingPathComponent("Contents/Frameworks")
        if ["com.google.Chrome", "org.chromium.Chromium", "com.google.Chrome.canary"].contains(id) {
            engine = .chrome
        } else if id == "company.thebrowser.dia" {
            engine = .dia
        } else if FileManager.default.fileExists(atPath: frameworks.appendingPathComponent("Electron Framework.framework").path) {
            engine = .electron
        } else if FileManager.default.fileExists(atPath: frameworks.appendingPathComponent("Chromium Embedded Framework.framework").path) {
            engine = .cef
        } else { return nil }
        self.id = id
        self.url = url
        name = url.deletingPathExtension().lastPathComponent
        version = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    }

    static func discover() -> [AccessApp] {
        let fm = FileManager.default
        var urls = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleURL)
        for root in fm.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask]) {
            urls += (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        }
        var seen: Set<String> = []
        return urls.compactMap(AccessApp.init).filter { seen.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var running: [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier: id) }

    /// Never reopen a user's normal browser profile with debugging enabled.
    var arguments: [String] {
        guard engine == .chrome else { return [] }
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Hawkeye/Browser Profiles/\(id)")
        return ["--user-data-dir=\(directory.path)", "--no-first-run", "--no-default-browser-check"]
    }
}

final class AppAccess: NSObject, NSMenuDelegate {
    let menu = NSMenu(title: "App Access")
    private var apps: [AccessApp] = []
    private var updating = false
    private var busy: [String: String] = [:]
    private enum Status: String {
        case starting = "Opening…"
        case ready = "CDP connected"
        case noPage = "CDP detected · Check page again…"
        case unavailable = "CDP unavailable · Accessibility"
    }
    private var active: [String: (reader: DesktopReader, status: Status)] = [:]

    override init() {
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        refresh()
        menuNeedsUpdate(menu)
    }

    func refresh() {
        guard !updating else { return }
        updating = true
        DispatchQueue.global(qos: .utility).async {
            let apps = AccessApp.discover()
            DispatchQueue.main.async { [weak self] in
                self?.apps = apps
                self?.updating = false
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func note(_ text: String) {
            menu.addItem(withTitle: text, action: nil, keyEquivalent: "").isEnabled = false
        }
        note("Choose an app to open or relaunch with Hawkeye")
        if apps.isEmpty { note(updating ? "Looking for apps…" : "No compatible apps found") }
        for live in [true, false] {
            let group = apps.filter { (active[$0.id] != nil) == live }
            guard !group.isEmpty else { continue }
            menu.addItem(.separator())
            note(live ? "Opened with Hawkeye" : "Installed apps")
            for app in group {
                let connected = active[app.id]
                let verified = !app.version.isEmpty && UserDefaults.standard.string(forKey: app.verificationKey) == app.version
                let status: String
                if let progress = busy[app.id] { status = progress }
                else if let connected { status = connected.status.rawValue }
                else if app.engine == .dia { status = "Page Reader extension" }
                else if verified { status = "CDP verified previously" }
                else { status = "\(app.engine.rawValue) · Check CDP…" }
                let item = menu.addItem(withTitle: "\(app.name) — \(status)", action: #selector(choose(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = app
                item.isEnabled = busy[app.id] == nil
                let icon = NSWorkspace.shared.icon(forFile: app.url.path)
                icon.size = NSSize(width: 16, height: 16)
                item.image = icon
            }
        }
    }

    private func explain(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? AccessApp, busy[app.id] == nil else { return }
        if app.engine == .dia {
            NSWorkspace.shared.open(app.url)
            return
        }
        if let current = active[app.id], let running = NSRunningApplication(processIdentifier: current.reader.pipe.pid),
           running.bundleIdentifier == app.id {
            running.activate()
            if current.status == .noPage { check(app, reader: current.reader) }
            return
        }
        let running = app.engine == .chrome ? [] : app.running
        guard running.count <= 1, running.first?.bundleURL?.standardizedFileURL == app.url.standardizedFileURL || running.isEmpty else {
            explain("Multiple copies of \(app.name)", "Quit the extra copies and try again.")
            return
        }
        let verb = running.isEmpty ? "Open" : "Relaunch"
        let alert = NSAlert()
        alert.messageText = "\(verb) \(app.name) with Hawkeye?"
        let details = app.engine == .chrome
            ? "Hawkeye will open a separate browser profile. Your regular windows stay open."
            : running.isEmpty ? "The app will open with renderer accessibility enabled."
                : "Save any work first. The app will quit normally and reopen. Playback may stop."
        alert.informativeText = details + "\n\nHawkeye will request private DevTools (CDP) access to read visible controls and text for keyboard navigation. If unavailable, it will use macOS Accessibility and OCR."
        alert.addButton(withTitle: "\(verb) and Check")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        busy[app.id] = "Opening…"
        Task { @MainActor in
            if let previous = running.first, !previous.isTerminated {
                busy[app.id] = "Waiting for quit…"
                if previous.terminate() {
                    for _ in 0..<150 where !previous.isTerminated {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                }
                guard previous.isTerminated, app.running.isEmpty else {
                    busy[app.id] = nil
                    explain("\(app.name) is still running", "Hawkeye left the app open. Finish any save prompts before trying again.")
                    return
                }
            }
            launch(app)
        }
    }

    private func launch(_ app: AccessApp) {
        guard let executable = Bundle(url: app.url)?.executableURL else {
            busy[app.id] = nil
            explain("Couldn’t find \(app.name)", "Reopen the menu to refresh the list.")
            return
        }
        busy[app.id] = "Checking CDP…"
        do {
            let pipe = try AppPipe(executable: executable, arguments: app.arguments)
            let reader = DesktopReader(pipe: pipe)
            let pid = pipe.pid
            active[app.id] = (reader, .starting)
            Thread.detachNewThread { [weak self] in
                var status: Int32 = 0
                while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
                DispatchQueue.main.async {
                    reader.unregister()
                    guard let self, self.active[app.id]?.reader === reader else { return }
                    self.active[app.id] = nil
                    if self.busy.removeValue(forKey: app.id) != nil {
                        self.explain("Couldn’t connect to \(app.name)", "The app exited before Hawkeye could finish checking it.")
                    }
                }
            }
            try pipe.preserveApp()
            check(app, reader: reader)
        } catch {
            busy[app.id] = nil
            if active[app.id] != nil { active[app.id]?.status = .unavailable }
            explain("Couldn’t connect to \(app.name)", error.localizedDescription)
        }
    }

    private func check(_ app: AccessApp, reader: DesktopReader) {
        busy[app.id] = "Checking CDP…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let until = ProcessInfo.processInfo.systemUptime + 10
            var status = Status.unavailable
            if reader.pipe.call("Browser.getVersion", until: until)?["protocolVersion"] is String {
                status = .noPage
                while ProcessInfo.processInfo.systemUptime < until {
                    if reader.request(["op": "check"], timeout: 1)?["ready"] as? Bool == true {
                        status = .ready
                        break
                    }
                    Thread.sleep(forTimeInterval: 0.25)
                }
            }
            DispatchQueue.main.async {
                guard let self, self.active[app.id]?.reader === reader else { return }
                self.busy[app.id] = nil
                if status == .ready {
                    reader.register()
                    UserDefaults.standard.set(app.version, forKey: app.verificationKey)
                }
                self.active[app.id]?.status = status
            }
        }
    }
}
