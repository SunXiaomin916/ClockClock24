import AppKit
import QuartzCore

/// The entire app has one nonrepeating wall-clock timer, independent of display count.
/// No active surface means no scheduled wakeup. Time and screen changes arrive as notifications.
@MainActor
final class ClockPlayback {
    private let motion: ClockMotion
    private let artwork: ClockArtwork
    private var timer: Timer?
    private var running = false
    private var previousDate: Date?
    private var previousEnergy: Energy?
    private var previousFPS: String?
    private(set) var score: ClockScore?
    var onTick: (() -> Void)?
    var nextWake: Date? { timer?.fireDate }

    init(catalog: Catalog) throws {
        motion = try ClockMotion()
        artwork = ClockArtwork(catalog)
    }

    static func time(_ date: Date, format: String) -> String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        let hour = parts.hour ?? 0
        return String(format: "%02d%02d", format == "12" ? (hour + 11) % 12 + 1 : hour, parts.minute ?? 0)
    }

    static func deadline(after date: Date, drift: Bool) -> Date {
        let step: Double = drift ? 10 : 60
        let boundary = (floor(date.timeIntervalSince1970 / step) + 1) * step
        return Date(timeIntervalSince1970: boundary + 0.015)
    }

    func update(desktops: [ClockView], preview: ClockView?, style: Appearance, energy: Energy,
                paused: Bool, suspended: Bool, force: Bool = false, demo: Bool = false,
                date: Date = Date(), now: Double = CACurrentMediaTime()) throws {
        let views = desktops + (preview.map { [$0] } ?? [])
        let active = views.filter { $0.visible && !suspended && ($0 === preview || !paused) }
        if active.isEmpty {
            stop()
            for view in views { view.freeze(at: now) }
        }
        // AppKit may report occluded before a new window reaches the display. Always
        // supply a first still, including when a surface was created while paused.
        guard !active.isEmpty || views.contains(where: { $0.score == nil }) else { return }
        let text = Self.time(date, format: style.format)
        let gap = previousDate.map { date.timeIntervalSince($0) } ?? 0
        let restrict = (energy.minimal && previousEnergy?.minimal != true)
            || (style.fps == "eco" && previousFPS != "eco")
        if !running || force || restrict || gap < 0 || gap > 90 || energy.thermal == .critical {
            score = try motion.score(text, at: now)
        } else if text != score?.text || demo {
            score = try motion.score(text, at: now, mode: energy.mode(style, demo: demo), pattern: style.choreography)
        }
        guard let score else { return }
        previousDate = date
        previousEnergy = energy
        previousFPS = style.fps
        running = !active.isEmpty
        for view in views {
            if !view.visible && view.score != nil { view.freeze(at: now); continue }
            try view.show(score, appearance: style, energy: energy, artwork: artwork,
                          active: active.contains { $0 === view }, date: date, now: now)
        }
        if running { schedule(Self.deadline(after: date, drift: style.drift && !energy.minimal)) }
    }

    private func schedule(_ date: Date) {
        guard timer?.isValid != true || timer?.fireDate != date else { return }
        timer?.invalidate()
        let next = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.onTick?() }
        }
        next.tolerance = 0.05
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }

    // A small network time correction can produce a clock-change notification
    // mid-spin. Re-arm the wall-clock timer without cutting the choreography short.
    func timeChanged(format: String, date: Date = Date()) {
        timer?.invalidate()
        timer = nil
        previousDate = nil
        if score?.text != Self.time(date, format: format) { running = false }
    }

    func stop() {
        running = false
        timer?.invalidate()
        timer = nil
    }
}
