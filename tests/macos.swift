import AppKit
import QuartzCore
import ServiceManagement

// This main is compiled only into the separate test bundle. Never touch the user's login items.
private final class TestLogin: LoginService {
    var status: SMAppService.Status = .notRegistered
    func register() throws { status = .enabled }
    func unregister() throws { status = .notRegistered }
}

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@main @MainActor
struct MacTests {
    static func check(_ result: Bool, _ title: String) throws {
        if !result { throw Failure(title) }
        print("PASS", title)
    }

    static func wait(_ title: String, until: () throws -> Bool) async throws {
        for _ in 0..<150 {
            if try until() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw Failure("Timed out: " + title)
    }

    private static func distance(_ a: Double, _ b: Double) -> Double {
        abs((a - b).remainder(dividingBy: 360))
    }

    private static func matchesTargets(_ view: ClockView) -> Bool {
        guard let score = view.score, view.handLayers.count == 48 else { return false }
        return zip(view.handLayers, score.hands).allSatisfy { layer, hand in
            let angle = 90 - atan2(layer.transform.m12, layer.transform.m11) * 180 / .pi
            return layer.contents != nil && distance(angle, hand.target) < 0.0001
        }
    }

    private static func testPolicy(_ catalog: Catalog, storage: UserDefaults, login: TestLogin) throws {
        let panel = ClockDisplay(maximum: 120, minimum: 24, builtIn: true)
        let external = ClockDisplay(maximum: 144, minimum: 48, builtIn: false)
        let fixed = ClockDisplay(maximum: 60, minimum: 60, builtIn: true)
        let normal = Energy(), battery = Energy(battery: true)
        try check(panel.isProMotion && !fixed.isProMotion && !external.isProMotion && external.variable &&
                  ClockDisplay(nil).maximum == 60, "ProMotion, fixed, external VRR and unknown displays")
        try check([normal, battery].allSatisfy { $0.fps("auto", maximum: panel.maximum) == 120 } &&
                  normal.fps("auto", maximum: external.maximum) == 144 && Energy.range(120).preferred == 120,
                  "Auto follows the display on battery and AC")
        try check(normal.fps("120", maximum: 60) == 60 && normal.fps("60", maximum: 120) == 60 &&
                  normal.fps("eco", maximum: 120) == 30 && normal.fps("auto", maximum: 0) == 60,
                  "Manual frame rates stay within the display limit")
        try check(Energy(lowPower: true).fps("auto", maximum: 120) == 60 &&
                  Energy(thermal: .serious).fps("auto", maximum: 120) == 30 &&
                  Energy(thermal: .critical).fps("auto", maximum: 120) == 0 &&
                  Energy(reduceMotion: true).mode(catalog.defaults, demo: true) == "quiet",
                  "System power, temperature and reduced motion take precedence")
        let date = Date(timeIntervalSince1970: 125)
        try check(abs(ClockPlayback.deadline(after: date, drift: false).timeIntervalSince1970 - 180.015) < 0.0001 &&
                  abs(ClockPlayback.deadline(after: date, drift: true).timeIntervalSince1970 - 130.015) < 0.0001,
                  "One-shot deadlines align with minute and drift boundaries")
        var legacy = Preferences(appearance: catalog.defaults)
        legacy.adaptiveVersion = nil
        legacy.appearance.fps = "60"
        legacy.appearance.theme = "oled"
        legacy.appearance.size = "96"
        storage.set(try JSONEncoder().encode(legacy), forKey: "ClockPreferences")
        func load() -> ClockSettings { ClockSettings(catalog: catalog, storage: storage, login: login) }
        let migrated = load()
        try check(migrated.preferences.appearance.fps == "auto" && migrated.preferences.appearance.theme == "oled"
                  && migrated.preferences.appearance.size == "96", "Upgrade the old 60 default and preserve style")
        migrated.preferences.appearance.fps = "60"
        try check(load().preferences.appearance.fps == "60", "Keep a new manual 60 FPS choice on relaunch")
        legacy.appearance.fps = "30"
        storage.set(try JSONEncoder().encode(legacy), forKey: "ClockPreferences")
        try check(load().preferences.appearance.fps == "30", "Keep other legacy manual choices")
        storage.removeObject(forKey: "ClockPreferences")
    }

    private static func testMotion(_ catalog: Catalog) throws {
        let engine = try ClockMotion()
        var maxError = 0.0
        for pattern in catalog.patterns.keys.sorted() {
            let still = try engine.score("1234", at: 999)
            let turn = try engine.score("1235", at: 1000, mode: "active", pattern: pattern)
            guard still.tracks.allSatisfy(\.isEmpty), turn.pattern == pattern else { throw Failure(pattern) }
            for (hand, knots) in zip(turn.hands, turn.tracks) {
                for (a, b) in zip(knots, knots.dropFirst()) {
                    guard a.time < b.time && b.degrees.isFinite else { throw Failure("Invalid key time: " + pattern) }
                    let expected = hand.angle(at: turn.start + (a.time + b.time) / 2)
                    maxError = max(maxError, distance((a.degrees + b.degrees) / 2, expected))
                }
                if let last = knots.last, distance(last.degrees, hand.target) > 1e-6 {
                    throw Failure("Incorrect final angle: " + pattern)
                }
            }
            let next = try engine.score("1236", at: 1001, mode: "active", pattern: pattern)
            for (before, after) in zip(turn.hands, next.hands) {
                guard distance(before.angle(at: 1001), after.angle(at: 1001)) < 1e-6 else {
                    throw Failure("Jump when interrupting " + pattern)
                }
            }
        }
        try check(maxError <= 0.01001, "12 scores, holds, correct endpoints, interpolation within 0.01° and continuous interrupts")
    }

    private static func testPlayback(_ view: ClockView, catalog: Catalog) throws {
        let player = try ClockPlayback(catalog: catalog)
        defer { player.stop() }
        let date = Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 12, minute: 34, second: 5),
                                             matchingPolicy: .nextTime)!
        var style = catalog.defaults
        style.theme = "gold"
        style.choreography = "orbit"
        let now = CACurrentMediaTime()
        func update(_ seconds: Double, force: Bool = false, energy: Energy = Energy(), offset: Double = 0) throws {
            try player.update(desktops: [view], preview: nil, style: style, energy: energy, paused: false,
                              suspended: false, force: force, date: date.addingTimeInterval(seconds), now: now + offset)
        }
        try update(0, force: true)
        try check(matchesTargets(view) && view.handLayers.allSatisfy { $0.animationKeys() == nil } &&
                  player.nextWake == ClockPlayback.deadline(after: date, drift: false), "Static clock has no animations until the next minute")
        try update(60)
        guard let original = view.score, let body = view.handLayers.first,
              let turn = body.animation(forKey: "turn") as? CAKeyframeAnimation,
              let mix = body.sublayers?.first?.animation(forKey: "mix") as? CAKeyframeAnimation,
              let tiles = body.animation(forKey: "reflection") as? CAKeyframeAnimation else {
            throw Failure("Missing native rotation or reflection")
        }
        let rate = Float(ClockDisplay(view.window?.screen).maximum)
        try check(original.pattern == "orbit" && matchesTargets(view) && turn.preferredFrameRateRange.preferred == rate &&
                  turn.values?.count == turn.keyTimes?.count && turn.keyTimes?.last == 1,
                  "Minute change starts native rotation at the screen target")
        try check(mix.values?.count == mix.keyTimes?.count && mix.preferredFrameRateRange.preferred == rate &&
                  tiles.keyTimes?.count == (tiles.values?.count ?? -2) + 1 && tiles.calculationMode == .discrete &&
                  tiles.beginTime == turn.beginTime && mix.duration == turn.duration,
                  "Metal reflections interpolate between adjacent atlas frames on the same timeline")
        player.timeChanged(format: style.format, date: date.addingTimeInterval(60))
        try update(60)
        try check(view.score === original && player.nextWake != nil && body.animation(forKey: "turn") != nil,
                  "A same-minute system clock correction preserves the spin and reschedules the timer")
        style.fps = "60"
        try update(61, offset: 1)
        try check(view.score === original && body.animation(forKey: "turn")?.beginTime == turn.beginTime &&
                  view.fps == min(60, Int(rate)), "Changing the requested rate keeps the current pose and original phase")
        style.fps = "auto"
        try update(62, energy: Energy(battery: true), offset: 2)
        try check(view.score === original && view.fps == Int(rate), "Switching power source preserves the running choreography")
        style.fps = "eco"
        try update(64, offset: 4)
        try update(120, offset: 60)
        let moving = view.handLayers.filter { $0.animation(forKey: "turn") != nil }.count
        try check(view.score?.pattern == "quiet" && moving > 0 && moving < 48 && view.fps <= 30,
                  "Optional eco mode only moves changed hands on a minute tick")
        try update(180, energy: Energy(thermal: .critical), offset: 120)
        try check(view.fps == 0 && view.score?.text == "1237" && matchesTargets(view) &&
                  view.handLayers.allSatisfy { $0.animationKeys() == nil }, "Critical thermal state updates the time without animation")
        try update(0, offset: 125)
        try check(view.score?.pattern == "snap" && view.score?.text == "1234", "A backwards time jump resynchronizes immediately")
    }

    private static func testSettling(_ view: ClockView, catalog: Catalog) async throws {
        let player = try ClockPlayback(catalog: catalog)
        defer { player.stop() }
        var style = catalog.defaults
        style.mode = "quiet"
        let date = Date().addingTimeInterval(3600)
        for second in [0.0, 60.0] {
            try player.update(desktops: [view], preview: nil, style: style, energy: Energy(), paused: false,
                              suspended: false, date: date.addingTimeInterval(second))
        }
        CATransaction.flush()
        guard let score = view.score, let last = score.tracks.compactMap({ $0.last?.time }).max(),
              view.handLayers.contains(where: { $0.animation(forKey: "turn") != nil }) else {
            throw Failure("No active minute transition")
        }
        try await wait("native animation completion") {
            guard CACurrentMediaTime() > score.start + last else { return false }
            return zip(view.handLayers, score.hands).allSatisfy { layer, hand in
                guard let t = layer.presentation()?.transform else { return false }
                return distance(90 - atan2(t.m12, t.m11) * 180 / .pi, hand.target) < 0.001
                    && layer.animation(forKey: "turn") == nil
            }
        }
        try check(view.score === score && matchesTargets(view), "All 48 hands settle exactly and release completed animations")
    }

    private static func run(_ controller: AppController, storage: UserDefaults, login: TestLogin) async throws {
        let settings = controller.settings
        let catalog = settings.catalog
        try await wait("application launch") { controller.status != nil }
        try check(catalog.themes.count == 14 && catalog.patterns.count == 12 &&
                  catalog.options["fps"]?.count == 8 && catalog.defaults.fps == "auto", "Bundled catalog and defaults")
        try testPolicy(catalog, storage: storage, login: login)
        try testMotion(catalog)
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
            return wallpaper.running && wallpaper.score?.text == ClockPlayback.time(Date(), format: "24")
        }
        try check(matchesTargets(wallpaper) && Bundle.main.url(forResource: "Web", withExtension: nil) == nil,
                  "Native desktop paints 48 hands at local time without a web page")
        // A real minute tick must not race the two isolated clock instances below.
        controller.playback.stop()
        try await testSettling(wallpaper, catalog: catalog)
        try testPlayback(wallpaper, catalog: catalog)
        // Restore the app's timeline after the deterministic, isolated minute transitions.
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        settings.energy = Energy()
        controller.openSettings()
        guard let preview = controller.preview, preview.isVisible else { throw Failure("Missing preview") }
        let surface = preview.clock
        try await wait("preview") { surface.running && wallpaper.running }
        try check(surface.bounds.width > 350 && surface.bounds.height > 300 && matchesTargets(surface),
                  "Visible SwiftUI preview has room to render")
        controller.play()
        for theme in catalog.themes {
            settings.preferences.appearance.theme = theme.id
            guard [surface, wallpaper].allSatisfy({ $0.themeID == theme.id && matchesTargets($0) }) else {
                throw Failure("Missing assets: " + theme.id)
            }
        }
        try check(surface.score === wallpaper.score, "All 14 materials and a shared timeline across windows")
        for pattern in catalog.patterns.keys.sorted() {
            settings.preferences.appearance.choreography = pattern
            controller.play()
            guard surface.score?.pattern == pattern && surface.score === wallpaper.score &&
                  surface.handLayers.contains(where: { $0.animation(forKey: "turn") != nil }) else {
                throw Failure("Demo did not select " + pattern)
            }
        }
        try check(matchesTargets(surface) && matchesTargets(wallpaper), "All 12 live demo selections and interrupted transitions")
        settings.preferences.appearance.format = "12"
        settings.preferences.appearance.fps = "120"
        settings.preferences.appearance.size = "72"
        settings.preferences.appearance.drift = true
        settings.preferences.appearance.choreography = "spiral"
        controller.play()
        let restored = ClockSettings(catalog: catalog, storage: storage, login: login)
        try check(restored.preferences == settings.preferences && surface.score?.pattern == "spiral" &&
                  surface.score?.text == ClockPlayback.time(Date(), format: "12"), "Demo, size, format, FPS, drift and persistence")
        settings.energy = Energy(reduceMotion: true)
        controller.play()
        try check(surface.score?.pattern == "snap" && surface.handLayers.allSatisfy { $0.animationKeys() == nil } &&
                  settings.preferences == restored.preferences, "Reduced motion cancels demos without rewriting preferences")
        settings.energy = Energy()
        controller.play()
        controller.togglePause()
        try check(!wallpaper.running && wallpaper.handLayers.allSatisfy { $0.animationKeys() == nil } && surface.running,
                  "Pausing the desktop leaves preview interactive")
        controller.powerChanged(Notification(name: NSWorkspace.willSleepNotification))
        controller.powerChanged(Notification(name: NSWorkspace.screensDidSleepNotification))
        controller.powerChanged(Notification(name: NSWorkspace.didWakeNotification))
        try check(!surface.running && controller.playback.nextWake == nil, "Pending display sleep stops all clock timers")
        controller.powerChanged(Notification(name: NSWorkspace.screensDidWakeNotification))
        try check(surface.running && !wallpaper.running, "Nested sleep and wake respect a manual pause")
        controller.togglePause()
        try check(wallpaper.running && wallpaper.score?.text == ClockPlayback.time(Date(), format: "12"),
                  "Resume resynchronizes the wallpaper")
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
        desktop.orderOut(nil)
        try await wait("occlusion") { !wallpaper.running && controller.playback.nextWake == nil }
        desktop.orderFrontRegardless()
        try await wait("visible again") { wallpaper.running && controller.playback.nextWake != nil }
        try check(wallpaper.score?.pattern == "snap" && matchesTargets(wallpaper),
                  "With no visible surfaces the clock stops and redraws on return")
        controller.toggleWallpaper()
        try check(!desktop.isVisible && controller.desktop.windows.isEmpty && controller.playback.nextWake == nil,
                  "Wallpaper off removes the overlay and its wakeup")
        controller.toggleWallpaper()
        controller.toggleWallpaper()
        controller.toggleWallpaper()
        settings.preferences.allDisplays = true
        let windows = controller.desktop.windows
        try check(windows.count == NSScreen.screens.count && !windows.isEmpty &&
                  windows.values.allSatisfy { matchesTargets($0.clock) }, "Rapid toggles and one clock per connected screen")
        controller.togglePause()
        controller.toggleWallpaper()
        controller.toggleWallpaper()
        guard let frozen = controller.desktop.windows.values.first?.clock else { throw Failure("Missing paused desktop") }
        try check(!frozen.running && matchesTargets(frozen) && controller.playback.nextWake == nil &&
                  frozen.themeID == settings.preferences.appearance.theme,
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
        let profile = CommandLine.arguments.contains("--profile")
        if profile { settings.preferences.wallpaper = false }
        let controller = try AppController(settings: settings)
        app.delegate = controller
        DispatchQueue.main.async {
            Task { @MainActor in
                do {
                    if profile {
                        guard #available(macOS 14.0, *) else { throw Failure("Profiling needs macOS 14 or later") }
                        try await FrameProbe.run(catalog: settings.catalog)
                    } else {
                        try await run(controller, storage: storage, login: login)
                    }
                    storage.removePersistentDomain(forName: suite)
                    app.terminate(nil)
                } catch {
                    storage.removePersistentDomain(forName: suite)
                    fputs("FAIL \(error)\n", stderr)
                    exit(1)
                }
            }
        }
        withExtendedLifetime(controller) { app.run() }
    }
}
