import Foundation
import Testing
@testable import TouchBarClaudeCore

private func tempStore() -> StateStore {
    StateStore(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("touchbar-claude-tests-\(UUID().uuidString)", isDirectory: true))
}

private func payload(_ fields: [String: Any]) -> Data {
    var all: [String: Any] = ["session_id": "abc-123", "cwd": "/secret/project", "transcript_path": "/x.jsonl"]
    all.merge(fields) { _, new in new }
    return try! JSONSerialization.data(withJSONObject: all)
}

private func phase(after event: HookEvent, from previous: SessionState? = nil) -> (Phase?, String?) {
    guard case .set(let s) = transition(from: previous, on: event, now: 10, pid: 42) else { return (nil, nil) }
    return (s.phase, s.tool)
}

@Suite struct TransitionTests {
    @Test func mainLifecycle() {
        #expect(phase(after: HookEvent(name: "SessionStart", sessionID: "s")) == (.idle, nil))
        #expect(phase(after: HookEvent(name: "UserPromptSubmit", sessionID: "s")) == (.thinking, nil))
        #expect(phase(after: HookEvent(name: "PreToolUse", sessionID: "s", toolName: "Bash")) == (.running, "Bash"))
        #expect(phase(after: HookEvent(name: "PermissionRequest", sessionID: "s", toolName: "Edit")) == (.waiting, "Edit"))
        #expect(phase(after: HookEvent(name: "PostToolUse", sessionID: "s", toolName: "Bash")) == (.thinking, nil))
        #expect(phase(after: HookEvent(name: "PostToolUseFailure", sessionID: "s", toolName: "Bash")) == (.thinking, nil))
        #expect(phase(after: HookEvent(name: "Stop", sessionID: "s")) == (.idle, nil))
        #expect(phase(after: HookEvent(name: "StopFailure", sessionID: "s")) == (.idle, nil))
        #expect(transition(from: nil, on: HookEvent(name: "SessionEnd", sessionID: "s"), now: 1, pid: nil) == .remove)
    }

    @Test func unknownEventsChangeNothing() {
        for name in ["SubagentStop", "PreCompact", "PostToolBatch", "SomethingNew"] {
            #expect(transition(from: nil, on: HookEvent(name: name, sessionID: "s"), now: 1, pid: nil) == .none)
        }
    }

    @Test func permissionNotificationKeepsToolAndOnlyUpgradesPendingTool() {
        let running = SessionState(session: "s", phase: .running, tool: "Bash", updated: 1)
        let note = HookEvent(name: "Notification", sessionID: "s", notificationType: "permission_prompt")
        #expect(phase(after: note, from: running) == (.waiting, "Bash"))
        // A late notification must not undo a newer "thinking" state.
        let thinking = SessionState(session: "s", phase: .thinking, updated: 1)
        #expect(transition(from: thinking, on: note, now: 2, pid: nil) == .none)
        #expect(phase(after: HookEvent(name: "Notification", sessionID: "s", notificationType: "idle_prompt"), from: thinking) == (.idle, nil))
        #expect(transition(from: thinking, on: HookEvent(name: "Notification", sessionID: "s", notificationType: "auth_success"), now: 2, pid: nil) == .none)
    }

    @Test func mcpToolNamesAreShortened() {
        #expect(phase(after: HookEvent(name: "PreToolUse", sessionID: "s", toolName: "mcp__claude-in-chrome__navigate")) == (.running, "navigate"))
        let long = String(repeating: "x", count: 40)
        #expect(phase(after: HookEvent(name: "PreToolUse", sessionID: "s", toolName: long)).1?.count == 24)
    }

    @Test func keepsPreviousPidWhenUnknown() {
        let previous = SessionState(session: "s", phase: .idle, updated: 1, pid: 7)
        guard case .set(let s) = transition(from: previous, on: HookEvent(name: "UserPromptSubmit", sessionID: "s"), now: 2, pid: nil) else {
            Issue.record("expected set"); return
        }
        #expect(s.pid == 7)
    }
}

@Suite struct HandlerTests {
    @Test func writesOnlyStateToolSessionTimeAndPid() throws {
        let store = tempStore()
        let input = payload(["hook_event_name": "PreToolUse", "tool_name": "Bash",
                             "tool_input": ["command": "rm -rf /very/secret"], "prompt": "my secret prompt"])
        HookHandler.handle(input, store: store, now: 100, pid: 42)
        let raw = try String(contentsOf: try #require(store.fileURL(for: "abc-123")), encoding: .utf8)
        let keys = Set((try JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: Any]).keys)
        #expect(keys == ["session", "phase", "tool", "updated", "pid"])
        #expect(!raw.contains("secret"))
        #expect(store.read("abc-123") == SessionState(session: "abc-123", phase: .running, tool: "Bash", updated: 100, pid: 42))
    }

    @Test func fullTurnEndsIdleAndSessionEndRemovesFile() {
        let store = tempStore()
        let events: [[String: Any]] = [
            ["hook_event_name": "SessionStart", "source": "startup"],
            ["hook_event_name": "UserPromptSubmit", "prompt": "hi"],
            ["hook_event_name": "PreToolUse", "tool_name": "Write"],
            ["hook_event_name": "PermissionRequest", "tool_name": "Write"],
            ["hook_event_name": "PostToolUse", "tool_name": "Write"],
            ["hook_event_name": "Stop", "stop_hook_active": false],
        ]
        var phases: [Phase] = []
        for (i, e) in events.enumerated() {
            HookHandler.handle(payload(e), store: store, now: Double(i), pid: 1, isAlive: { _ in true })
            phases.append(store.read("abc-123")!.phase)
        }
        #expect(phases == [.idle, .thinking, .running, .waiting, .thinking, .idle])
        HookHandler.handle(payload(["hook_event_name": "SessionEnd", "reason": "other"]), store: store, now: 9, pid: 1, isAlive: { _ in true })
        #expect(store.read("abc-123") == nil)
        #expect(store.all().isEmpty)
    }

    @Test func badInputIsIgnored() {
        let store = tempStore()
        for input in [Data(), Data("not json".utf8), Data("{}".utf8), Data("[1,2]".utf8),
                      payload(["hook_event_name": "Stop", "session_id": "../../etc/passwd"]),
                      payload(["hook_event_name": "Stop", "session_id": 5])] {
            #expect(HookHandler.handle(input, store: store, now: 1, pid: nil) == nil)
        }
        #expect(store.all().isEmpty)
    }

    @Test func sessionStartPrunesDeadAndAncientSessions() throws {
        let store = tempStore()
        try store.write(SessionState(session: "dead", phase: .thinking, updated: 10_000, pid: 99))
        try store.write(SessionState(session: "ancient", phase: .idle, updated: 0, pid: 1))
        try store.write(SessionState(session: "alive", phase: .running, tool: "Bash", updated: 10_000, pid: 1))
        HookHandler.handle(payload(["hook_event_name": "SessionStart", "session_id": "new"]), store: store,
                           now: 90_000, pid: 1, isAlive: { $0 == 1 })
        #expect(Set(store.all().map(\.session)) == ["alive", "new"])
    }
}

@Suite struct SummaryTests {
    let alive: (Int32) -> Bool = { $0 != 99 }

    @Test func noSessionsMeansIdle() {
        #expect(summarize([], now: 0, isAlive: alive) == Summary(look: .idle, activeSessions: 0))
    }

    @Test func clawdFollowsTheActiveSessionButAnyPermissionWaitWins() {
        let main = SessionState(session: "a", phase: .thinking, updated: 50, prompted: 40)
        let sub = SessionState(session: "b", phase: .idle, updated: 50, agents: ["x": 50], prompted: 30)
        let waiting = SessionState(session: "c", phase: .running, tool: "Agent", updated: 50, agents: ["y": 50], waitingAgent: "y", prompted: 10)
        let idle = SessionState(session: "d", phase: .idle, updated: 60, prompted: 55)
        // The owner prompted "d" last and it is done: still, although "a" works elsewhere.
        #expect(summarize([main, idle], now: 60, isAlive: alive) == Summary(look: .idle, activeSessions: 1, session: "d"))
        #expect(summarize([main, sub], now: 60, isAlive: alive) == Summary(look: .main, activeSessions: 2, session: "a"))
        #expect(summarize([sub], now: 60, isAlive: alive).look == .subagents)
        // A permission dialog anywhere needs the owner; the strip keeps describing the active session.
        #expect(summarize([main, sub, waiting, idle], now: 60, isAlive: alive) == Summary(look: .waiting, activeSessions: 3, session: "d"))
        // Within one session: a running sub-agent beats the main agent's own work.
        #expect(look(of: SessionState(session: "e", phase: .running, tool: "Agent", updated: 1, agents: ["z": 1]), now: 2) == .subagents)
        #expect(look(of: SessionState(session: "f", phase: .waiting, updated: 1, agents: ["z": 1]), now: 2) == .waiting)
    }

    @Test func deadProcessesAndStaleStatesAreIgnored() {
        let states = [SessionState(session: "dead", phase: .waiting, tool: "Bash", updated: 100, pid: 99),
                      SessionState(session: "stuck", phase: .thinking, updated: 0, pid: 5)]
        #expect(summarize(states, now: 100 + 31 * 60, isAlive: alive).look == .idle)
        #expect(summarize(states, now: 100, isAlive: alive).look == .main)
        // A sub-agent that missed its SubagentStop stops counting after 10 silent minutes.
        let lost = SessionState(session: "lost", phase: .idle, updated: 0, pid: 5, agents: ["x": 0])
        #expect(summarize([lost], now: 9 * 60, isAlive: alive).look == .subagents)
        #expect(summarize([lost], now: 11 * 60, isAlive: alive).look == .idle)
    }

    @Test func activeSessionIsTheLatestOwnerPromptNotTheLatestWrite() {
        let owner = SessionState(session: "owner", phase: .idle, updated: 100, pid: 1, prompted: 90)
        // Another conversation's background sub-agent just finished: newer hook, older prompt.
        let background = SessionState(session: "bg", phase: .idle, updated: 200, pid: 2, prompted: 50)
        #expect(activeSession([owner, background], isAlive: alive)?.session == "owner")
        // A new prompt there moves it.
        let prompted = SessionState(session: "bg", phase: .thinking, updated: 210, pid: 2, prompted: 210)
        #expect(activeSession([owner, prompted], isAlive: alive)?.session == "bg")
        // A dead process never is active; then the other live one is.
        let dead = SessionState(session: "dead", phase: .thinking, updated: 300, pid: 99, prompted: 300)
        #expect(activeSession([owner, dead], isAlive: alive)?.session == "owner")
        #expect(summarize([dead], now: 300, isAlive: alive) == Summary(look: .idle, activeSessions: 0, session: nil))
        // Files from before `prompted` existed rank below any prompt, among themselves by last hook.
        let legacyNew = SessionState(session: "l1", phase: .idle, updated: 500)
        let legacyOld = SessionState(session: "l2", phase: .idle, updated: 400)
        #expect(activeSession([legacyNew, owner, legacyOld], isAlive: alive)?.session == "owner")
        #expect(activeSession([legacyOld, legacyNew], isAlive: alive)?.session == "l1")
    }

    @Test func onlyMainAgentPromptsMarkOwnerActivity() {
        let base = SessionState(session: "s", phase: .idle, updated: 1, prompted: 1)
        guard case .set(let prompt) = transition(from: base, on: HookEvent(name: "UserPromptSubmit", sessionID: "s"), now: 5, pid: nil),
              case .set(let subTool) = transition(from: prompt, on: HookEvent(name: "PreToolUse", sessionID: "s", toolName: "Read", agentID: "a"), now: 8, pid: nil),
              case .set(let stop) = transition(from: subTool, on: HookEvent(name: "Stop", sessionID: "s"), now: 9, pid: nil)
        else { Issue.record("expected set"); return }
        #expect(prompt.prompted == 5)
        #expect(subTool.prompted == 5 && subTool.updated == 8)
        #expect(stop.prompted == 5)
    }

    @Test func activeSessionGoesStillTheMomentItsWorkEnds() {
        // Stop, SessionEnd and a dead process all end the motion on the next refresh (no time limit).
        let working = SessionState(session: "s", phase: .running, tool: "Bash", updated: 10, pid: 5, prompted: 10)
        guard case .set(let stopped) = transition(from: working, on: HookEvent(name: "Stop", sessionID: "s", backgroundSubagents: 0), now: 11, pid: nil)
        else { Issue.record("expected set"); return }
        #expect(summarize([stopped], now: 11, isAlive: alive).look == .idle)
        #expect(transition(from: working, on: HookEvent(name: "SessionEnd", sessionID: "s"), now: 11, pid: nil) == .remove)
        #expect(summarize([working], now: 11, isAlive: { $0 != 5 }).look == .idle)
    }
}

@Suite struct SubagentTests {
    private func run(_ events: [[String: Any]]) -> [SessionState] {
        let store = tempStore()
        return events.enumerated().map { i, e in
            HookHandler.handle(payload(e), store: store, now: Double(i), pid: 1, isAlive: { _ in true })
            return store.read("abc-123")!
        }
    }

    @Test func foregroundSubagentKeepsMainPhaseAndIsTracked() {
        let states = run([
            ["hook_event_name": "UserPromptSubmit"],
            ["hook_event_name": "PreToolUse", "tool_name": "Agent"],
            ["hook_event_name": "SubagentStart", "agent_id": "a1", "agent_type": "Explore"],
            ["hook_event_name": "PreToolUse", "tool_name": "Read", "agent_id": "a1", "agent_type": "Explore"],
            ["hook_event_name": "PostToolUse", "tool_name": "Read", "agent_id": "a1", "agent_type": "Explore"],
            ["hook_event_name": "SubagentStop", "agent_id": "a1", "agent_type": "Explore", "last_assistant_message": "secret"],
            ["hook_event_name": "PostToolUse", "tool_name": "Agent"],
            ["hook_event_name": "Stop", "background_tasks": [] as [Any]],
        ])
        #expect(states.map(\.phase) == [.thinking, .running, .running, .running, .running, .running, .thinking, .idle])
        #expect(states[4].tool == "Agent")
        #expect(states.map { $0.agents?.count ?? 0 } == [0, 0, 1, 1, 1, 0, 0, 0])
        #expect(states.map { look(of: $0, now: 8) } == [.main, .main, .subagents, .subagents, .subagents, .main, .main, .idle])
    }

    @Test func parallelAndBackgroundSubagentsOutliveMainStop() {
        let states = run([
            ["hook_event_name": "SubagentStart", "agent_id": "a1"],
            ["hook_event_name": "SubagentStart", "agent_id": "a2"],
            ["hook_event_name": "Stop", "background_tasks": [["type": "subagent", "agent_type": "Explore"], ["type": "subagent"]]],
            ["hook_event_name": "SubagentStop", "agent_id": "a1"],
            ["hook_event_name": "PreToolUse", "tool_name": "Bash", "agent_id": "a2"],
            ["hook_event_name": "SubagentStop", "agent_id": "a2"],
        ])
        #expect(states.map { $0.agents?.count ?? 0 } == [1, 2, 2, 1, 1, 0])
        #expect(states[2].phase == .idle && look(of: states[2], now: 3) == .subagents)
        #expect(look(of: states[5], now: 6) == .idle)
    }

    @Test func missedSubagentStopIsClearedByStopOrIdlePrompt() {
        let base = SessionState(session: "abc-123", phase: .thinking, updated: 1, agents: ["gone": 1], waitingAgent: "gone")
        guard case .set(let afterStop) = transition(from: base, on: HookEvent(name: "Stop", sessionID: "abc-123", backgroundSubagents: 0), now: 2, pid: nil),
              case .set(let unknownList) = transition(from: base, on: HookEvent(name: "Stop", sessionID: "abc-123"), now: 2, pid: nil),
              case .set(let idlePrompt) = transition(from: base, on: HookEvent(name: "Notification", sessionID: "abc-123", notificationType: "idle_prompt"), now: 2, pid: nil),
              case .set(let restarted) = transition(from: base, on: HookEvent(name: "SessionStart", sessionID: "abc-123"), now: 2, pid: nil)
        else { Issue.record("expected set"); return }
        #expect(afterStop.agents == nil && afterStop.waitingAgent == nil)
        #expect(unknownList.agents == ["gone": 1])  // no list: keep, the 10 min limit applies
        #expect(idlePrompt.agents == nil && restarted.agents == nil)
    }

    @Test func stopKeepsOnlyAsManySubagentsAsItReportsRunning() {
        // "old" missed its SubagentStop; Stop says one background sub-agent still runs: the most recently heard one.
        let base = SessionState(session: "s", phase: .thinking, updated: 9, agents: ["old": 2, "live": 9], waitingAgent: "old")
        guard case .set(let one) = transition(from: base, on: HookEvent(name: "Stop", sessionID: "s", backgroundSubagents: 1), now: 10, pid: nil),
              case .set(let two) = transition(from: base, on: HookEvent(name: "Stop", sessionID: "s", backgroundSubagents: 2), now: 10, pid: nil)
        else { Issue.record("expected set"); return }
        #expect(one.agents == ["live": 9] && one.waitingAgent == nil)
        #expect(look(of: one, now: 10) == .subagents)
        #expect(two.agents == base.agents && two.waitingAgent == "old")
    }

    @Test func subagentPermissionDialogIsWaitingUntilAnswered() {
        let states = run([
            ["hook_event_name": "Stop"],
            ["hook_event_name": "SubagentStart", "agent_id": "a1"],
            ["hook_event_name": "PreToolUse", "tool_name": "Bash", "agent_id": "a1"],
            ["hook_event_name": "PermissionRequest", "tool_name": "Bash", "agent_id": "a1"],
            ["hook_event_name": "PostToolUse", "tool_name": "Bash", "agent_id": "a1"],
            ["hook_event_name": "PermissionRequest", "tool_name": "Bash", "agent_id": "a1"],
            ["hook_event_name": "SubagentStop", "agent_id": "a1"],
        ])
        #expect(states.map { look(of: $0, now: 7) } == [.idle, .subagents, .subagents, .waiting, .subagents, .waiting, .idle])
        #expect(states.allSatisfy { $0.phase == .idle })
    }

    @Test func stateFileHoldsOnlyIdsAndTimes() throws {
        let store = tempStore()
        HookHandler.handle(payload(["hook_event_name": "PermissionRequest", "agent_id": "a1", "agent_type": "Explore",
                                    "tool_name": "Bash", "tool_input": ["command": "secret"]]), store: store, now: 5, pid: 1)
        let raw = try String(contentsOf: try #require(store.fileURL(for: "abc-123")), encoding: .utf8)
        #expect(!raw.contains("secret") && !raw.contains("Explore"))
        #expect(store.read("abc-123") == SessionState(session: "abc-123", phase: .idle, updated: 5, pid: 1, agents: ["a1": 5], waitingAgent: "a1",
                                                           paint: AgentPaint(slots: ["a1": AgentSlot(slot: 0, since: 5)], next: 1)))
    }
}

@Suite struct InstallerTests {
    let cmd = "'/opt/touchbar-claude-hook'"

    @Test func mergeKeepsExistingSettingsAndHooks() throws {
        let existing: [String: Any] = [
            "model": "opus",
            "hooks": ["Stop": [["hooks": [["type": "command", "command": "say done"]]]]],
        ]
        let (merged, added) = try HookInstaller.merge(existing, command: cmd)
        #expect(added == HookInstaller.events)
        #expect(merged["model"] as? String == "opus")
        let stop = (merged["hooks"] as! [String: Any])["Stop"] as! [[String: Any]]
        #expect(stop.count == 2)
        #expect((stop[0]["hooks"] as! [[String: Any]])[0]["command"] as? String == "say done")
    }

    @Test func mergeIsIdempotent() throws {
        let once = try HookInstaller.merge([:], command: cmd).settings
        let (twice, added) = try HookInstaller.merge(once, command: cmd)
        #expect(added.isEmpty)
        #expect(try HookInstaller.json(once) == HookInstaller.json(twice))
    }

    @Test func refusesUnexpectedShapes() {
        #expect(throws: HookInstaller.MergeError.self) { try HookInstaller.merge(["hooks": "oops"], command: cmd) }
        #expect(throws: HookInstaller.MergeError.self) { try HookInstaller.merge(["hooks": ["Stop": 1]], command: cmd) }
    }

    @Test func stateDirectoryOverride() {
        #expect(StateStore.defaultDirectory(environment: ["TOUCHBAR_CLAUDE_STATE_DIR": "/tmp/x"]).path == "/tmp/x")
        #expect(StateStore.defaultDirectory(environment: [:]).path.hasSuffix("Library/Application Support/TouchBarClaude"))
    }
}
