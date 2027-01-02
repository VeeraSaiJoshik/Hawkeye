import AppKit
import SwiftUI

/// A key panel for the menu's search field that leaves the user's app frontmost.
final class MenuPanel: NSPanel {
    private static let size = NSSize(width: 776, height: 578)
    private let navigation = MenuNavigation()
    private unowned let owner: AppDelegate

    init(delegate: AppDelegate) {
        owner = delegate
        super.init(contentRect: NSRect(origin: .zero, size: Self.size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Hawkeye"
        appearance = NSAppearance(named: .darkAqua)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        isMovableByWindowBackground = true
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }

    func show() {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let available = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        let width = min(Self.size.width, available.width), height = min(Self.size.height, available.height)
        setFrame(NSRect(x: available.midX - width / 2, y: available.midY - height / 2,
                        width: width, height: height), display: false)
        navigation.query = ""
        if !isVisible {
            let host = NSHostingView(rootView: HawkeyeMenu(owner: owner, navigation: navigation,
                                                           dismiss: { [weak self] in self?.orderOut(nil) }))
            host.sizingOptions = []
            contentView = host
        }
        makeKeyAndOrderFront(nil)
    }

    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        // Stop observing app launches and refreshing permission and usage data while hidden.
        contentView = nil
    }

    override func resignKey() {
        super.resignKey()
        if isVisible { orderOut(nil) }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if flags == .command, let key = event.charactersIgnoringModifiers {
                if key == "w" { orderOut(nil); return }
                if key == "q" { NSApp.terminate(nil); return }
                if let index = Int(key), (1...MenuSection.allCases.count).contains(index) {
                    navigation.section = MenuSection.allCases[index - 1]
                    return
                }
                if key == "f" {
                    navigation.section = .apps
                    navigation.focusSearch += 1
                    return
                }
                if let edit = ["a": "selectAll:", "x": "cut:", "c": "copy:", "v": "paste:", "z": "undo:"][key],
                   NSApp.sendAction(Selector(edit), to: nil, from: self) { return }
            }
            if flags.isEmpty, event.keyCode == 53 {
                if navigation.section == .apps && !navigation.query.isEmpty { navigation.query = "" }
                else { orderOut(nil) }
                return
            }
            if flags.isEmpty, navigation.section == .apps {
                if event.keyCode == 125 || event.keyCode == 126 {
                    navigation.move(event.keyCode == 125 ? 1 : -1, in: owner.appAccess)
                    return
                }
                if event.keyCode == 36 || event.keyCode == 76,
                   let app = navigation.chosen(in: navigation.filtered(owner.appAccess)) {
                    if !event.isARepeat { owner.appAccess.choose(app) }
                    return
                }
            }
        }
        super.sendEvent(event)
    }
}

private enum MenuSection: String, CaseIterable {
    case apps = "App Access", shortcuts = "Shortcuts", mouse = "Mouse Time", settings = "Settings"

    var icon: String {
        switch self {
        case .apps: "square.grid.2x2"
        case .shortcuts: "keyboard"
        case .mouse: "computermouse"
        case .settings: "gearshape"
        }
    }
}

@Observable private final class MenuNavigation {
    var section = MenuSection.apps
    var query = "" { didSet { selected = nil } }
    var selected: String?
    var focusSearch = 0

    func filtered(_ access: AppAccess) -> [AccessApp] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return access.apps.filter { text.isEmpty || $0.name.localizedCaseInsensitiveContains(text) }
    }

    func move(_ delta: Int, in access: AppAccess) {
        let choices = filtered(access)
        guard !choices.isEmpty else { return }
        let current = chosen(in: choices)?.id
        let index = choices.firstIndex { $0.id == current } ?? (delta > 0 ? -1 : choices.count)
        selected = choices[min(max(0, index + delta), choices.count - 1)].id
    }

    func chosen(in choices: [AccessApp]) -> AccessApp? {
        if let selected, let app = choices.first(where: { $0.id == selected }) { return app }
        return query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : choices.first
    }
}

private struct HawkeyeMenu: View {
    unowned let owner: AppDelegate
    let navigation: MenuNavigation
    let dismiss: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: MenuSection?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        HStack(spacing: 0) {
            sidebar.frame(width: 198)
            Divider()
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text(navigation.section.rawValue).font(.system(size: 24, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(action: dismiss) { Image(systemName: "xmark").fontWeight(.semibold).frame(width: 22, height: 24) }
                        .buttonStyle(.glass).buttonBorderShape(.circle).help("Close (Esc)")
                        .accessibilityLabel("Close Hawkeye menu")
                }
                .padding(.horizontal, 26).padding(.top, 22).padding(.bottom, 16)
                Group {
                    switch navigation.section {
                    case .apps: AppAccessView(access: owner.appAccess, navigation: navigation)
                    case .shortcuts: ShortcutsView()
                    case .mouse: MouseTimeView(owner: owner)
                    case .settings: SettingsView(owner: owner)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .background(.black.opacity(0.14))
        }
        .background {
            if opaque { shape.fill(Color(nsColor: .windowBackgroundColor)) }
            else {
                // The glass alone amplifies saturated wallpaper colors even with a black tint.
                shape.fill(Color(white: 0.10).opacity(0.74))
                    .glassEffect(.regular.tint(.black.opacity(0.45)), in: shape)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.13), lineWidth: 1))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: navigation.section)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
                Text("Hawkeye").font(.system(size: 19, weight: .bold))
            }
            .padding(.leading, 5).padding(.top, 20).padding(.bottom, 22)
            ForEach(Array(MenuSection.allCases.enumerated()), id: \.element) { index, item in
                Button { navigation.section = item } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.icon).font(.system(size: 16, weight: .medium)).frame(width: 21)
                        Text(item.rawValue).font(.system(size: 14, weight: .medium))
                        Spacer()
                    }
                    .padding(.horizontal, 12).frame(height: 40)
                    .foregroundStyle(.white.opacity(item == navigation.section ? 1 : 0.82))
                    .background(.white.opacity(item == navigation.section ? 0.15 : hovered == item ? 0.07 : 0), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? item : nil }
                .accessibilityAddTraits(item == navigation.section ? .isSelected : [])
                .help("\(item.rawValue) (⌘\(index + 1))")
            }
            Spacer(minLength: 10)
            Button { owner.openHawkeye() } label: {
                Label("Search Screen", systemImage: "scope")
                    .font(.system(size: 13, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(.glass).buttonBorderShape(.capsule)
            .padding(.bottom, 18)
        }
        .padding(.horizontal, 12)
    }
}

private struct AppAccessView: View {
    let access: AppAccess
    @Bindable var navigation: MenuNavigation
    @FocusState private var searching: Bool

    var body: some View {
        let apps = navigation.filtered(access)
        let selected = navigation.chosen(in: apps)?.id
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search apps", text: $navigation.query)
                        .textFieldStyle(.plain).focused($searching).font(.system(size: 14)).tint(.white)
                    if !navigation.query.isEmpty {
                        Button { navigation.query = ""; searching = true } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain).accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 13).frame(height: 36)
                .background(.primary.opacity(0.07), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(searching ? 0.38 : 0.10), lineWidth: 1))
                .onTapGesture { searching = true }
                Button { access.refresh() } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 22, height: 24)
                }
                .buttonStyle(.glass).buttonBorderShape(.circle).disabled(access.updating)
                .accessibilityLabel("Refresh apps").help("Refresh apps")
            }
            .padding(.horizontal, 26).padding(.bottom, 12)
            if apps.isEmpty {
                if access.updating { ProgressView("Looking for apps…").frame(maxWidth: .infinity, maxHeight: .infinity) }
                else {
                    ContentUnavailableView(navigation.query.isEmpty ? "No compatible apps" : "No matching apps",
                                           systemImage: "square.grid.2x2",
                                           description: Text(navigation.query.isEmpty ? "Open an app, then refresh the list." : "Try another app name."))
                }
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(apps) { app in
                                AppRow(app: app, access: access, selected: app.id == selected)
                                    .id(app.id)
                            }
                        }.padding(.horizontal, 14)
                    }
                    .onChange(of: navigation.selected) { _, id in
                        if let id { scroll.scrollTo(id) }
                    }
                    .onChange(of: navigation.query) { _, _ in
                        if let first = apps.first { scroll.scrollTo(first.id, anchor: .top) }
                    }
                }
            }
            Divider()
            HStack {
                Text("\(apps.count) \(apps.count == 1 ? "app" : "apps")")
                Spacer()
                Text("↑ ↓  Select     ↩  Open     ⌘F  Search")
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
            .padding(.horizontal, 26).frame(height: 40)
        }
        .onChange(of: navigation.focusSearch) { searching = true }
        .onAppear { searching = true }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in access.refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in access.refresh() }
    }
}

private struct AppRow: View {
    let app: AccessApp
    let access: AppAccess
    let selected: Bool
    @State private var hovered = false

    private var action: String {
        if access.status(app) == .noPage { return "Retry" }
        if access.status(app) != nil || app.engine == .dia { return "Open" }
        return app.engine != .chrome && !app.running.isEmpty ? "Relaunch…" : "Connect…"
    }

    private var detail: String {
        if let progress = access.busy[app.id] { return progress }
        switch access.status(app) {
        case .ready: return "CDP connected"
        case .unavailable: return "CDP unavailable · Accessibility"
        case .noPage: return "CDP detected · No controls verified"
        case .starting: return "Opening…"
        case nil:
            if app.engine == .dia { return "Page Reader extension" }
            if access.verified(app) { return "CDP disconnected · Connected previously" }
            return "\(app.engine.rawValue) · CDP unverified"
        }
    }

    var body: some View {
        Button { access.choose(app) } label: {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                    .resizable().frame(width: 40, height: 40).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(detail).font(.system(size: 12))
                        .foregroundStyle(access.status(app) == .ready ? Color.green : Color.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if access.busy[app.id] != nil { ProgressView().controlSize(.small) }
                else {
                    Text(action).font(.system(size: 12, weight: .medium)).padding(.horizontal, 14)
                        .frame(minWidth: 94, minHeight: 28)
                        .foregroundStyle(selected ? Color.black : Color.primary)
                        .background(.white.opacity(selected ? 0.90 : 0.10), in: Capsule())
                }
            }
            .padding(.horizontal, 12).frame(height: 60)
            .background(.white.opacity(selected ? 0.11 : hovered ? 0.06 : 0),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(access.busy[app.id] != nil)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("\(app.name) · \(detail)")
    }
}

private struct ShortcutsView: View {
    private let keys = [
        ("Toggle Hawkeye menu", "⌃ ⌘ ,"),
        ("Search this window", "Double-tap ⌘"),
        ("Search the whole screen", "Hold ⌘"),
        ("Navigate controls", "Triple-tap ⌘"),
        ("Choose a scroll area", "⌃ ⌘ S"),
        ("Cycle scroll areas", "⌥ ←  /  →"),
        ("Choose a window", "⌘ ⇧ Tab"),
        ("Focus a nearby window", "⌃ ⌘ Arrow"),
        ("Move between controls", "⌘ ⇧ Arrow")
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(keys, id: \.0) { title, key in
                    HStack {
                        Text(title)
                        Spacer()
                        Text(key).fontWeight(.medium).padding(.horizontal, 10).frame(height: 26)
                            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .frame(height: 48)
                    Divider()
                }
            }
            .padding(.horizontal, 26).padding(.bottom, 20)
        }
    }
}

private struct MouseTimeView: View {
    unowned let owner: AppDelegate
    @State private var showShare = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Time using a mouse or trackpad as a share of your active time.")
                    .foregroundStyle(.secondary)
                TimelineView(.periodic(from: .now, by: 5)) { _ in
                    let mouse = owner.mouseTime
                    VStack(spacing: 22) {
                        tally(mouse.today, "Today")
                        tally(mouse.week, "Last 7 days")
                        tally(mouse.ledger.allTime, mouse.firstDay.map { "Since \($0)" } ?? "All time")
                    }
                }
                Divider()
                Toggle("Show today’s mouse share in the menu bar", isOn: $showShare)
                    .toggleStyle(.switch).tint(.white)
                    .onChange(of: showShare) { _, value in
                        if value != owner.showsMouseShare { owner.toggleMouseShare() }
                    }
            }
            .padding(.horizontal, 26).padding(.bottom, 22)
        }
        .onAppear { showShare = owner.showsMouseShare }
    }

    private func tally(_ input: InputTally, _ title: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Text(input.share).font(.system(size: 21, weight: .semibold, design: .rounded))
            }
            ProgressView(value: Double(input.mouse), total: Double(max(1, input.active)))
                .tint(.white)
            Text(input.active == 0 ? "No activity yet" : "\(InputTally.duration(input.mouse)) of \(InputTally.duration(input.active)) active")
                .foregroundStyle(.secondary)
        }
    }
}

private struct SettingsView: View {
    unowned let owner: AppDelegate
    @State private var replace = false
    @AppStorage(Controller.continuousClickingKey) private var continuousClicking = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Permissions").font(.headline)
                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    VStack(spacing: 18) {
                        permission("Accessibility", "Navigate and press controls", granted: Permissions.accessibility,
                                   request: Permissions.requestAccessibility)
                        permission("Screen Recording", "Recognize visible text on screen", granted: Permissions.screenRecording,
                                   request: Permissions.requestScreenRecording)
                    }
                }
                Divider()
                Toggle(isOn: $continuousClicking) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Continuous Clicking").fontWeight(.medium)
                        Text("Press Return in an empty search to click the last button again.")
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch).tint(.white)
                Toggle("Replace ⌘Tab with Hawkeye’s app switcher", isOn: $replace)
                    .toggleStyle(.switch).tint(.white)
                    .onChange(of: replace) { _, value in
                        if value != owner.wantsCommandTab { owner.toggleCommandTab() }
                    }
                Divider()
                HStack {
                    Button("Relaunch Hawkeye") { owner.relaunch() }
                    Spacer()
                    Button("Quit Hawkeye", role: .destructive) { NSApp.terminate(nil) }
                }
                .buttonStyle(.glass).controlSize(.large)
            }
            .padding(.horizontal, 26).padding(.bottom, 22)
        }
        .onAppear { replace = owner.wantsCommandTab }
    }

    private func permission(_ title: String, _ detail: String, granted: Bool, request: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.medium)
                Text(detail).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Label("Granted", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).fontWeight(.medium)
            } else { Button("Allow…", action: request).buttonStyle(.glass) }
        }
    }
}
