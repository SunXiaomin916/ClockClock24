import AppKit
import ServiceManagement
import WebKit

// This main is compiled only into the separate test bundle. Never touch the user's login items.
private final class TestLogin: LoginService {
    var status: SMAppService.Status = .notRegistered
    func register() throws { status = .enabled }
    func unregister() throws { status = .notRegistered }
}

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@main @MainActor
private struct MacTests {
    static func check(_ result: Bool, _ title: String) throws {
        if !result { throw Failure(title) }
        print("PASS", title)
    }

    static func wait(_ title: String, until: () async throws -> Bool) async throws {
        for _ in 0..<150 {
            if try await until() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw Failure("Timed out: " + title)
    }

    static func matches(_ view: ClockView, _ predicate: String) async throws -> Bool {
        guard view.ready else { return false }
        return try await view.evaluateJavaScript("Boolean(window.CC24 && (" + predicate + "))") as? Bool == true
    }

    static func run(_ controller: AppController, storage: UserDefaults, login: TestLogin) async throws {
        let settings = controller.settings
        let catalog = settings.catalog
        try await wait("application launch") { controller.status != nil }
        try check(catalog.themes.count == 14 && catalog.patterns.count == 12 &&
                  catalog.options["fps"]?.count == 6 && catalog.defaults.fps == "60", "Bundled catalog and defaults")
        try check(controller.status?.button?.image != nil && controller.preview == nil &&
                  settings.loginStatus == .notRegistered, "Login launch opens the menu bar without a preview")
        guard let menu = controller.status?.menu else { throw Failure("No menu") }
        try check(menu.items.contains { $0.action == #selector(AppController.toggleWallpaper) && $0.state == .on } &&
                  menu.items.contains { $0.action == #selector(AppController.toggleLogin) && $0.state == .off },
                  "Menu reflects wallpaper and login defaults")
        guard let desktop = controller.desktop.windows.values.first, let display = NSScreen.screens.first else {
            throw Failure("Desktop was not created")
        }
        let level = desktop.level.rawValue
        try check(desktop.frame == display.frame && desktop.isVisible && desktop.ignoresMouseEvents &&
                  !desktop.canBecomeKey && !desktop.canBecomeMain &&
                  level > CGWindowLevelForKey(.desktopWindow) && level < CGWindowLevelForKey(.desktopIconWindow)
                  && desktop.collectionBehavior.contains(.canJoinAllSpaces),
                  "Full display, below icons, nonactivating, click-through and available across Spaces")
        let wallpaper = desktop.clock
        try await wait("wallpaper renderer") {
            if let error = settings.error { throw Failure(error) }
            return try await matches(wallpaper, """
                CC24.getDiagnostics().host && CC24.getDiagnostics().frames > 0 &&
                CC24.getTime() === ClockClockTime.formatTime(new Date(), '24')
                """)
        }
        try check(try await matches(wallpaper, """
            location.protocol === 'file:' && CC24.getAngles().length === 48 &&
            getComputedStyle(document.getElementById('gear')).display === 'none' &&
            !document.querySelector('video,audio,iframe') && typeof window.require === 'undefined' &&
            performance.getEntriesByType('resource').every(e => /^(file|data):/.test(e.name))
            """), "Offline desktop paints 48 hands at local time, with web controls hidden")

        controller.openSettings()
        guard let preview = controller.preview, preview.isVisible else { throw Failure("Missing preview") }
        try await wait("preview") {
            try await matches(preview.clock, "CC24.getDiagnostics().host && CC24.getDiagnostics().frames > 0")
        }
        let surface = preview.clock
        try check(surface.bounds.width > 350 && surface.bounds.height > 300, "Visible SwiftUI preview has room to render")
        let settingsJS = "CC24.getSettings()"
        // A minute change or demo can keep RAF active for the entire material sweep.
        // Inspect the face redraw count independently of the animation's frame loop.
        controller.play()
        for theme in catalog.themes {
            let same = settings.preferences.appearance.theme == theme.id
            guard let before = try await surface.evaluateJavaScript("CC24.getDiagnostics().staticDraws") as? Int
                else { throw Failure("Missing renderer diagnostics") }
            settings.preferences.appearance.theme = theme.id
            try await wait(theme.id) {
                try await matches(surface, """
                    CC24.getSettings().theme === '\(theme.id)' &&
                    CC24.getDiagnostics().staticDraws >= \(same ? before : before + 1)
                    """)
            }
        }
        try check(try await matches(wallpaper, settingsJS + ".theme === 'pari_dust'"), "All 14 materials and live preference sync")
        for pattern in catalog.options["choreography"] ?? [] where pattern != "auto" {
            settings.preferences.appearance.choreography = pattern
            controller.play()
            try await wait("selected score " + pattern) {
                try await matches(surface, """
                    CC24.getSettings().choreography === '\(pattern)' &&
                    (matchMedia('(prefers-reduced-motion: reduce)').matches ?
                        CC24.getDiagnostics().pattern === 'quiet' : CC24.getDiagnostics().pattern === '\(pattern)')
                    """)
            }
        }
        try check(try await matches(surface, "CC24.getAngles().every(Number.isFinite)"),
                  "All 12 choreography selections and interrupted transitions")
        settings.preferences.appearance.format = "12"
        settings.preferences.appearance.fps = "120"
        settings.preferences.appearance.size = "72"
        settings.preferences.appearance.drift = true
        settings.preferences.appearance.choreography = "spiral"
        controller.play()
        try await wait("demo begins") {
            try await matches(surface, """
                CC24.getSettings().drift && CC24.getSettings().size === '72' &&
                CC24.getDiagnostics().effectiveFps === 120 && CC24.getSettings().format === '12' &&
                ((CC24.getDiagnostics().pattern === 'spiral' && CC24.getDiagnostics().moving) ||
                 matchMedia('(prefers-reduced-motion: reduce)').matches)
                """)
        }
        let restored = ClockSettings(catalog: catalog, storage: storage, login: login)
        try check(restored.preferences == settings.preferences, "Demo, size, format, FPS, drift and persistence")
        controller.togglePause()
        try await wait("pause") { try await matches(wallpaper, """
            CC24.getDiagnostics().paused && !CC24.getDiagnostics().pendingRAF && !CC24.getDiagnostics().pendingTimer
            """) }
        try check(try await matches(surface, "!CC24.getDiagnostics().paused"), "Pausing the desktop leaves preview interactive")
        controller.powerChanged(Notification(name: NSWorkspace.willSleepNotification))
        controller.powerChanged(Notification(name: NSWorkspace.screensDidSleepNotification))
        controller.powerChanged(Notification(name: NSWorkspace.didWakeNotification))
        try await wait("screen still asleep") { try await matches(surface, "CC24.getDiagnostics().paused") }
        controller.powerChanged(Notification(name: NSWorkspace.screensDidWakeNotification))
        try await wait("preview resumed") { try await matches(surface, "!CC24.getDiagnostics().paused") }
        try check(try await matches(wallpaper, "CC24.getDiagnostics().paused"), "Nested sleep and wake respect a manual pause")
        controller.togglePause()
        try await wait("wallpaper resumed at local time") {
            try await matches(wallpaper, "!CC24.getDiagnostics().paused && CC24.getTime() === ClockClockTime.formatTime(new Date(), '12')")
        }
        controller.toggleLogin()
        try check(login.status == .enabled && settings.loginStatus == .enabled, "Login opt-in via a test service")
        controller.toggleLogin()
        try check(login.status == .notRegistered, "Login opt-out via a test service")
        login.status = .requiresApproval
        settings.refreshLoginStatus()
        try check(settings.loginStatus == .requiresApproval, "System approval state is distinct from enabled")
        controller.openClock()
        try check(!settings.inspector && controller.preview === preview, "Clock-only mode reuses the same window")
        preview.performClose(nil)
        try check(controller.preview == nil && desktop.isVisible, "Closing the preview leaves the desktop running")
        controller.toggleWallpaper()
        try check(!desktop.isVisible && controller.desktop.windows.isEmpty, "Wallpaper off removes the overlay")
        controller.toggleWallpaper()
        controller.toggleWallpaper()
        controller.toggleWallpaper()
        settings.preferences.allDisplays = true
        let windows = controller.desktop.windows
        try check(windows.count == NSScreen.screens.count && !windows.isEmpty,
                  "Rapid toggles and one window per connected screen")
        for window in windows.values {
            try await wait("recreated desktop") {
                try await matches(window.clock, "CC24.getDiagnostics().frames > 0 && CC24.getSettings().theme === 'pari_dust'")
            }
        }
        controller.togglePause()
        controller.toggleWallpaper()
        controller.toggleWallpaper()
        guard let frozen = controller.desktop.windows.values.first?.clock else { throw Failure("Missing paused desktop") }
        try await wait("paused desktop paints on recreation") {
            try await matches(frozen, """
                CC24.getDiagnostics().paused && CC24.getDiagnostics().frames > 0 &&
                CC24.getSettings().theme === 'pari_dust' && !CC24.getDiagnostics().pendingTimer &&
                !CC24.getDiagnostics().pendingRAF
                """)
        }
        try check(try await matches(frozen, "CC24.getDiagnostics().drawnClocks >= 24"),
                  "Recreating a paused desktop paints all faces before stopping")
        controller.toggleWallpaper()
        settings.preferences.appearance.theme = "invalid"
        let repaired = ClockSettings(catalog: catalog, storage: storage, login: login)
        try check(repaired.preferences.appearance.theme == catalog.defaults.theme &&
                  repaired.preferences.appearance.fps == "120" && !repaired.preferences.wallpaper,
                  "Invalid saved choice falls back without losing valid settings")
        try check(settings.error == nil, "No renderer errors")
    }

    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let suite = "local.clockclock24.tests." + UUID().uuidString
        let storage = UserDefaults(suiteName: suite)!
        let login = TestLogin()
        let settings = ClockSettings(catalog: try Catalog.load(), storage: storage, login: login)
        let controller = AppController(settings: settings)
        app.delegate = controller
        DispatchQueue.main.async {
            Task { @MainActor in
                do {
                    try await run(controller, storage: storage, login: login)
                    storage.removePersistentDomain(forName: suite)
                    app.terminate(nil)
                } catch {
                    storage.removePersistentDomain(forName: suite)
                    fputs("FAIL \(error)\n", stderr)
                    exit(1)
                }
            }
        }
        app.run()
    }
}
