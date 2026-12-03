import Foundation

/// Which pose Clawd shows at a moment, and when it next changes. Pure, so the app only wakes up
/// when the picture really changes and does nothing at all when it never will.
///
/// - idle: the rest pose, completely still (no timer).
/// - working (main agent and every sub-agent): the chatbox strip's routine, about 15 s, 77 steps: wake up and
///   look around, jump right, dance with claws in the air, can-can kicks, a big spinning jump left, waving
///   both claws, a happy moment with a rising heart and a wink, a walk back, a flip, ta-da, a rest.
///   Same table as `ROUTINE` in mod/agent-strip/hooks/register.tsx.
/// - waiting: non-stop quick hops in place with both claws up, then frantic waving; faster than any
///   working move and never still, so a permission prompt is never mistaken for work.
/// - Reduce Motion: the rest pose in every state; the colour still tells the state.
public enum ClawdMotion {
    public struct Step: Equatable, Sendable {
        public var pose: Pose
        public var seconds: Double
        public init(_ pose: Pose, _ seconds: Double) {
            self.pose = pose
            self.seconds = seconds
        }
    }

    /// Shortest step of any routine.
    public static let minimumStep = 0.06

    /// Like JavaScript's Math.round for the small values used here.
    static func lerp(_ x0: Int, _ x1: Int, _ f: Double) -> Int { x0 + Int((Double(x1 - x0) * f + 0.5).rounded(.down)) }

    /// Crouch, stretched take-off, tucked in the air, stretched fall, squashed landing.
    static func jump(_ x0: Int, _ x1: Int, _ h: Int) -> [Step] {
        func x(_ f: Double) -> Int { lerp(x0, x1, f) }
        return [
            Step(Pose(x: x0, body: .crouch, arms: .down), 0.16),
            Step(Pose(x: x(0.2), y: 2, body: .stretch, legs: .dangle, arms: .up), 0.08),
            Step(Pose(x: x(0.45), y: h - 2, legs: .tucked, arms: .out), 0.08),
            Step(Pose(x: x(0.65), y: h, legs: .tucked, arms: .up), 0.16),
            Step(Pose(x: x(0.85), y: h - 3, body: .stretch, legs: .dangle, arms: .out), 0.08),
            Step(Pose(x: x1, body: .crouch, arms: .down), 0.12),
        ]
    }

    /// A jump that turns once in the air: front, side, back, other side, front.
    static func spinJump(_ x0: Int, _ x1: Int, _ h: Int) -> [Step] {
        func x(_ f: Double) -> Int { lerp(x0, x1, f) }
        return [
            Step(Pose(x: x0, body: .crouch, arms: .down), 0.18),
            Step(Pose(x: x(0.15), y: 3, body: .stretch, legs: .dangle, arms: .high), 0.08),
            Step(Pose(x: x(0.35), y: h - 2, body: .sideR, legs: .tucked, arms: .high), 0.08),
            Step(Pose(x: x(0.5), y: h, body: .back, legs: .tucked, arms: .high), 0.1),
            Step(Pose(x: x(0.65), y: h, body: .sideL, legs: .tucked, arms: .high), 0.08),
            Step(Pose(x: x(0.8), y: h - 2, legs: .tucked, arms: .up, eyes: .happy), 0.1),
            Step(Pose(x: x(0.92), y: h - 5, body: .stretch, legs: .dangle, arms: .out), 0.08),
            Step(Pose(x: x1, body: .crouch, arms: .down), 0.14),
        ]
    }

    /// Balls up and turns a full circle in the air.
    static func flip(_ x: Int) -> [Step] {
        [
            Step(Pose(x: x, body: .crouch, arms: .down), 0.2),
            Step(Pose(x: x, y: 3, body: .stretch, legs: .dangle, arms: .high), 0.08),
            Step(Pose(x: x, y: 6, body: .tuck, legs: .tucked), 0.06),
            Step(Pose(x: x, y: 8, body: .tuck, legs: .tucked, rot: 90), 0.07),
            Step(Pose(x: x, y: 9, body: .tuck, legs: .tucked, rot: 180), 0.08),
            Step(Pose(x: x, y: 8, body: .tuck, legs: .tucked, rot: 270), 0.07),
            Step(Pose(x: x, y: 6, body: .tuck, legs: .tucked), 0.06),
            Step(Pose(x: x, y: 3, body: .stretch, legs: .dangle, arms: .out), 0.07),
            Step(Pose(x: x, body: .crouch, arms: .down), 0.16),
        ]
    }

    /// Side to side: a crouch on every beat, one claw in the air, eyes the way it goes.
    static func dance(_ x: Int, _ beats: Int) -> [Step] {
        (0..<beats).flatMap { i -> [Step] in
            let left = i % 2 == 0
            let eyes: Pose.Eyes = left ? .left : .right
            let at = x + (left ? -1 : 1)
            return [
                Step(Pose(x: at, body: .crouch, armL: left ? .high : .down, armR: left ? .down : .high, eyes: eyes), 0.14),
                Step(Pose(x: at, legs: left ? .stepA : .stepB, armL: left ? .high : .out, armR: left ? .out : .high, eyes: eyes), 0.16),
            ]
        }
    }

    /// Can-can: one leg flies out, the body leans the other way, the opposite claw up.
    static func kicks(_ x: Int, _ hold: Double) -> [Step] {
        [
            Step(Pose(x: x + 1, legs: .kickL, armL: .out, armR: .high), hold),
            Step(Pose(x: x, body: .crouch, arms: .down), 0.1),
            Step(Pose(x: x - 1, legs: .kickR, armL: .high, armR: .out), hold),
            Step(Pose(x: x, body: .crouch, arms: .down), 0.1),
        ]
    }

    static func wave(_ x: Int, _ times: Int) -> [Step] {
        (0..<times).flatMap { _ in
            [Step(Pose(x: x, armL: .high, armR: .out), 0.13), Step(Pose(x: x, armL: .out, armR: .high), 0.13)]
        }
    }

    /// About 15 s; starts and ends standing in the middle, so the loop has no visible seam.
    public static let working: [Step] = {
        var s: [Step] = [
            Step(Pose(), 0.7),
            Step(Pose(eyes: .closed), 0.12),
            Step(Pose(), 0.35),
            Step(Pose(eyes: .left), 0.4),
            Step(Pose(eyes: .right), 0.4),
            Step(Pose(), 0.2),
        ]
        s += jump(0, 4, 6)
        s.append(Step(Pose(x: 4), 0.25))
        s += dance(4, 6)
        s.append(Step(Pose(x: 4, arms: .out), 0.15))
        s += kicks(4, 0.22) + kicks(4, 0.16)
        s.append(Step(Pose(x: 4), 0.2))
        s += spinJump(4, -4, 8)
        s.append(Step(Pose(x: -4, arms: .high, eyes: .happy), 0.35))
        s += wave(-4, 4)
        s += [
            Step(Pose(x: -4, arms: .high, eyes: .happy, heart: 1), 0.25),
            Step(Pose(x: -4, y: 1, arms: .high, eyes: .happy, heart: 2), 0.2),
            Step(Pose(x: -4, arms: .up, eyes: .happy, heart: 3), 0.25),
            Step(Pose(x: -4, arms: .up, eyes: .happy), 0.3),
            Step(Pose(x: -4, armR: .high, eyes: .wink), 0.35),
            Step(Pose(x: -4), 0.25),
            Step(Pose(x: -3, legs: .stepA), 0.14),
            Step(Pose(x: -2), 0.12),
            Step(Pose(x: -1, legs: .stepB), 0.14),
            Step(Pose(x: 0), 0.3),
        ]
        s += flip(0)
        s += [
            Step(Pose(arms: .high, eyes: .happy), 0.5),
            Step(Pose(), 0.8),
            Step(Pose(eyes: .closed), 0.12),
            Step(Pose(), 0.6),
            Step(Pose(eyes: .right), 0.5),
            Step(Pose(), 0.6),
        ]
        return s
    }()

    /// Seconds between the phases of neighbouring colour slots, as in the chatbox strip.
    public static let slotOffset = 2.7

    /// 1.4 s, never still: two quick hops with claws up, then waving both claws in turn.
    public static let waiting: [Step] = {
        let hop = [
            Step(Pose(body: .crouch, arms: .up), 0.1),
            Step(Pose(y: 3, body: .stretch, legs: .dangle, arms: .up), 0.1),
            Step(Pose(y: 5, legs: .tucked, arms: .up), 0.1),
            Step(Pose(y: 2, body: .stretch, legs: .dangle, arms: .up), 0.1),
        ]
        return hop + hop + [
            Step(Pose(armL: .up), 0.15), Step(Pose(armR: .up), 0.15),
            Step(Pose(armL: .up), 0.15), Step(Pose(armR: .up), 0.15),
        ]
    }()

    public static func steps(for look: Look) -> [Step] {
        switch look {
        case .idle: [Step(.rest, .infinity)]
        case .main, .subagents: working
        case .waiting: waiting
        }
    }

    /// Where a Clawd is in its routine: `since` is when it started (seconds), `slot` its colour slot (0 for
    /// the main agent), so Clawds that started together never move in step.
    public static func elapsed(now: Double, since: Double, slot: Int) -> Double {
        now - since + Double(slot) * slotOffset
    }

    /// `elapsed`: seconds into this look. `next`: the elapsed time at which the picture next really changes
    /// (steps with the same pose, also across the loop seam, are skipped); nil when it never will (idle,
    /// Reduce Motion), so no timer is needed.
    public static func frame(look: Look, elapsed t: Double, reduceMotion: Bool) -> (pose: Pose, next: Double?) {
        guard !reduceMotion, look != .idle else { return (.rest, nil) }
        let t = max(0, t)
        let steps = steps(for: look)
        let period = steps.reduce(0) { $0 + $1.seconds }
        var edge = (t / period).rounded(.down) * period
        var index: Int?
        for (i, step) in steps.enumerated() {
            edge += step.seconds
            if t < edge { index = i; break }
        }
        // Rounding can leave t just past the last edge: then it is the next cycle's first step.
        if index == nil { index = 0; edge += steps[0].seconds }
        let pose = steps[index!].pose
        for k in 1..<steps.count {
            let step = steps[(index! + k) % steps.count]
            if step.pose != pose { break }
            edge += step.seconds
        }
        return (pose, edge)
    }
}
