import AppKit
import IOKit.ps
import QuartzCore

/// Inspect the current mode of each screen, including a fixed refresh rate the user selected.
struct ClockDisplay: Equatable {
    let maximum, minimum: Int
    let builtIn: Bool
    var variable: Bool { minimum < maximum }
    var isProMotion: Bool { builtIn && variable && maximum > 60 }

    init(maximum: Int, minimum: Int, builtIn: Bool) {
        self.maximum = maximum > 0 ? maximum : 60
        self.minimum = minimum > 0 ? min(minimum, self.maximum) : self.maximum
        self.builtIn = builtIn
    }

    @MainActor init(_ screen: NSScreen?) {
        let shortest = screen?.minimumRefreshInterval ?? 0
        let longest = screen?.maximumRefreshInterval ?? 0
        let hardware = screen?.maximumFramesPerSecond ?? 0
        let mode = shortest > 0 ? Int((1 / shortest).rounded()) : hardware
        let id = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        self.init(maximum: hardware > 0 && mode > 0 ? min(hardware, mode) : mode,
                  minimum: longest > 0 ? Int((1 / longest).rounded()) : mode,
                  builtIn: id.map { CGDisplayIsBuiltin($0) != 0 } ?? false)
    }
}

/// Battery power alone never throttles ProMotion. System restrictions take precedence.
struct Energy: Equatable {
    var battery = false
    var lowPower = false
    var thermal: ProcessInfo.ThermalState = .nominal
    var reduceMotion = false

    @MainActor static func current() -> Energy {
        let info = ProcessInfo.processInfo
        let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        let source = snapshot.flatMap { IOPSGetProvidingPowerSourceType($0)?.takeUnretainedValue() as String? }
        return Energy(battery: source == kIOPSBatteryPowerValue, lowPower: info.isLowPowerModeEnabled,
                      thermal: info.thermalState,
                      reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    var minimal: Bool { thermal == .serious || thermal == .critical || reduceMotion }

    func fps(_ choice: String, maximum: Int) -> Int {
        let screen = maximum > 0 ? maximum : 60
        if thermal == .critical { return 0 }
        if minimal || choice == "eco" { return min(30, screen) }
        return min(screen, Int(choice) ?? screen, lowPower ? 60 : screen)
    }

    static func range(_ rate: Int) -> CAFrameRateRange {
        let top = Float(rate)
        return CAFrameRateRange(minimum: top > 60 ? min(80, top) : min(30, top), maximum: top, preferred: top)
    }

    func mode(_ style: Appearance, demo: Bool) -> String {
        if minimal || (style.fps == "eco" && !demo) { return "quiet" }
        return demo ? "active" : style.mode
    }

    func description(_ choice: String, display: ClockDisplay) -> String {
        if thermal == .critical { return "温度过高，暂时只更新数字" }
        let reason: String
        if reduceMotion { reason = "减少动态效果" }
        else if thermal == .serious { reason = "温度较高" }
        else if choice == "eco" { reason = "仅转动变化的指针" }
        else if lowPower { reason = "低电量模式" }
        else if display.isProMotion { reason = battery ? "电池 · ProMotion" : "接电 · ProMotion" }
        else if display.variable { reason = "可变刷新率" }
        else { reason = "当前显示器" }
        return "\(reason) · 动画目标 \(fps(choice, maximum: display.maximum)) FPS"
    }
}

@MainActor
final class EnergyMonitor {
    private var powerSource: CFRunLoopSource?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private nonisolated static let changed = Notification.Name("ClockPowerSourceChanged")

    init(onChange: @escaping @MainActor (Energy) -> Void) {
        // Unlike a battery-percentage observer this wakes only on AC / limited-power changes.
        powerSource = IOPSCreateLimitedPowerNotification({ _ in
            NotificationCenter.default.post(name: EnergyMonitor.changed, object: nil)
        }, nil)?.takeRetainedValue()
        if let powerSource { CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .commonModes) }
        let workspace = NSWorkspace.shared.notificationCenter
        let names: [(NotificationCenter, Notification.Name)] = [
            (.default, Self.changed), (.default, .NSProcessInfoPowerStateDidChange),
            (.default, ProcessInfo.thermalStateDidChangeNotification),
            (workspace, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
        ]
        for (center, name) in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in onChange(.current()) }
            }
            observers.append((center, token))
        }
    }

    deinit {
        if let powerSource { CFRunLoopSourceInvalidate(powerSource) }
        for (center, token) in observers { center.removeObserver(token) }
    }
}
