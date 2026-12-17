import AppKit

/// Keep the full screen bounds, including the strips normally reserved for the menu bar and Dock.
final class DesktopWindow: NSWindow {
    let clock: ClockView

    init(screen: NSScreen) {
        clock = ClockView(frame: NSRect(origin: .zero, size: screen.frame.size))
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        ignoresMouseEvents = true
        hasShadow = false
        hidesOnDeactivate = false
        animationBehavior = .none
        backgroundColor = .black
        contentView = clock
        setFrame(screen.frame, display: true)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
final class Desktop {
    private(set) var windows: [CGDirectDisplayID: DesktopWindow] = [:]

    func update(_ preferences: Preferences) {
        // screens.first is the menu-bar display. NSScreen.main follows the focused window.
        let screens = NSScreen.screens
        let targets = preferences.wallpaper ? screens.prefix(preferences.allDisplays ? screens.count : 1) : []
        var next: [CGDirectDisplayID: DesktopWindow] = [:]
        for screen in targets {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
                else { continue }
            let window = windows[id] ?? DesktopWindow(screen: screen)
            if window.frame != screen.frame { window.setFrame(screen.frame, display: true) }
            if !window.isVisible { window.orderFrontRegardless() }
            next[id] = window
        }
        for (id, window) in windows where next[id] == nil {
            window.clock.freeze(at: CACurrentMediaTime())
            window.close()
        }
        windows = next
    }
}
