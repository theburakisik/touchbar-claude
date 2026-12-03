import CoreGraphics

/// Clawd, the pixel crab: a fan pixel-art rendering drawn in code, as rectangles in a 640x440 box
/// (SVG units, y down, origin at 160,80).
public enum Clawd {
    public enum Paint: Sendable { case body, eye, highlight, cheek }

    public static let viewBox = CGRect(x: 160, y: 80, width: 640, height: 440)

    /// The rest pose, back to front. Cheeks only when active; idle Clawd is drawn grey by the caller.
    /// Every edge is a multiple of 20 units: that is one point in `parts`.
    public static func pixels(active: Bool) -> [(rect: CGRect, paint: Paint)] {
        var list: [(CGRect, Paint)] = [
            (CGRect(x: 240, y: 120, width: 480, height: 320), .body),
            (CGRect(x: 160, y: 280, width: 80, height: 80), .body),
            (CGRect(x: 720, y: 280, width: 80, height: 80), .body),
        ]
        list += [280, 360, 560, 640].map { (CGRect(x: $0, y: 440, width: 40, height: 80), .body) }
        list += [(CGRect(x: 300, y: 200, width: 80, height: 120), .eye), (CGRect(x: 580, y: 200, width: 80, height: 120), .eye)]
        list += [(CGRect(x: 340, y: 200, width: 40, height: 40), .highlight), (CGRect(x: 620, y: 200, width: 40, height: 40), .highlight)]
        if active { list += [(CGRect(x: 240, y: 320, width: 80, height: 40), .cheek), (CGRect(x: 640, y: 320, width: 80, height: 40), .cheek)] }
        return list
    }

    /// The Touch Bar item's canvas: every pose of every routine stays inside it (see the tests).
    public static let canvas = CGSize(width: 44, height: 30)

    /// Clawd in `pose` inside a canvas of `size` points (y down), in whole points, so every edge is a whole
    /// device pixel at 1x and 2x, and still at half size on 2x. 20 viewBox units are 1 pt: the rest pose is
    /// `pixels`, 32x20 pt, centred with its feet on the bottom edge. The space around it is room to
    /// jump and travel. Same geometry as `parts` in the chatbox strip (mod/agent-strip/hooks/register.tsx); invisible
    /// parts are left out, so the body is always first.
    public static func parts(active: Bool, pose p: Pose, canvas size: CGSize) -> [(rect: CGRect, paint: Paint)] {
        let cx = (size.width / 2).rounded(.down) + CGFloat(p.x)
        let body = p.body
        let (half, height): (CGFloat, CGFloat) = switch body {
        case .normal, .back: (12, 16)
        case .crouch: (13, 14)
        case .stretch: (11, 18)
        case .tuck: (11, 12)
        case .sideL, .sideR: (8, 16)
        }
        // Standing, the body ends 4 pt above the ground; a crouch bends the legs to 2 pt.
        let bottom = size.height - 4 - CGFloat(p.y) + (body == .crouch ? 2 : 0)
        let top = bottom - height
        var list: [(CGRect, Paint)] = [(CGRect(x: cx - half, y: top, width: 2 * half, height: height), .body)]

        // Balled up the claws hug the body; seen from the side the far claw is hidden.
        let armY = top + (body == .crouch ? 7 : 8)
        if body != .tuck && body != .sideR { list.append((CGRect(x: cx - half - 4, y: armY + p.armL.lift, width: 4, height: 4), .body)) }
        if body != .tuck && body != .sideL { list.append((CGRect(x: cx + half, y: armY + p.armR.lift, width: 4, height: 4), .body)) }

        let side = body == .sideL || body == .sideR
        for (i, at) in (side ? [-6, -4, 2, 4] as [CGFloat] : [-10, -6, 4, 8]).enumerated() {
            if p.legs == .kickL && i == 0 {
                list.append((CGRect(x: cx - 16, y: bottom, width: 7, height: 2), .body))
            } else if p.legs == .kickR && i == 3 {
                list.append((CGRect(x: cx + 9, y: bottom, width: 7, height: 2), .body))
            } else {
                let long: CGFloat = p.legs == .tucked ? 1 : p.legs == .dangle ? 5 : body == .crouch ? 2 : 4
                let lifted = (p.legs == .stepA && i % 2 == 0) || (p.legs == .stepB && i % 2 == 1)
                list.append((CGRect(x: cx + at, y: bottom, width: 2, height: lifted ? 2 : long), .body))
            }
        }

        let eyeTop = top + (body == .crouch || body == .tuck ? 3 : 4)
        let look: CGFloat = p.eyes == .left ? -1 : p.eyes == .right ? 1 : 0
        let seen: [(Int, CGFloat)] = switch body {
        case .sideR: [(1, 2)]
        case .sideL: [(0, -6)]
        case .back: []
        default: [(0, -9), (1, 5)]
        }
        var arches: [(CGRect, Paint)] = [], shines: [(CGRect, Paint)] = []
        for (i, o) in seen {
            let eyes: Pose.Eyes = p.eyes == .wink ? (i == 0 ? .happy : .open) : p.eyes
            switch eyes {
            case .closed:
                list.append((CGRect(x: cx + o, y: eyeTop + 2, width: 4, height: 2), .eye))
            case .happy:
                list.append((CGRect(x: cx + o, y: eyeTop + 1, width: 4, height: 2), .eye))
                arches.append((CGRect(x: cx + o - 1, y: eyeTop + 3, width: 2, height: 2), .eye))
                arches.append((CGRect(x: cx + o + 3, y: eyeTop + 3, width: 2, height: 2), .eye))
            default:
                list.append((CGRect(x: cx + o + look, y: eyeTop, width: 4, height: 6), .eye))
                shines.append((CGRect(x: cx + o + look + 2, y: eyeTop, width: 2, height: 2), .highlight))
            }
        }
        list += arches + shines
        // Cheeks under the eyes; a smile lifts them one point.
        if active {
            let cheekY = eyeTop + (p.eyes == .happy ? 5 : 6)
            if body != .back && body != .sideR { list.append((CGRect(x: cx - half, y: cheekY, width: 4, height: 2), .cheek)) }
            if body != .back && body != .sideL { list.append((CGRect(x: cx + half - 4, y: cheekY, width: 4, height: 2), .cheek)) }
        }
        if p.heart > 0 {
            let heart: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(0, 0, 2, 1), (3, 0, 2, 1), (0, 1, 5, 1), (1, 2, 3, 1), (2, 3, 1, 1)]
            for (x, y, w, h) in heart {
                list.append((CGRect(x: cx + 9 + x, y: top - 3 - 2 * CGFloat(p.heart) + y, width: w, height: h), .body))
            }
        }

        // A flip: every part turns clockwise around the body's centre.
        guard p.rot != 0 else { return list }
        let cy = top + height / 2
        return list.map { r, paint in
            let (x, y, w, h) = (r.minX, r.minY, r.width, r.height)
            let turned: CGRect = switch p.rot {
            case 90: CGRect(x: cx - (y + h - cy), y: cy + (x - cx), width: h, height: w)
            case 180: CGRect(x: 2 * cx - x - w, y: 2 * cy - y - h, width: w, height: h)
            default: CGRect(x: cx + (y - cy), y: cy - (x + w - cx), width: h, height: w)
            }
            return (turned, paint)
        }
    }
}

/// One drawing of Clawd; `Pose()` is the rest pose. Mirrors the `Pose` type of the chatbox strip.
public struct Pose: Hashable, Sendable {
    /// Squash before a jump and on landing, stretch on take-off and while falling, `tuck` balled up for a
    /// flip, `sideL`/`sideR`/`back` the turns of a spin.
    public enum Body: Hashable, Sendable { case normal, crouch, stretch, tuck, sideL, sideR, back }
    /// `stepA`/`stepB` lift the first/second leg of each pair; `tucked` pulls them in mid-air, `dangle` lets
    /// them hang, `kickL`/`kickR` throw the outer leg sideways.
    public enum Legs: Hashable, Sendable { case down, stepA, stepB, tucked, dangle, kickL, kickR }
    /// How far a claw sits from its resting height: `down` droops, `out` half raised, `up`, `high` overhead.
    public enum Arm: Hashable, Sendable {
        case rest, down, out, up, high
        var lift: CGFloat {
            switch self {
            case .rest: 0
            case .down: 2
            case .out: -2
            case .up: -4
            case .high: -7
            }
        }
    }
    /// `happy` is ^^, `wink` is a happy left eye with the right one open.
    public enum Eyes: Hashable, Sendable { case open, closed, left, right, happy, wink }

    /// Points to the right of centre.
    public var x: Int
    /// Points the body is lifted off its standing height.
    public var y: Int
    public var body: Body
    public var legs: Legs
    public var armL: Arm
    public var armR: Arm
    public var eyes: Eyes
    /// Clockwise turn in degrees: 0, 90, 180 or 270.
    public var rot: Int
    /// 0 none, 1-3 a heart rising above the right claw.
    public var heart: Int

    public init(x: Int = 0, y: Int = 0, body: Body = .normal, legs: Legs = .down, armL: Arm = .rest, armR: Arm = .rest,
                eyes: Eyes = .open, rot: Int = 0, heart: Int = 0) {
        self.x = x
        self.y = y
        self.body = body
        self.legs = legs
        self.armL = armL
        self.armR = armR
        self.eyes = eyes
        self.rot = rot
        self.heart = heart
    }

    /// Both claws the same way.
    public init(x: Int = 0, y: Int = 0, body: Body = .normal, legs: Legs = .down, arms: Arm, eyes: Eyes = .open,
                rot: Int = 0, heart: Int = 0) {
        self.init(x: x, y: y, body: body, legs: legs, armL: arms, armR: arms, eyes: eyes, rot: rot, heart: heart)
    }

    public static let rest = Pose()
}
