import SwiftUI
import ServiceManagement

final class PreviewWindow: NSWindow {
    let clock: ClockView
    var handleKey: ((NSEvent) -> Bool)?

    init(settings: ClockSettings, demo: @escaping () -> Void) {
        clock = ClockView(frame: .zero)
        let available = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1120, height: 720)
        let rect = NSRect(x: 0, y: 0, width: min(1120, available.width * 0.93),
                          height: min(730, available.height * 0.92))
        super.init(contentRect: rect, styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = "ClockClock 24"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        collectionBehavior = [.fullScreenPrimary]
        isReleasedWhenClosed = false
        isRestorable = false
        backgroundColor = .black
        let hosting = NSHostingView(rootView: Preview(settings: settings, clock: clock, demo: demo,
                                                      fullScreen: { [weak self] in self?.toggleFullScreen(nil) }))
        hosting.sizingOptions = []
        contentView = hosting
        minSize = NSSize(width: 740, height: 440)
        center()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, !event.isARepeat, handleKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    let settings: ClockSettings
    let desktop = Desktop()
    let playback: ClockPlayback
    private var energyMonitor: EnergyMonitor?
    private(set) var preview: PreviewWindow?
    private(set) var status: NSStatusItem?
    private var restoreInspector = true
    private var suspended: Set<Notification.Name> = []

    init(settings: ClockSettings) throws {
        self.settings = settings
        playback = try ClockPlayback(catalog: settings.catalog)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let launch = NSAppleEventManager.shared().currentAppleEvent
        let login = launch?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == OSType(keyAELaunchedAsLogInItem)
        NSWindow.allowsAutomaticWindowTabbing = false
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let icon = Bundle.main.image(forResource: "trayTemplate")
        icon?.size = NSSize(width: 20, height: 20)
        icon?.isTemplate = true
        item.button?.image = icon ?? NSImage(systemSymbolName: "clock", accessibilityDescription: "ClockClock 24")
        item.button?.toolTip = "ClockClock 24"
        let menu = NSMenu()
        menu.delegate = self
        menuNeedsUpdate(menu)
        item.menu = menu
        status = item
        settings.onChange = { [weak self] in self?.sync() }
        playback.onTick = { [weak self] in self?.render() }
        energyMonitor = EnergyMonitor { [weak self] energy in self?.settings.energy = energy }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(powerChanged), name: name, object: nil)
        }
        let notifications = NotificationCenter.default
        for name in [NSNotification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
            notifications.addObserver(self, selector: #selector(resync), name: name, object: nil)
        }
        notifications.addObserver(self, selector: #selector(screensChanged),
                                  name: NSApplication.didChangeScreenParametersNotification, object: nil)
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didChangeScreenNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            notifications.addObserver(self, selector: #selector(visibilityChanged), name: name, object: nil)
        }
        sync()
        if !login && !CommandLine.arguments.contains("--autostart") { openSettings() }
    }

    @objc func powerChanged(_ notification: Notification) {
        switch notification.name {
        case NSWorkspace.didWakeNotification: suspended.remove(NSWorkspace.willSleepNotification)
        case NSWorkspace.screensDidWakeNotification: suspended.remove(NSWorkspace.screensDidSleepNotification)
        case NSWorkspace.sessionDidBecomeActiveNotification: suspended.remove(NSWorkspace.sessionDidResignActiveNotification)
        default: suspended.insert(notification.name)
        }
        sync(resync: suspended.isEmpty)
    }

    @objc private func resync() {
        playback.timeChanged(format: settings.preferences.appearance.format)
        render()
    }

    @objc private func screensChanged() { sync() }

    @objc private func visibilityChanged(_ note: Notification) {
        guard note.object is PreviewWindow || note.object is DesktopWindow else { return }
        // Defer until AppKit has committed window ordering and any display changes.
        DispatchQueue.main.async { [weak self] in self?.render() }
    }

    private func sync(resync: Bool = false) {
        desktop.update(settings.preferences)
        render(force: resync)
    }

    private func render(force: Bool = false, demo: Bool = false) {
        let screen = preview?.screen ?? NSScreen.screens.first
        let display = ClockDisplay(screen)
        if settings.display != display { settings.display = display }
        do {
            try playback.update(desktops: desktop.windows.values.map(\.clock), preview: preview?.clock,
                                style: settings.preferences.appearance, energy: settings.energy,
                                paused: settings.paused, suspended: !suspended.isEmpty, force: force, demo: demo)
        } catch {
            playback.stop()
            if settings.error == nil {
                settings.error = "无法加载时钟，请重新解压完整应用。\n" + error.localizedDescription
                if preview == nil { openSettings() }
            }
        }
    }

    @objc func openSettings() { showWindow(inspector: true) }
    @objc func openClock() { showWindow(inspector: false) }

    private func showWindow(inspector: Bool) {
        settings.refreshLoginStatus()
        settings.inspector = inspector
        if preview == nil {
            let window = PreviewWindow(settings: settings, demo: { [weak self] in self?.play() })
            window.handleKey = { [weak self] event in self?.handleKey(event) ?? false }
            window.delegate = self
            preview = window
        }
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        preview?.makeKeyAndOrderFront(nil)
        render()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func windowDidBecomeKey(_ notification: Notification) {
        settings.refreshLoginStatus()
        render()
    }

    func windowWillClose(_ notification: Notification) {
        preview?.clock.freeze(at: CACurrentMediaTime())
        preview = nil
        settings.fullScreen = false
        render()
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        restoreInspector = settings.inspector
        settings.inspector = false
        settings.fullScreen = true
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        settings.fullScreen = false
        settings.inspector = restoreInspector
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (flags, event.charactersIgnoringModifiers?.lowercased()) {
        case ([], "c"): settings.inspector.toggle()
        case ([], "d"): play()
        case ([], "f"), ([.command, .control], "f"): preview?.toggleFullScreen(nil)
        case ([], "\u{1b}"):
            if settings.fullScreen { preview?.toggleFullScreen(nil) } else { settings.inspector = false }
        case (.command, ","): openSettings()
        case (.command, "w"): preview?.performClose(nil)
        case (.command, "m"): preview?.miniaturize(nil)
        case (.command, "q"): quit()
        default: return false
        }
        return true
    }

    @objc func play() { if !settings.energy.minimal { render(demo: true) } }

    @objc func toggleWallpaper() { settings.preferences.wallpaper.toggle() }
    @objc func togglePause() { settings.paused.toggle() }
    @objc func toggleLogin() {
        if settings.loginStatus == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        } else {
            settings.setLogin(settings.loginStatus != .enabled)
            if settings.error != nil || settings.loginStatus == .requiresApproval { openSettings() }
        }
    }

    @objc private func reload() { sync(resync: true) }

    @objc private func quit() { NSApp.terminate(nil) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        settings.refreshLoginStatus()
        menu.removeAllItems()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector, key: String = "", checked: Bool = false, enabled: Bool = true) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            item.state = checked ? .on : .off
            item.isEnabled = enabled
        }
        let wallpaper = settings.preferences.wallpaper
        add("ClockClock 24 设置…", #selector(openSettings), key: ",")
        add("打开时钟窗口", #selector(openClock))
        add("播放一次编舞", #selector(play), enabled: !settings.energy.minimal && (preview != nil || (wallpaper && !settings.paused)))
        menu.addItem(.separator())
        add("显示动态壁纸", #selector(toggleWallpaper), checked: wallpaper)
        add("暂停壁纸", #selector(togglePause), checked: settings.paused, enabled: wallpaper)
        add(settings.loginStatus == .requiresApproval ? "前往系统设置允许登录项…" : "登录时启动",
            #selector(toggleLogin), checked: settings.loginStatus == .enabled)
        add("重新加载时钟", #selector(reload), enabled: preview != nil || wallpaper)
        menu.addItem(.separator())
        add("退出 ClockClock 24", #selector(quit), key: "q")
    }

    func applicationWillTerminate(_ notification: Notification) {
        playback.stop()
        energyMonitor = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        if let status { NSStatusBar.system.removeStatusItem(status) }
    }
}
