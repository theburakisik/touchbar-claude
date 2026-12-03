import Foundation
import Testing
@testable import TouchBarClaudeCore

// Edge cases from the pre-release quality pass: concurrent hooks, corrupt or foreign state files,
// out-of-range numbers, moving or removing the installed binary.

private func scratchDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("tbc-quality-\(UUID().uuidString)", isDirectory: true)
}

private func payload(_ fields: [String: Any]) -> Data {
    try! JSONSerialization.data(withJSONObject: fields.merging(["session_id": "s1"]) { a, _ in a })
}

@Suite struct ConcurrencyTests {
    @Test func parallelHooksForOneSessionLoseNoUpdate() {
        let store = StateStore(directory: scratchDirectory())
        HookHandler.handle(payload(["hook_event_name": "SessionStart"]), store: store, now: 1, pid: 1, isAlive: { _ in true })
        let count = 24
        DispatchQueue.concurrentPerform(iterations: count) { i in
            HookHandler.handle(payload(["hook_event_name": "SubagentStart", "agent_id": "agent-\(i)"]), store: store,
                               now: 2 + Double(i) / 1000, pid: 1, isAlive: { _ in true })
        }
        let state = store.read("s1")
        #expect(state?.agents?.count == count)
        #expect(state?.paint?.slots.count == count)
        // Every agent has its own colour slot.
        #expect(Set(state?.paint?.slots.values.map(\.slot) ?? []).count == count)
    }

    @Test func lockIsNotNeededToReadAndDoesNotLeaveJSON() throws {
        let store = StateStore(directory: scratchDirectory())
        store.withLock { }
        #expect(store.all().isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: store.sessionsDirectory.path)
        #expect(names == [".lock"])
    }
}

@Suite struct CorruptFileTests {
    @Test func brokenHugeAndForeignFilesAreSkipped() throws {
        let store = StateStore(directory: scratchDirectory())
        try store.write(SessionState(session: "good", phase: .idle, updated: 1))
        let dir = store.sessionsDirectory
        try Data("{not json".utf8).write(to: dir.appendingPathComponent("broken.json"))
        try Data().write(to: dir.appendingPathComponent("empty.json"))
        var huge = Data(#"{"session":"huge","phase":"idle","updated":1,"tool":""#.utf8)
        huge.append(Data(repeating: UInt8(ascii: "x"), count: 300 * 1024))
        huge.append(Data(#""}"#.utf8))
        try huge.write(to: dir.appendingPathComponent("huge.json"))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("folder.json"), withIntermediateDirectories: true)
        // A FIFO would block a plain read forever.
        #expect(mkfifo(dir.appendingPathComponent("pipe.json").path, 0o600) == 0)
        #expect(store.all().map(\.session) == ["good"])
        #expect(store.read("pipe") == nil)
        #expect(store.read("huge") == nil)
    }

    @Test func corruptColourSlotsDoNotCrash() {
        let s = SessionState(session: "s", phase: .running, updated: 100, agents: ["a": 100, "b": 100],
                             paint: AgentPaint(slots: ["a": AgentSlot(slot: Int.min, since: 1)], next: Int.max))
        let c = crew([s], now: 100, isAlive: { _ in true })
        #expect(c.agents.count == 2)
        for member in c.agents { _ = member.colours(isMain: false) }
        _ = ClawdPalette.colour(slot: Int.max)
        _ = ClawdPalette.colour(slot: -5)
        let next = AgentPaint(next: Int.min).assigning(["x"], now: 1)
        #expect((0..<ClawdPalette.fixed.count).contains(next.slots["x"]!.slot))
    }

    @Test func outOfRangeNumbersNeverTrap() {
        #expect(formatCountdown(until: 1e300, now: 0) == "11574d1h")
        #expect(formatCountdown(until: .nan, now: 0) == "<1m")
        #expect(formatCountdown(until: -1e300, now: 0) == "<1m")
        #expect(formatPercent(1e300) == "1000000000%")
        #expect(formatPercent(.infinity) == "—")
        #expect(formatPercent(-3) == "0%")
        #expect(formatTokens(-5) == "0")
        #expect(formatTokens(Int.max).hasSuffix("M"))
    }

    @Test func statusLineWithAbsurdNumbersKeepsThemOut() {
        let json = #"""
        {"session_id":"s","context_window":{"context_window_size":1e300,
         "current_usage":{"input_tokens":1e300,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}},
         "rate_limits":{"five_hour":{"used_percentage":12,"resets_at":1e300}}}
        """#
        let s = UsageSnapshot.parse(statusLine: Data(json.utf8), now: 1, pid: nil)
        #expect(s != nil)
        #expect(s?.contextSize == nil)
        #expect(s?.contextUsed == nil)
        #expect(s?.fiveHour == nil)
    }

    @Test func corruptUsageFilesAreSkipped() throws {
        let dir = scratchDirectory()
        let usage = UsageStore(directory: dir)
        try usage.write(UsageSnapshot(session: "ok", updated: 1, model: "M"))
        try Data("[]".utf8).write(to: usage.usageDirectory.appendingPathComponent("list.json"))
        #expect(mkfifo(usage.usageDirectory.appendingPathComponent("pipe.json").path, 0o600) == 0)
        #expect(usage.all().map(\.session) == ["ok"])
    }
}

@Suite struct InstallerEdgeTests {
    let me = "'/new/place/touchbar-claude-hook'"
    let old = "'/old/place/touchbar-claude-hook'"

    @Test func recognisesAnyCopyOfTheBinaryOnly() {
        #expect(HookInstaller.isOurs(me))
        #expect(HookInstaller.isOurs("'/Library/Application Support/X/bin/touchbar-claude-hook'"))
        #expect(HookInstaller.isOurs("/usr/local/bin/touchbar-claude-hook"))
        #expect(!HookInstaller.isOurs("/usr/local/bin/touchbar-claude-hook --other"))
        #expect(!HookInstaller.isOurs("say touchbar-claude-hook"))
        #expect(!HookInstaller.isOurs("'/x/not-touchbar-claude-hook'"))
    }

    @Test func installingFromANewPlaceRepointsInsteadOfDoubling() throws {
        let first = try HookInstaller.merge([:], command: old).settings
        let (moved, added) = try HookInstaller.merge(first, command: me)
        #expect(added == HookInstaller.events)
        let hooks = moved["hooks"] as! [String: Any]
        for event in HookInstaller.events {
            let groups = hooks[event] as! [[String: Any]]
            #expect(groups.count == 1)
            #expect((groups[0]["hooks"] as! [[String: Any]]).map { $0["command"] as? String } == [me])
        }
    }

    @Test func uninstallRemovesOnlyOurHooks() throws {
        let existing: [String: Any] = [
            "model": "opus",
            "hooks": ["Stop": [["hooks": [["type": "command", "command": "say done"]]]]],
        ]
        let installed = try HookInstaller.merge(existing, command: me).settings
        let (back, removed) = try HookInstaller.remove(installed)
        #expect(removed == HookInstaller.events.sorted())
        #expect(try HookInstaller.json(back) == HookInstaller.json(existing))
        // Nothing of ours: unchanged, and a settings file without hooks gets none.
        #expect(try HookInstaller.remove(existing).removed.isEmpty)
        let (bare, _) = try HookInstaller.remove(try HookInstaller.merge([:], command: me).settings)
        #expect(bare.isEmpty)
    }

    @Test func statusLineUnwrapRoundTrips() throws {
        for original in ["~/.claude/scripts/status-line.sh", "echo 'it''s' \"x\" | tr a b", "a'b"] {
            let settings: [String: Any] = ["statusLine": ["type": "command", "command": original, "padding": 0]]
            let wrapped = try StatusLineInstaller.merge(settings, executable: me).settings
            let command = (wrapped["statusLine"] as? [String: Any])?["command"] as? String ?? ""
            #expect(StatusLineInstaller.unwrap(command)?.old == original)
            let (back, changed) = StatusLineInstaller.remove(wrapped)
            #expect(changed)
            #expect(try HookInstaller.json(back) == HookInstaller.json(settings))
        }
        let (gone, changed) = StatusLineInstaller.remove(try StatusLineInstaller.merge([:], executable: me).settings)
        #expect(changed && gone["statusLine"] == nil)
        let foreign: [String: Any] = ["statusLine": ["type": "command", "command": "my-line"]]
        #expect(!StatusLineInstaller.remove(foreign).changed)
    }

    @Test func statusLineFromAnotherCopyIsRepointedNotWrappedTwice() throws {
        let settings: [String: Any] = ["statusLine": ["type": "command", "command": "my-line"]]
        let byOld = try StatusLineInstaller.merge(settings, executable: old).settings
        let (byNew, changed) = try StatusLineInstaller.merge(byOld, executable: me)
        #expect(changed)
        #expect((byNew["statusLine"] as? [String: Any])?["command"] as? String == me + " statusline 'my-line'")
    }
}

@Suite struct DryRunTests {
    let me = "'/x/touchbar-claude-hook'"
    // A settings file with secrets the dry run must never print.
    let settings: [String: Any] = [
        "env": ["API_TOKEN": "secret-env-value"],
        "model": "opus",
        "hooks": ["PreToolUse": [["matcher": "Bash", "hooks": [["type": "command", "command": "notify --token secret-hook-value"]]]]],
        "statusLine": ["type": "command", "command": "~/bin/line.sh", "padding": 0],
    ]

    func leaks(_ lines: [String]) -> Bool {
        lines.contains { $0.contains("secret-") || $0.contains("opus") || $0.contains("padding") }
    }

    @Test func installShowsOnlyTheAddedHooks() throws {
        let merged = try HookInstaller.merge(settings, command: me).settings
        let lines = HookInstaller.changes(from: settings, to: merged)
        #expect(lines == HookInstaller.events.map { "+ hooks.\($0): \(me)" })
        #expect(!leaks(lines))
        // Installed already: nothing to show.
        #expect(HookInstaller.changes(from: merged, to: try HookInstaller.merge(merged, command: me).settings).isEmpty)
    }

    @Test func statusLineShowsTheCommandBeforeAndAfter() throws {
        let merged = try StatusLineInstaller.merge(settings, executable: me).settings
        #expect(HookInstaller.changes(from: settings, to: merged) == [
            "- statusLine.command: ~/bin/line.sh",
            "+ statusLine.command: '/x/touchbar-claude-hook' statusline '~/bin/line.sh'",
        ])
        let fresh = try StatusLineInstaller.merge([:], executable: me).settings
        #expect(HookInstaller.changes(from: [:], to: fresh) == ["+ statusLine.command: '/x/touchbar-claude-hook' statusline"])
    }

    @Test func movingAndUninstallingShowOnlyOurEntries() throws {
        let old = "'/old/touchbar-claude-hook'"
        let installed = try StatusLineInstaller.merge(try HookInstaller.merge(settings, command: old).settings, executable: old).settings
        let moved = try HookInstaller.merge(installed, command: me).settings
        let movedLines = HookInstaller.changes(from: installed, to: moved)
        #expect(movedLines.count == 2 * HookInstaller.events.count)
        #expect(movedLines.first == "- hooks.SessionStart: \(old)" && movedLines.dropFirst().first == "+ hooks.SessionStart: \(me)")

        let removed = StatusLineInstaller.remove(try HookInstaller.remove(installed).settings).settings
        let lines = HookInstaller.changes(from: installed, to: removed)
        #expect(lines == HookInstaller.events.map { "- hooks.\($0): \(old)" } + [
            "- statusLine.command: \(old) statusline '~/bin/line.sh'", "+ statusLine.command: ~/bin/line.sh",
        ])
        #expect(!leaks(lines))
    }
}

@Suite struct PrivateLogTests {
    func mode(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]) as? Int
    }

    @Test func logsAreReadableOnlyByYou() throws {
        let dir = scratchDirectory().appendingPathComponent("Logs/TouchBarClaude", isDirectory: true)
        let log = dir.appendingPathComponent("commands.log")
        appendPrivately("one\n", to: log, createFolder: true)
        appendPrivately("two\n", to: log, createFolder: true)
        #expect(try String(contentsOf: log, encoding: .utf8) == "one\ntwo\n")
        #expect(mode(dir) == 0o700)
        #expect(mode(log) == 0o600)
        // A log that already exists with a wider mode is narrowed.
        let debug = scratchDirectory().appendingPathComponent("hook.log")
        try FileManager.default.createDirectory(at: debug.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: debug.path, contents: Data("old\n".utf8), attributes: [.posixPermissions: 0o644])
        appendPrivately("new\n", to: debug)
        #expect(try String(contentsOf: debug, encoding: .utf8) == "old\nnew\n")
        #expect(mode(debug) == 0o600)
    }

    @Test func stateFoldersAreReadableOnlyByYou() throws {
        let root = scratchDirectory().appendingPathComponent("TouchBarClaude", isDirectory: true)
        let store = StateStore(directory: root)
        try store.write(SessionState(session: "s1", phase: .idle, updated: 1))
        #expect(mode(root) == 0o700)
        #expect(mode(store.sessionsDirectory) == 0o700)
    }
}
