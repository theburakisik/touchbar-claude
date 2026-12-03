import CoreGraphics
import Foundation
import Testing
@testable import TouchBarClaudeCore

private func alive(_ pid: Int32) -> Bool { true }

private func event(_ name: String, agent: String? = nil, background: Int? = nil, type: String? = nil) -> HookEvent {
    HookEvent(name: name, sessionID: "s", notificationType: type, agentID: agent, backgroundSubagents: background)
}

/// Plays events at t = 1, 2, 3, ... and returns every state.
private func play(_ events: [HookEvent], from start: SessionState? = nil) -> [SessionState] {
    var state = start
    var out: [SessionState] = []
    for (i, e) in events.enumerated() {
        switch transition(from: state, on: e, now: Double(i + 1), pid: 1) {
        case .set(let s): state = s
        case .remove: state = nil
        case .none: break
        }
        if let state { out.append(state) }
    }
    return out
}

@Suite struct ColourTests {
    @Test func paletteMatchesTheChatboxStrip() {
        #expect(ClawdPalette.fixed.map(\.body) == [0x8E7CF0, 0x26A69A, 0xD65DB1, 0x5DB04A, 0x3F8FE8, 0xA35BD9, 0x22A0C0, 0x8A9E2E])
        #expect(ClawdPalette.colour(slot: 0) == (0x8E7CF0, 0xC4BAF7))
        // Slot 8 and up: the strip's `colour` (values computed by running its formula in node).
        let generated: [Int: (UInt32, UInt32)] = [8: (0x419BC8, 0xA0CDE3), 9: (0xC84174, 0xE3A0B9), 10: (0x4CC841, 0xA6E3A0),
                                                  11: (0x5D41C8, 0xAEA0E3), 12: (0x58C841, 0xABE3A0), 15: (0x95C841, 0xCAE3A0)]
        for (slot, c) in generated { #expect(ClawdPalette.colour(slot: slot) == c) }
        // Never the main agent's coral, the permission yellow or the idle grey.
        let reserved: Set<UInt32> = [ClawdPalette.coral, ClawdPalette.yellow, ClawdPalette.grey]
        for slot in 0..<40 { #expect(!reserved.contains(ClawdPalette.colour(slot: slot).body)) }
    }

    @Test func assignFollowsTheStripRule() {
        var p = AgentPaint().assigning(["a"], now: 1)
        p = p.assigning(["a", "b"], now: 2)
        p = p.assigning(["a", "b", "c"], now: 3)
        #expect(p.slots.mapValues(\.slot) == ["a": 0, "b": 1, "c": 2] && p.next == 3)
        // b ends: a and c keep their colours; the next new agent does not take b's colour straight away.
        p = p.assigning(["a", "c"], now: 4)
        #expect(p.slots.mapValues(\.slot) == ["a": 0, "c": 2])
        p = p.assigning(["a", "c", "d"], now: 5)
        #expect(p.slots["d"]?.slot == 3 && p.slots["a"]?.since == 1)
        // The counter wraps and skips colours in use.
        p = p.assigning(["a", "c", "d", "e", "f", "g", "h", "i"], now: 6)
        #expect(p.slots.mapValues(\.slot) == ["a": 0, "c": 2, "d": 3, "e": 4, "f": 5, "g": 6, "h": 7, "i": 1])
        // All eight taken: generated slots 8, 9, ...
        p = p.assigning(["a", "c", "d", "e", "f", "g", "h", "i", "j", "k"], now: 7)
        #expect(p.slots["j"]?.slot == 8 && p.slots["k"]?.slot == 9)
        // Assigning again changes nothing.
        #expect(p.assigning(Array(p.slots.keys), now: 99) == p)
    }

    @Test func hookKeepsColoursThroughEveryEvent() {
        let states = play([
            event("UserPromptSubmit"),
            event("SubagentStart", agent: "x"),
            event("SubagentStart", agent: "y"),
            event("PreToolUse", agent: "x"),
            event("PermissionRequest", agent: "y"),
            event("PostToolUse", agent: "y"),
            event("SubagentStop", agent: "x"),
            event("SubagentStart", agent: "z"),
            event("Stop", background: 0),
        ])
        #expect(states.map { $0.paint?.slots["x"]?.slot } == [nil, 0, 0, 0, 0, 0, nil, nil, nil])
        #expect(states.map { $0.paint?.slots["y"]?.slot } == [nil, nil, 1, 1, 1, 1, 1, 1, nil])
        #expect(states[7].paint?.slots["z"] == AgentSlot(slot: 2, since: 8))
        #expect(states[2].paint?.slots["y"]?.since == 3)
        // Before any sub-agent nothing is written; after the last one the counter stays.
        #expect(states[0].paint == nil && states[8].paint == AgentPaint(slots: [:], next: 3))
    }

    @Test func oldStateFilesGetColoursByLastHeard() {
        let old = SessionState(session: "s", phase: .idle, updated: 9, agents: ["late": 9, "early": 3])
        let p = paint(of: old)
        #expect(p.slots["early"] == AgentSlot(slot: 0, since: 3) && p.slots["late"] == AgentSlot(slot: 1, since: 9))
        // Agents the hook already coloured keep their slot.
        var mixed = old
        mixed.paint = AgentPaint(slots: ["late": AgentSlot(slot: 4, since: 2)], next: 5)
        #expect(paint(of: mixed).slots == ["late": AgentSlot(slot: 4, since: 2), "early": AgentSlot(slot: 5, since: 3)])
    }
}

@Suite struct CrewModelTests {
    @Test func mainAndEverySubAgentOfTheActiveSession() {
        let paintAB = AgentPaint(slots: ["a": AgentSlot(slot: 3, since: 20), "b": AgentSlot(slot: 4, since: 10)], next: 5)
        let active = SessionState(session: "s", phase: .running, updated: 50, pid: 1, agents: ["a": 50, "b": 40],
                                  prompted: 30, paint: paintAB)
        let other = SessionState(session: "o", phase: .running, updated: 50, pid: 2, agents: ["q": 50], prompted: 10)
        let c = crew([active, other], now: 60, isAlive: alive)
        #expect(c.session == "s" && c.main == .working)
        // Only the active session's agents, in start order, with their own slots.
        #expect(c.agents == [CrewMember(id: "b", activity: .working, slot: 4, since: 10),
                             CrewMember(id: "a", activity: .working, slot: 3, since: 20)])
        // Main idle while sub-agents work: grey main, dancing sub-agents.
        var mainIdle = active
        mainIdle.phase = .idle
        #expect(crew([mainIdle], now: 60, isAlive: alive).main == .idle)
        #expect(crew([mainIdle], now: 60, isAlive: alive).agents.count == 2)
        #expect(crew([], now: 60, isAlive: alive) == Crew(main: .idle))
    }

    @Test func waitingIsYellowOnWhoeverWaits() {
        let sub = SessionState(session: "s", phase: .running, updated: 50, agents: ["a": 50, "b": 50], waitingAgent: "b", prompted: 30)
        let c = crew([sub], now: 60, isAlive: alive)
        #expect(c.main == .working)
        #expect(c.agents.first { $0.id == "b" }?.activity == .waiting && c.agents.first { $0.id == "a" }?.activity == .working)
        var main = sub
        main.phase = .waiting
        main.waitingAgent = nil
        #expect(crew([main], now: 60, isAlive: alive).main == .waiting)
        // Another session waiting: the main Clawd turns yellow, as before.
        let other = SessionState(session: "o", phase: .waiting, updated: 55, prompted: 1)
        var calm = sub
        calm.waitingAgent = nil
        #expect(crew([calm, other], now: 60, isAlive: alive).main == .waiting)
        // A sub-agent of another session waiting also counts.
        let otherSub = SessionState(session: "o", phase: .idle, updated: 55, agents: ["z": 55], waitingAgent: "z", prompted: 1)
        #expect(crew([calm, otherSub], now: 60, isAlive: alive).main == .waiting)
    }

    @Test func finishedAndStaleAgentsDisappear() {
        // SubagentStop removes it at once.
        let states = play([event("UserPromptSubmit"), event("SubagentStart", agent: "x"), event("SubagentStart", agent: "y"),
                           event("SubagentStop", agent: "x")])
        #expect(crew([states[2]], now: 3, isAlive: alive).agents.map(\.id) == ["x", "y"])
        #expect(crew([states[3]], now: 4, isAlive: alive).agents.map(\.id) == ["y"])
        // Missed SubagentStop: gone after 10 silent minutes, or at Stop with fewer background agents, or idle_prompt.
        #expect(crew([states[3]], now: 4 + 10 * 60 - 1, isAlive: alive).agents.count == 1)
        #expect(crew([states[3]], now: 4 + 10 * 60 + 1, isAlive: alive).agents.isEmpty)
        let stopped = play([event("Stop", background: 0)], from: states[3])
        #expect(crew(stopped, now: 6, isAlive: alive).agents.isEmpty)
        let idle = play([event("Notification", type: "idle_prompt")], from: states[3])
        #expect(crew(idle, now: 6, isAlive: alive).agents.isEmpty)
        // Process gone: the whole session goes.
        var dead = states[3]
        dead.pid = 7
        #expect(crew([dead], now: 5, isAlive: { $0 != 7 }) == Crew(main: .idle))
        // Main stuck busy for 30 min (Esc interrupt fires no hook): still grey, and a waiting dialog no longer counts.
        var stuck = states[3]
        stuck.phase = .waiting
        stuck.updated = 0
        stuck.agents = nil
        #expect(crew([stuck], now: 31 * 60, isAlive: alive).main == .idle)
    }
}

@Suite struct CrewLayoutTests {
    @Test func everyStepFillsTheSameWidth() {
        for step in BarLayout.steps {
            #expect(step.clawdWidth + step.stripWidth == BarLayout.total)
            let blocks = BarLayout.blocks(step.strip)
            #expect(blocks.widths.reduce(0, +) + blocks.gap * CGFloat(blocks.widths.count - 1) == step.stripWidth)
            #expect(step.clawdWidth >= BarLayout.mainWidth + CGFloat(step.columns) * BarLayout.columnWidth)
        }
        // Before sub-agents the bar is exactly what it was: Clawd 44, strip 450.
        #expect(BarLayout.steps[0].clawdWidth == 44 && BarLayout.steps[0].stripWidth == 450)
        // Narrowest strip stays wide enough for its values (checked on the bar with worst-case text).
        #expect(BarLayout.steps.map(\.stripWidth).min()! >= 316)
        #expect(BarLayout.steps.map(\.cells) == [0, 4, 8, 12])
        #expect([0, 1, 4, 5, 8, 9, 12, 13, 40].map(BarLayout.step(for:)) == [0, 1, 1, 2, 2, 3, 3, 3, 3])
    }

    @Test func layoutGrowsAtOnceAndShrinksLate() {
        var hold = LayoutHold(shrinkAfter: 8)
        #expect(hold.update(agents: 0, now: 0).columns == 0)
        #expect(hold.update(agents: 5, now: 1).columns == 4)
        #expect(hold.update(agents: 2, now: 2).columns == 4)
        #expect(hold.update(agents: 5, now: 5).columns == 4)  // back up before the delay: no change at all
        #expect(hold.update(agents: 1, now: 6).columns == 4)
        #expect(hold.update(agents: 1, now: 13).columns == 4)
        #expect(hold.update(agents: 1, now: 14).columns == 2)
        #expect(hold.update(agents: 13, now: 15).columns == 6)
        #expect(hold.update(agents: 0, now: 16).columns == 6)
        #expect(hold.update(agents: 0, now: 24).columns == 0)
    }

    @Test func cellsAreStableAndNobodyIsDroppedSilently() {
        let ids = (0..<6).map { "a\($0)" }
        var placed = CrewGrid.place(Array(ids.prefix(3)), previous: [:], cells: 8)
        #expect(placed.cells == ["a0": 0, "a1": 1, "a2": 2] && placed.hidden == 0)
        // a1 ends: the others stay where they are; a new agent takes the free cell.
        placed = CrewGrid.place(["a0", "a2"], previous: placed.cells, cells: 8)
        #expect(placed.cells == ["a0": 0, "a2": 2])
        placed = CrewGrid.place(["a0", "a2", "a3"], previous: placed.cells, cells: 8)
        #expect(placed.cells == ["a0": 0, "a2": 2, "a3": 1])
        // More than fit: the last cell becomes "+N", every agent is either shown or counted.
        for total in 0...20 {
            let all = (0..<total).map { "x\($0)" }
            for cells in [4, 8, 12] {
                let p = CrewGrid.place(all, previous: [:], cells: cells)
                #expect(p.cells.count + p.hidden == total)
                #expect(Set(p.cells.values).count == p.cells.count)
                #expect(p.cells.values.allSatisfy { $0 < (total > cells ? cells - 1 : cells) })
                #expect(p.hidden == max(0, total - cells + (total > cells ? 1 : 0)))
            }
        }
        // A waiting agent is always shown, even when it started last.
        let many = (0..<14).map { "y\($0)" }
        let first = CrewGrid.place(many, previous: [:], cells: 12)
        #expect(first.cells["y13"] == nil && first.hidden == 3)
        let waiting = CrewGrid.place(many, waiting: ["y13"], previous: first.cells, cells: 12)
        #expect(waiting.cells["y13"] != nil && waiting.hidden == 3)
        // Only one agent had to make room; everybody else kept their cell.
        #expect(waiting.cells.filter { first.cells[$0.key] == $0.value }.count == 10)
    }

    @Test func gridKeepsCellsWhenColumnsChange() {
        // Cell i is column i / 2, bottom row first: the same cell number means the same place in 2, 4 or 6 columns.
        let small = CrewGrid.place(["a", "b", "c"], previous: [:], cells: 4)
        let big = CrewGrid.place(["a", "b", "c", "d", "e"], previous: small.cells, cells: 8)
        #expect(big.cells.filter { small.cells[$0.key] == $0.value }.count == 3)
    }
}
