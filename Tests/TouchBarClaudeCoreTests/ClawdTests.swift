import CoreGraphics
import Testing
@testable import TouchBarClaudeCore

private let bar = CGSize(width: 44, height: 30)
private let looks: [Look] = [.idle, .main, .subagents, .waiting]

private func union(_ parts: [(rect: CGRect, paint: Clawd.Paint)]) -> CGRect {
    parts.map(\.rect).reduce(CGRect.null) { $0.union($1) }
}

@Suite struct ClawdTests {
    @Test func cheeksOnlyWhenActive() {
        #expect(Clawd.pixels(active: false).filter { $0.paint == .cheek }.isEmpty)
        #expect(Clawd.pixels(active: true).filter { $0.paint == .cheek }.count == 2)
        #expect(Clawd.pixels(active: true).count == Clawd.pixels(active: false).count + 2)
        for pose in ClawdMotion.working.map(\.pose) {
            #expect(Clawd.parts(active: false, pose: pose, canvas: bar).filter { $0.paint == .cheek }.isEmpty)
            // Seen from the side one cheek shows, from the back none.
            let expected = pose.body == .back ? 0 : pose.body == .sideL || pose.body == .sideR ? 1 : 2
            #expect(Clawd.parts(active: true, pose: pose, canvas: bar).filter { $0.paint == .cheek }.count == expected)
        }
    }

    @Test func everythingStaysInsideTheViewBox() {
        for p in Clawd.pixels(active: true) { #expect(Clawd.viewBox.contains(p.rect)) }
        // Arms reach the left/right edges, legs the bottom, body the top row below y=120.
        #expect(union(Clawd.pixels(active: true)) == CGRect(x: 160, y: 120, width: 640, height: 400))
    }

    @Test func restPoseIsThePixelArtAtOnePointPerCell() {
        // 20 viewBox units are 1 pt; centred on the 44x30 pt bar item, feet on the bottom edge.
        for active in [false, true] {
            let expected = Clawd.pixels(active: active).map {
                CGRect(x: ($0.rect.minX - 160) / 20 + 6, y: ($0.rect.minY - 120) / 20 + 10,
                       width: $0.rect.width / 20, height: $0.rect.height / 20)
            }
            let drawn = Clawd.parts(active: active, pose: .rest, canvas: bar)
            #expect(Set(drawn.map { "\($0.rect)" }) == Set(expected.map { "\($0)" }))
            #expect(drawn.count == expected.count)
        }
        // The Control Strip image (32x22 pt) holds it exactly.
        #expect(union(Clawd.parts(active: true, pose: .rest, canvas: CGSize(width: 32, height: 22))) == CGRect(x: 0, y: 2, width: 32, height: 20))
    }

    @Test func everyPoseIsCrispAndInsideTheFixedItem() {
        let canvas = CGRect(origin: .zero, size: bar)
        for look in looks {
            for step in ClawdMotion.steps(for: look) {
                for p in Clawd.parts(active: true, pose: step.pose, canvas: bar) {
                    // Whole points: whole device pixels at 1x and 2x.
                    for v in [p.rect.minX, p.rect.minY, p.rect.width, p.rect.height] { #expect(v.rounded() == v) }
                    #expect(canvas.contains(p.rect))
                    #expect(p.rect.width > 0 && p.rect.height > 0)
                }
            }
        }
    }

    @Test func flipStaysWholeAndTurns() {
        // The flip's 90/180/270 frames are the balled-up body turned around its centre, still in whole points.
        let flat = Clawd.parts(active: true, pose: Pose(y: 8, body: .tuck, legs: .tucked), canvas: bar)
        let turned = Clawd.parts(active: true, pose: Pose(y: 8, body: .tuck, legs: .tucked, rot: 90), canvas: bar)
        #expect(flat.count == turned.count)
        #expect(union(flat).width == union(turned).height && union(flat).height == union(turned).width)
        #expect(turned[0].rect.width == flat[0].rect.height && turned[0].rect.midX == flat[0].rect.midX)
    }

    @Test func halfSizeStaysCrispAndInsideItsColumn() {
        // Half size: 0.5 pt per unit, so every edge is a whole device pixel on 2x; every drawing stays inside
        // the 22 pt canvas and starts at least half a point in from its left edge, so 22 pt columns never touch.
        var reach = CGRect.null
        for look in looks {
            for step in ClawdMotion.steps(for: look) {
                reach = reach.union(union(Clawd.parts(active: true, pose: step.pose, canvas: bar)))
            }
        }
        #expect(reach.minX >= 1 && reach.maxX <= 44 && reach.minY >= 0 && reach.maxY <= 30)
        #expect(Clawd.canvas.width / 2 <= BarLayout.columnWidth)
    }

    @Test func squashStretchAndAirborne() {
        func body(_ pose: Pose) -> CGRect { Clawd.parts(active: true, pose: pose, canvas: bar)[0].rect }
        func feet(_ pose: Pose) -> CGFloat { union(Clawd.parts(active: true, pose: pose, canvas: bar)).maxY }
        let normal = body(.rest), crouch = body(Pose(body: .crouch)), stretch = body(Pose(body: .stretch))
        #expect(crouch.width > normal.width && crouch.height < normal.height && crouch.minY > normal.minY)
        #expect(stretch.width < normal.width && stretch.height > normal.height)
        // Standing and crouching stay on the ground; a jump really leaves it.
        #expect(feet(.rest) == 30 && feet(Pose(body: .crouch, arms: .down)) == 30)
        #expect(feet(Pose(y: 8, legs: .tucked, arms: .up)) <= 22)
        // Eyes look by moving one point; a blink is a line.
        let eyes = { (p: Pose) in Clawd.parts(active: true, pose: p, canvas: bar).filter { $0.paint == .eye }.map(\.rect) }
        #expect(zip(eyes(.rest), eyes(Pose(eyes: .left))).allSatisfy { $0.0.minX - $0.1.minX == 1 })
        #expect(eyes(Pose(eyes: .closed)).allSatisfy { $0.height == 2 })
    }
}

@Suite struct ClawdMotionTests {
    @Test func idleAndReduceMotionAreCompletelyStill() {
        for t in stride(from: 0.0, through: 60, by: 0.05) {
            #expect(ClawdMotion.frame(look: .idle, elapsed: t, reduceMotion: false) == (Pose.rest, nil))
            for look in looks { #expect(ClawdMotion.frame(look: look, elapsed: t, reduceMotion: true) == (Pose.rest, nil)) }
        }
    }

    @Test func workingRoutineIsTheChatboxChoreography() {
        let steps = ClawdMotion.working
        // 77 steps, 14.91 s, shortest 0.06 s: the `ROUTINE` table in mod/agent-strip/hooks/register.tsx.
        #expect(steps.count == 77)
        #expect(abs(steps.reduce(0) { $0 + $1.seconds } - 14.91) < 1e-9)
        #expect(steps.map(\.seconds).min()! == 0.06)
        // Spot checks against the table: step number, start time, pose.
        func start(_ i: Int) -> Double { steps[..<i].reduce(0) { $0 + $1.seconds } }
        #expect(abs(start(13) - 3.10) < 1e-9 && steps[13].pose == Pose(x: 3, body: .crouch, armL: .high, armR: .down, eyes: .left))
        #expect(abs(start(26) - 5.05) < 1e-9 && steps[26].pose == Pose(x: 5, legs: .kickL, armL: .out, armR: .high))
        #expect(abs(start(37) - 6.67) < 1e-9 && steps[37].pose == Pose(x: 1, y: 6, body: .sideR, legs: .tucked, arms: .high))
        #expect(steps[38].pose == Pose(y: 8, body: .back, legs: .tucked, arms: .high))
        #expect(steps[40].pose == Pose(x: -2, y: 6, legs: .tucked, arms: .up, eyes: .happy))
        #expect(abs(start(53) - 8.89) < 1e-9 && steps[53].pose == Pose(x: -4, y: 1, arms: .high, eyes: .happy, heart: 2))
        #expect(steps[56].pose == Pose(x: -4, armR: .high, eyes: .wink))
        #expect(abs(start(66) - 11.35) < 1e-9 && steps[66].pose == Pose(y: 9, body: .tuck, legs: .tucked, rot: 180))
        #expect(abs(start(76) - 14.31) < 1e-9 && steps[76].pose == .rest)
        let poses = steps.map(\.pose)
        // Waving arms both ways, both kicks, a full turn, a flip, travel both ways.
        #expect(poses.contains { $0.armL == .high && $0.armR == .out } && poses.contains { $0.armL == .out && $0.armR == .high })
        #expect(poses.contains { $0.legs == .kickL } && poses.contains { $0.legs == .kickR })
        #expect(Set(poses.map(\.body)).isSuperset(of: [.sideR, .back, .sideL, .tuck, .crouch, .stretch]))
        #expect(Set(poses.map(\.rot)) == [0, 90, 180, 270])
        #expect(poses.map(\.x).min()! == -4 && poses.map(\.x).max()! == 5)
        // Every real jump (higher than the 1 pt bob of the heart) starts with a crouch and lands squashed.
        for (i, p) in poses.enumerated() where p.y > 1 {
            let before = poses[..<i].last { $0.y == 0 }, after = poses[(i + 1)...].first { $0.y == 0 }
            #expect(before?.body == .crouch && after?.body == .crouch)
        }
        // Starts and ends standing in the middle.
        #expect(poses.first == .rest && poses.last == .rest)
        // Sub-agents move the same way; only the colour and the phase differ.
        for t in stride(from: 0.0, to: 20, by: 0.05) {
            #expect(ClawdMotion.frame(look: .subagents, elapsed: t, reduceMotion: false) == ClawdMotion.frame(look: .main, elapsed: t, reduceMotion: false))
        }
    }

    @Test func phaseFollowsSinceAndSlot() {
        // Same as the strip's phaseOf: (now - since) + slot * 2.7 s.
        #expect(ClawdMotion.elapsed(now: 110, since: 100, slot: 0) == 10)
        #expect(abs(ClawdMotion.elapsed(now: 110, since: 100, slot: 3) - 18.1) < 1e-9)
        // Two agents that started together are never in the same step for long.
        var same = 0, total = 0
        for t in stride(from: 0.0, to: 30, by: 0.01) {
            let a = ClawdMotion.frame(look: .main, elapsed: ClawdMotion.elapsed(now: t, since: 0, slot: 0), reduceMotion: false).pose
            let b = ClawdMotion.frame(look: .main, elapsed: ClawdMotion.elapsed(now: t, since: 0, slot: 1), reduceMotion: false).pose
            same += a == b ? 1 : 0
            total += 1
        }
        #expect(Double(same) / Double(total) < 0.25)
    }

    @Test func waitingIsMoreUrgentThanWork() {
        let waiting = ClawdMotion.waiting, working = ClawdMotion.working
        let rate = { (s: [ClawdMotion.Step]) in Double(s.count) / s.reduce(0) { $0 + $1.seconds } }
        // Faster, never pauses, stays in place with a claw raised, eyes always open.
        #expect(rate(waiting) > rate(working) * 1.5)
        #expect(waiting.map(\.seconds).max()! < working.map(\.seconds).max()!)
        #expect(waiting.allSatisfy { $0.pose.x == 0 && $0.pose.eyes == .open && ($0.pose.armL == .up || $0.pose.armR == .up) })
        #expect(waiting.reduce(0) { $0 + $1.seconds } < 2)
    }

    @Test func nextChangeIsInTheFutureAndNothingChangesBeforeIt() {
        for look in [Look.main, .subagents, .waiting] {
            let steps = ClawdMotion.steps(for: look)
            // Neighbouring steps differ, except across the working loop's seam (rest, rest), which `frame` skips.
            for i in steps.indices.dropLast() { #expect(steps[i].pose != steps[i + 1].pose) }
            #expect(steps.allSatisfy { $0.seconds >= ClawdMotion.minimumStep - 1e-9 })
            var t = 0.0
            while t < 40 {
                let f = ClawdMotion.frame(look: look, elapsed: t, reduceMotion: false)
                let next = try! #require(f.next)
                #expect(next > t)
                for probe in stride(from: t, to: next, by: 0.01) {
                    #expect(ClawdMotion.frame(look: look, elapsed: probe, reduceMotion: false).pose == f.pose)
                }
                #expect(ClawdMotion.frame(look: look, elapsed: next + 1e-6, reduceMotion: false).pose != f.pose)
                t = next + 1e-6
            }
        }
    }
}
