import AppKit
import QuartzCore

/// A matte hand uses one sprite. A metal hand also selects a reflection tile by angle.
/// No per-frame application callback or full-size transparent drawing buffer is needed.
@MainActor
private final class ClockHand {
    let body = CALayer()
    private let shadow: CALayer?
    private let highlight: CALayer?
    private let strip: ClockArtwork.Strip

    init(strip: ClockArtwork.Strip, center: CGPoint, board: CALayer) {
        self.strip = strip
        func place(_ layer: CALayer, image: CGImage, position: CGPoint, metal: Bool) {
            layer.bounds.size = metal ? CGSize(width: 55.2, height: 7.4) : CGSize(width: 66, height: 20)
            layer.anchorPoint = CGPoint(x: metal ? 3.6 / 55.2 : 7.0 / 66.0, y: 0.5)
            layer.position = position
            layer.contents = image
            layer.allowsEdgeAntialiasing = true
            board.addSublayer(layer)
        }
        if let image = strip.shadow {
            let layer = CALayer()
            place(layer, image: image, position: CGPoint(x: center.x + 0.65, y: center.y - 1.25), metal: false)
            shadow = layer
        } else { shadow = nil }
        place(body, image: strip.image, position: center, metal: shadow != nil)
        if strip.tiles.isEmpty {
            highlight = nil
        } else {
            let overlay = CALayer()
            overlay.frame = body.bounds
            overlay.contents = strip.image
            overlay.allowsEdgeAntialiasing = true
            body.addSublayer(overlay)
            highlight = overlay
        }
    }

    // Model layers always hold the exact final angle. Once CA removes the animation
    // the clock stays at that angle without a completion timer.
    func set(_ angle: Double) {
        body.removeAllAnimations()
        shadow?.removeAllAnimations()
        highlight?.removeAllAnimations()
        let transform = CATransform3DMakeRotation((90 - angle) * .pi / 180, 0, 0, 1)
        body.transform = transform
        shadow?.transform = transform
        if let highlight {
            let position = strip.position(angle)
            let slots = strip.pair(position)
            body.contentsRect = strip.tile(slots.even).rectValue
            highlight.contentsRect = strip.tile(slots.odd).rectValue
            highlight.opacity = Float(strip.mix(position))
        }
    }

    func animate(_ poses: [ClockScore.Pose], start: Double, now: Double, fps: Int) {
        guard let duration = poses.last?.time, duration > now - start, fps > 0 else { return }
        func track(_ path: String) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath: path)
            animation.beginTime = body.convertTime(start, from: nil)
            animation.duration = duration
            animation.preferredFrameRateRange = Energy.range(fps)
            return animation
        }
        let rotation = track("transform.rotation.z")
        rotation.keyTimes = poses.map { NSNumber(value: $0.time / duration) }
        rotation.values = poses.map { (90 - $0.degrees) * Double.pi / 180 }
        body.add(rotation, forKey: "turn")
        shadow?.add(rotation, forKey: "turn")
        guard let highlight else { return }

        // Interpolate the same 128 angular samples as js/metal.js. Animating only
        // the crop would quantize the light to 2.8125° steps, visible at 120 Hz.
        var even = TileTrack(), odd = TileTrack()
        var times: [NSNumber] = [], mixes: [NSNumber] = []
        times.reserveCapacity(poses.count * 2)
        mixes.reserveCapacity(poses.count * 2)
        func add(_ time: Double, _ position: Double, toward next: Double) {
            let t = NSNumber(value: time / duration)
            let pair = strip.pair((position + next) / 2)
            even.select(pair.even, at: t)
            odd.select(pair.odd, at: t)
            times.append(t)
            mixes.append(NSNumber(value: strip.mix(position)))
        }
        for (from, to) in zip(poses, poses.dropFirst()) {
            let a = strip.position(from.degrees), b = strip.position(to.degrees)
            let direction: Double = a < b ? 1 : -1
            var edge = a < b ? floor(a) + 1 : ceil(a) - 1
            var t = from.time, pos = a
            while direction * (b - edge) > 0 {
                add(t, pos, toward: edge)
                t = from.time + (to.time - from.time) * (edge - a) / (b - a)
                pos = edge
                edge += direction
            }
            add(t, pos, toward: b)
        }
        times.append(1)
        mixes.append(NSNumber(value: strip.mix(strip.position(poses.last!.degrees))))
        let opacity = track("opacity")
        opacity.keyTimes = times
        opacity.values = mixes
        highlight.add(opacity, forKey: "mix")
        for (layer, tiles) in [(body, even), (highlight, odd)] {
            let selection = track("contentsRect")
            selection.calculationMode = .discrete
            selection.keyTimes = tiles.times + [1]
            selection.values = tiles.slots.map(strip.tile)
            layer.add(selection, forKey: "reflection")
        }
    }

    private struct TileTrack {
        var slots: [Int] = []
        var times: [NSNumber] = []

        mutating func select(_ slot: Int, at time: NSNumber) {
            guard slot != slots.last else { return }
            slots.append(slot)
            times.append(time)
        }
    }
}

@MainActor
final class ClockView: NSView {
    private let backdrop = CAGradientLayer()
    private let board = CALayer()
    private var hands: [ClockHand] = []
    private var size = 0.86
    private var drift: TimeInterval?
    private(set) var themeID = ""
    private(set) var score: ClockScore?
    private(set) var running = false
    private(set) var fps = 0
    var handLayers: [CALayer] { hands.map { $0.body } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        backdrop.type = .radial
        backdrop.startPoint = CGPoint(x: 0.5, y: 0.57)
        backdrop.endPoint = CGPoint(x: 1.05, y: 1.2)
        layer?.addSublayer(backdrop)
        board.bounds = CGRect(x: 0, y: 0, width: 1080, height: 480)
        board.cornerRadius = 3
        board.shadowPath = CGPath(roundedRect: board.bounds, cornerWidth: 3, cornerHeight: 3, transform: nil)
        board.shadowRadius = 26
        board.shadowOffset = CGSize(width: 0, height: -20)
        layer?.addSublayer(board)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }

    var visible: Bool {
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutBoard()
        CATransaction.commit()
    }

    private func layoutBoard() {
        backdrop.frame = bounds
        let scale = min(bounds.width * size, bounds.height * 1.94) / 1080
        let x = drift.map { sin($0 / 175) * min(18, bounds.width * 0.012) } ?? 0
        let y = drift.map { cos($0 / 208) * min(14, bounds.height * 0.012) } ?? 0
        board.position = CGPoint(x: bounds.midX + x, y: bounds.midY - y)
        board.transform = CATransform3DMakeScale(scale, scale, 1)
    }

    private func install(_ theme: Catalog.Theme, from art: ClockArtwork) throws {
        let sprites = try [art.strip(theme, index: 0), art.strip(theme, index: 1)]
        board.contents = try art.image(theme.assets["plate"])
        board.shadowOpacity = theme.id == "oled" ? 0 : theme.bright ? 0.19 : 0.42
        backdrop.colors = [CGColor.clock(theme.halo), CGColor.clock(theme.bg)]
        board.sublayers = nil
        hands.removeAll(keepingCapacity: true)
        // Same digit-major, then row-major order as js/glyphs.js. AppKit's y axis points up.
        for cell in 0..<24 {
            let col = cell / 6 * 2 + cell % 2
            let center = CGPoint(x: 100 + col * 118 + col / 2 * 18, y: 360 - (cell % 6 / 2) * 120)
            let second = ClockHand(strip: sprites[1], center: center, board: board)
            hands.append(ClockHand(strip: sprites[0], center: center, board: board))
            hands.append(second)
            if sprites[0].tiles.isEmpty {
                let hub = CALayer()
                hub.bounds.size = CGSize(width: 6.4, height: 6.4)
                hub.cornerRadius = 3.2
                hub.position = center
                hub.backgroundColor = CGColor.clock(theme.hand)
                board.addSublayer(hub)
            }
        }
        themeID = theme.id
    }

    func freeze(at now: Double) {
        guard running, let score else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, hand) in hands.enumerated() { hand.set(score.hands[index].angle(at: now)) }
        running = false
        CATransaction.commit()
    }

    func show(_ next: ClockScore, appearance: Appearance, energy: Energy, artwork: ClockArtwork,
              active: Bool, date: Date, now: Double) throws {
        if !active, score != nil { freeze(at: now); return }
        let maximum = ClockDisplay(window?.screen).maximum
        let rate = energy.fps(appearance.fps, maximum: maximum)
        let changed = themeID != appearance.theme
        let restart = changed || next !== score || fps != rate || active != running
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if changed {
            guard let theme = artwork.catalog.themes.first(where: { $0.id == appearance.theme }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try install(theme, from: artwork)
        }
        let width = (Double(appearance.size) ?? 86) / 100
        let offset = appearance.drift && !energy.minimal ? floor(date.timeIntervalSince1970 / 10) * 10 : nil
        if width != size || drift != offset || changed {
            size = width
            drift = offset
            layoutBoard()
        }
        guard restart else { return }
        score = next
        running = active
        fps = rate
        setAccessibilityLabel("ClockClock 24，\(next.text.prefix(2)):\(next.text.suffix(2))，\(appearance.format) 小时制")
        for (index, hand) in hands.enumerated() {
            hand.set(next.hands[index].target)
            if active { hand.animate(next.tracks[index], start: next.start, now: now, fps: rate) }
        }
    }
}
