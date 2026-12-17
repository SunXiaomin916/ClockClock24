import Foundation
import JavaScriptCore
import QuartzCore

/// An entire transition is computed once, then shared by all visible displays.
/// Times and quintic coefficients come directly from js/motion.js, including braking
/// segments when a demo interrupts another score.
final class ClockScore: Decodable {
    struct Segment: Decodable {
        let at, ms: Double
        let c: [Double]

        func value(_ fraction: Double) -> Double {
            c.reversed().reduce(0) { $0 * fraction + $1 }
        }

        // These are interpolation knots, independent of the display's frame rate.
        // For a rest-to-rest quintic, max |d²θ/du²| = 10 |Δθ| / √3 (see motion.js).
        // Linear interpolation error ≤ max |d²θ/du²| / (8 n²). Bound it to 0.01°,
        // about 0.03 pixels at a 150-pixel hand tip, even on a slow, long phase.
        var subdivisions: Int {
            if c[1] == 0, c[2] == 0 {
                let curvature = abs(c[3]) / sqrt(3)
                return max(2, Int(ceil(sqrt(curvature / (8 * 0.01)))))
            }
            // Interrupted animations have a short brake with nonzero initial velocity.
            return max(16, Int(ceil(120 * ms / 1000)))
        }
    }

    struct Hand: Decodable {
        let target: Double
        let segments: [Segment]

        func angle(at time: Double) -> Double {
            for segment in segments where time * 1000 < segment.at + segment.ms {
                return segment.value(max(0, (time * 1000 - segment.at) / segment.ms))
            }
            return target
        }

        // The compositor interpolates the continuous rotation, including full turns.
        func keyframes(since origin: Double) -> [Pose] {
            var poses: [Pose] = []
            for segment in segments where segment.c.dropFirst().contains(where: { abs($0) > 1e-8 }) {
                let start = segment.at / 1000 - origin
                if poses.isEmpty { poses.append(Pose(time: 0, degrees: segment.c[0])) }
                if start > (poses.last?.time ?? 0) + 1e-7 {
                    poses.append(Pose(time: start, degrees: segment.c[0]))
                }
                let count = segment.subdivisions
                for i in 1...count {
                    let u = Double(i) / Double(count)
                    poses.append(Pose(time: start + u * segment.ms / 1000, degrees: segment.value(u)))
                }
            }
            return poses
        }
    }

    struct Pose {
        let time, degrees: Double
    }

    let start: Double
    let text, pattern: String
    let hands: [Hand]
    lazy var tracks = hands.map { $0.keyframes(since: start) }
}

@MainActor
final class ClockMotion {
    private let makeScore: JSValue
    private var generation = 0

    init() throws {
        guard let context = JSContext() else { throw CocoaError(.executableLoad) }
        for name in ["glyphs", "choreography", "motion"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "js", subdirectory: "Scripts") else {
                throw CocoaError(.fileNoSuchFile)
            }
            context.evaluateScript(try String(contentsOf: url, encoding: .utf8), withSourceURL: url)
            guard context.exception == nil else { throw CocoaError(.fileReadCorruptFile) }
        }
        guard let function = context.evaluateScript("""
            (() => {
                const engine = new ClockClockMotion.MotionEngine(ClockClockGlyphs.targetAngles('0000'));
                return (text, start, mode, generation, pattern) => {
                    const target = ClockClockGlyphs.targetAngles(text);
                    if (mode === 'snap') engine.snap(target);
                    else engine.animate(target, start * 1000, mode, generation, pattern);
                    const hands = engine.hands.map(({target, segments}) => ({target, segments}));
                    return JSON.stringify({start, text, pattern: mode === 'snap' ? mode : engine.pattern, hands});
                };
            })()
            """), !function.isUndefined else { throw CocoaError(.fileReadCorruptFile) }
        makeScore = function
    }

    func score(_ text: String, at start: Double, mode: String = "snap", pattern: String = "auto") throws -> ClockScore {
        let args: [Any] = [text, start, mode, generation, pattern]
        guard let json = makeScore.call(withArguments: args)?.toString() else { throw CocoaError(.fileReadCorruptFile) }
        let result = try JSONDecoder().decode(ClockScore.self, from: Data(json.utf8))
        guard result.hands.count == 48,
              result.hands.allSatisfy({ $0.segments.allSatisfy { $0.c.count == 6 && $0.ms > 0 } })
        else { throw CocoaError(.fileReadCorruptFile) }
        if mode != "snap" { generation += 1 }
        return result
    }
}
