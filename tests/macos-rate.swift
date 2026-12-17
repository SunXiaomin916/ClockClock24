import AppKit
import QuartzCore

// Diagnostic only. Nothing in the shipped application requests display-link callbacks.
// Sample an actual desktop hand in the middle of the continuous 540° "orbit" phase.
@available(macOS 14.0, *)
@MainActor
final class FrameProbe: NSObject {
    private let layer: CALayer
    private let screen: NSScreen
    private let start: Double
    private var times: [Double] = []
    private var angles: [CGFloat] = []
    private var reflections: [Float] = []
    private var stamps: Set<Double> = []

    init(layer: CALayer, screen: NSScreen, start: Double) {
        self.layer = layer
        self.screen = screen
        self.start = start
    }

    @objc private func sample(_ link: CADisplayLink) {
        guard link.timestamp >= start, link.timestamp < start + 3,
              let hand = layer.presentation() else { return }
        times.append(link.timestamp)
        angles.append(atan2(hand.transform.m12, hand.transform.m11))
        stamps.insert(screen.lastDisplayUpdateTimestamp)
        if let overlay = layer.sublayers?.first?.presentation() { reflections.append(overlay.opacity) }
    }

    private func report() throws {
        guard let first = times.first, let last = times.last, last > first else {
            throw Failure("No samples. Keep the desktop visible and the display awake.")
        }
        let deltas = zip(times, times.dropFirst()).map { ($1 - $0) * 1000 }.sorted()
        let turns = zip(angles, angles.dropFirst()).filter { abs($1 - $0) > 1e-7 }.count
        let blends = zip(reflections, reflections.dropFirst()).filter { $0 != $1 }.count
        guard turns > 0 else { throw Failure("Stationary hand during the spin") }
        print(String(format: "  %d samples, %d framebuffer timestamps, %d angle changes (%.2f/s), p50 %.2f ms, p95 %.2f ms",
                     times.count, stamps.count, turns, Double(turns) / (last - first),
                     deltas[deltas.count / 2], deltas[Int(Double(deltas.count) * 0.95)]))
        if !reflections.isEmpty { print("  Metal highlight changes:", blends) }
    }

    static func run(catalog: Catalog) async throws {
        guard let screen = NSScreen.screens.first else { throw Failure("No display") }
        let window = DesktopWindow(screen: screen)
        let view = window.clock
        let playback = try ClockPlayback(catalog: catalog)
        window.orderFrontRegardless()
        defer { playback.stop(); window.close() }
        try await MacTests.wait("visible desktop") { view.visible }
        let display = ClockDisplay(screen)
        print("Display mode: \(display.minimum)–\(display.maximum) Hz. Presentation-layer sampling, not a panel measurement.")
        let date = Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 12, minute: 34, second: 5),
                                             matchingPolicy: .nextTime)!
        for (theme, choice) in [("oled", "auto"), ("gold", "auto"), ("oled", "60")] {
            var style = catalog.defaults
            style.theme = theme
            style.fps = choice
            style.size = "96"
            style.choreography = "orbit"
            let energy = Energy.current()
            guard !energy.minimal else { throw Failure("Motion limited by system settings or temperature") }
            for demo in [false, true] {
                try playback.update(desktops: [view], preview: nil, style: style, energy: energy,
                                    paused: false, suspended: false, force: !demo, demo: demo, date: date)
            }
            CATransaction.flush()
            guard let layer = view.handLayers.first, let turn = layer.animation(forKey: "turn"),
                  let spin = view.score?.hands.first?.segments.max(by: { $0.ms < $1.ms }), spin.ms > 3000 else {
                throw Failure("Missing orbit animation")
            }
            let start = spin.at / 1000 + (spin.ms / 1000 - 3) / 2
            let probe = FrameProbe(layer: layer, screen: screen, start: start)
            let link = view.displayLink(target: probe, selector: #selector(sample))
            defer { link.invalidate() }
            // Leave the link at the system default for auto. For the manual control,
            // request the same range as the animation on the sampling link too.
            if choice != "auto" { link.preferredFrameRateRange = turn.preferredFrameRateRange }
            print("\(theme) \(choice), animation target \(view.fps) FPS, sampler \(choice)")
            link.add(to: .main, forMode: .common)
            try await Task.sleep(nanoseconds: UInt64(max(0, start + 3.15 - CACurrentMediaTime()) * 1e9))
            try probe.report()
        }
    }
}
