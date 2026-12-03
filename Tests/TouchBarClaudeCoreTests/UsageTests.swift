import Foundation
import Testing
@testable import TouchBarClaudeCore

/// Shape of a real status line input captured from Claude Code 2.1.332 (ids, paths and pid replaced, unused fields dropped).
private let realAfterFirstResponse = """
{"session_id":"00000000-0000-4000-8000-000000000001","cwd":"/tmp/x/proj",
 "effort":{"level":"medium"},"model":{"id":"claude-haiku-5-5","display_name":"Haiku 5.5"},
 "workspace":{"current_dir":"/tmp/x/proj","project_dir":"/tmp/x/proj","added_dirs":[]},"version":"2.1.332",
 "context_window":{"total_input_tokens":39933,"total_output_tokens":4,"context_window_size":1000000,
   "current_usage":{"input_tokens":2,"output_tokens":4,"cache_creation_input_tokens":39931,"cache_read_input_tokens":0},
   "used_percentage":4,"remaining_percentage":96},
 "rate_limits":{"five_hour":{"used_percentage":17,"resets_at":1796119800},"seven_day":{"used_percentage":16,"resets_at":1796623200}}}
"""

/// The same session's first run, before any API response.
private let realAtStart = """
{"session_id":"00000000-0000-4000-8000-000000000001","cwd":"/tmp/x/proj",
 "effort":{"level":"medium"},"model":{"id":"claude-haiku-5-5","display_name":"Haiku 5.5"},
 "workspace":{"current_dir":"/tmp/x/proj","project_dir":"/tmp/x/proj","added_dirs":[]},
 "context_window":{"total_input_tokens":0,"total_output_tokens":0,"context_window_size":1000000,
   "current_usage":null,"used_percentage":null,"remaining_percentage":null}}
"""

private func parse(_ json: String, now: Double = 1_796_109_625, pid: Int32? = 7) -> UsageSnapshot? {
    UsageSnapshot.parse(statusLine: Data(json.utf8), now: now, pid: pid)
}

@Suite struct StatusLineParseTests {
    @Test func realInputGivesEveryValue() {
        let s = parse(realAfterFirstResponse)
        #expect(s == UsageSnapshot(session: "00000000-0000-4000-8000-000000000001", updated: 1_796_109_625, pid: 7,
                                   model: "Haiku 5.5", effort: "medium", contextUsed: 39933, contextSize: 1_000_000,
                                   fiveHour: UsageWindow(usedPercent: 17, resetsAt: 1_796_119_800),
                                   sevenDay: UsageWindow(usedPercent: 16, resetsAt: 1_796_623_200), project: "proj"))
    }

    @Test func beforeTheFirstResponseOnlyWhatIsKnown() {
        let s = parse(realAtStart)!
        #expect(s.model == "Haiku 5.5")
        #expect(s.contextSize == 1_000_000)
        #expect(s.contextUsed == nil)  // current_usage null: no number, not 0
        #expect(s.fiveHour == nil && s.sevenDay == nil)
    }

    @Test func missingOrBrokenFieldsStayNil() {
        // No effort (model without effort), no rate_limits (API key user), odd types everywhere.
        let s = parse("""
        {"session_id":"s","model":{"display_name":42},"effort":"high",
         "context_window":{"context_window_size":"200000","current_usage":{"input_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}},
         "rate_limits":{"five_hour":{"used_percentage":true,"resets_at":1},"seven_day":{"used_percentage":5}}}
        """)!
        #expect(s == UsageSnapshot(session: "s", updated: 1_796_109_625, pid: 7))
        #expect(parse("{}") == nil)
        #expect(parse("not json") == nil)
        #expect(parse("[1,2]") == nil)
    }

    @Test func eachWindowCanBeAbsentAlone() {
        let s = parse(#"{"session_id":"s","rate_limits":{"seven_day":{"used_percentage":41.2,"resets_at":1738857600}}}"#)!
        #expect(s.fiveHour == nil)
        #expect(s.sevenDay == UsageWindow(usedPercent: 41.2, resetsAt: 1_738_857_600))
    }

    @Test func projectIsTheFolderNameOnly() {
        #expect(parse(#"{"session_id":"s","workspace":{"project_dir":"/home/dev/src/my-app/"}}"#)?.project == "my-app")
        #expect(parse(#"{"session_id":"s","workspace":{"current_dir":"/w/sub"}}"#)?.project == "sub")
        #expect(parse(#"{"session_id":"s","cwd":"/w/c"}"#)?.project == "c")
        #expect(parse(#"{"session_id":"s","cwd":"/"}"#)?.project == nil)
    }
}

@Suite struct UsageSelectionTests {
    let now = 1_796_110_000.0

    @Test func newestLiveSessionWinsAndDeadOnesAreIgnored() {
        let old = UsageSnapshot(session: "a", updated: now - 60, pid: 1, model: "Opus 5.5", project: "one")
        let newer = UsageSnapshot(session: "b", updated: now - 5, pid: 2, model: "Sonnet 5.5", project: "two")
        let dead = UsageSnapshot(session: "c", updated: now, pid: 3, model: "Haiku 5.5", project: "three")
        let d = usageDisplay([old, newer, dead], now: now, isAlive: { $0 != 3 })
        #expect(d.model == "Sonnet 5.5" && d.project == "two")
        #expect(usageDisplay([dead], now: now, isAlive: { $0 != 3 }) == UsageDisplay())
    }

    @Test func limitsComeFromTheNewestReadingAndExpireAtReset() {
        let w1 = UsageWindow(usedPercent: 10, resetsAt: now + 3600)
        let w2 = UsageWindow(usedPercent: 12, resetsAt: now + 3600)
        // Newest session has no reading yet: the other live session's reading is the newest there is.
        let fresh = UsageSnapshot(session: "a", updated: now, pid: 1, model: "Opus 5.5")
        let earlier = UsageSnapshot(session: "b", updated: now - 30, pid: 2, fiveHour: w2, sevenDay: w1)
        let oldest = UsageSnapshot(session: "c", updated: now - 90, pid: 4, fiveHour: w1)
        let d = usageDisplay([fresh, earlier, oldest], now: now, isAlive: { _ in true })
        #expect(d.model == "Opus 5.5")
        #expect(d.fiveHour == w2 && d.sevenDay == w1)
        // Past its reset time the reading says nothing about now.
        let gone = UsageSnapshot(session: "a", updated: now, pid: 1, fiveHour: UsageWindow(usedPercent: 90, resetsAt: now - 1))
        #expect(usageDisplay([gone], now: now, isAlive: { _ in true }).fiveHour == nil)
    }

    @Test func factsComeOnlyFromTheSessionClawdDescribes() {
        let limits = UsageWindow(usedPercent: 30, resetsAt: now + 3600)
        let other = UsageSnapshot(session: "other", updated: now, pid: 1, model: "Haiku 5.5", contextUsed: 9000,
                                  contextSize: 200_000, fiveHour: limits, project: "elsewhere")
        let mine = UsageSnapshot(session: "mine", updated: now - 120, pid: 2, model: "Opus 5.5", project: "here")
        // Older snapshot, but it is the active session: its facts, not the newer one's.
        let d = usageDisplay([other, mine], now: now, isAlive: { _ in true }, session: "mine")
        #expect(d.model == "Opus 5.5" && d.project == "here" && d.contextUsed == nil)
        // Active session with hook state but no status line capture yet: dashes, never the other session's facts.
        let none = usageDisplay([other], now: now, isAlive: { _ in true }, session: "new")
        #expect(none.model == nil && none.effort == nil && none.contextUsed == nil && none.contextSize == nil && none.project == nil)
        // Limits are per account, so they still show.
        #expect(none.fiveHour == limits)
        // A dead process's snapshot does not count even for the active session.
        #expect(usageDisplay([mine], now: now, isAlive: { $0 != 2 }, session: "mine").model == nil)
    }

    @Test func contextFractionNeedsBothNumbers() {
        #expect(UsageDisplay(contextUsed: 250_000, contextSize: 1_000_000).contextFraction == 0.25)
        #expect(UsageDisplay(contextSize: 1_000_000).contextFraction == nil)
        #expect(UsageDisplay(contextUsed: 5).contextFraction == nil)
    }
}

@Suite struct UsageFormatTests {
    @Test func tokens() {
        #expect(formatTokens(950) == "950")
        #expect(formatTokens(39933) == "40k")
        #expect(formatTokens(224_000) == "224k")
        #expect(formatTokens(999_499) == "999k")
        #expect(formatTokens(999_500) == "1M")
        #expect(formatTokens(1_000_000) == "1M")
        #expect(formatTokens(200_000) == "200k")
        #expect(formatTokens(1_500_000) == "1.5M")
    }

    @Test func countdownNeverRoundsUp() {
        let now = 1000.0
        #expect(formatCountdown(until: now + 30, now: now) == "<1m")
        #expect(formatCountdown(until: now - 30, now: now) == "<1m")
        #expect(formatCountdown(until: now + 45 * 60 + 59, now: now) == "45m")
        #expect(formatCountdown(until: now + 2 * 3600 + 33 * 60, now: now) == "2h33m")
        #expect(formatCountdown(until: now + 3600 + 5 * 60, now: now) == "1h05m")
        #expect(formatCountdown(until: now + 6 * 86400 + 23 * 3600 + 59 * 60, now: now) == "6d23h")
    }

    @Test func percentRoundsDown() {
        #expect(formatPercent(17) == "17%")
        #expect(formatPercent(23.5) == "23%")
        #expect(formatPercent(99.9) == "99%")
        #expect(formatPercent(100) == "100%")
    }
}

@Suite struct UsageStoreTests {
    @Test func writeReadAndPrune() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tbc-usage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = UsageStore(directory: dir)
        let a = UsageSnapshot(session: "a", updated: 100, pid: 1, model: "Opus 5.5")
        let b = UsageSnapshot(session: "b", updated: 100, pid: 2)
        try store.write(a)
        try store.write(b)
        try store.write(UsageSnapshot(session: "../evil", updated: 100))  // unsafe name: ignored
        #expect(Set(store.all().map(\.session)) == ["a", "b"])
        store.prune(now: 200, isAlive: { $0 == 1 })
        #expect(store.all() == [a])
        store.prune(now: 100 + 24 * 3600 + 1, isAlive: { _ in true })
        #expect(store.all().isEmpty)
    }

    /// A file the mod in mod/touchbar-usage wrote in a real `claude -p` run (2.1.330), byte for byte except the session id.
    @Test func readsTheModsSnapshot() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tbc-usage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = UsageStore(directory: dir)
        try FileManager.default.createDirectory(at: store.usageDirectory, withIntermediateDirectories: true)
        let json = """
            {"pid":91849,"session":"00000000-0000-4000-8000-000000000002","updated":1796125830.615,"model":"Haiku 5.5",\
            "effort":"medium","contextUsed":39738,"contextSize":1000000,"fiveHour":{"usedPercent":10,"resetsAt":1796139000},\
            "sevenDay":{"usedPercent":19,"resetsAt":1796623200},"project":"probe-cwd"}
            """
        try Data(json.utf8).write(to: store.usageDirectory.appendingPathComponent("00000000-0000-4000-8000-000000000002.json"))
        #expect(store.all() == [UsageSnapshot(session: "00000000-0000-4000-8000-000000000002", updated: 1_796_125_830.615,
                                              pid: 91849, model: "Haiku 5.5", effort: "medium", contextUsed: 39738,
                                              contextSize: 1_000_000, fiveHour: UsageWindow(usedPercent: 10, resetsAt: 1_796_139_000),
                                              sevenDay: UsageWindow(usedPercent: 19, resetsAt: 1_796_623_200), project: "probe-cwd")])
    }
}

@Suite struct StatusLineInstallerTests {
    let me = "'/x/touchbar-claude-hook'"

    @Test func wrapsTheOldCommandAndKeepsEverythingElse() throws {
        let settings: [String: Any] = ["model": "opus", "statusLine": ["type": "command", "command": "~/.claude/scripts/status-line.sh", "padding": 0]]
        let (merged, changed) = try StatusLineInstaller.merge(settings, executable: me)
        #expect(changed)
        let line = merged["statusLine"] as? [String: Any]
        #expect(line?["command"] as? String == "'/x/touchbar-claude-hook' statusline '~/.claude/scripts/status-line.sh'")
        #expect(line?["padding"] as? Int == 0)
        #expect(merged["model"] as? String == "opus")
        // Twice is the same as once.
        let (again, changedAgain) = try StatusLineInstaller.merge(merged, executable: me)
        #expect(!changedAgain)
        #expect((again["statusLine"] as? [String: Any])?["command"] as? String == line?["command"] as? String)
    }

    @Test func quotesCommandsWithQuotes() {
        #expect(StatusLineInstaller.wrapped("echo 'hi'", executable: me) == #"'/x/touchbar-claude-hook' statusline 'echo '\''hi'\'''"#)
    }

    @Test func noStatusLineGetsOnlyTheCapture() throws {
        let (merged, changed) = try StatusLineInstaller.merge([:], executable: me)
        #expect(changed)
        #expect((merged["statusLine"] as? [String: Any])?["command"] as? String == "'/x/touchbar-claude-hook' statusline")
    }

    @Test func strangeStatusLineIsLeftAlone() {
        #expect(throws: HookInstaller.MergeError.self) { try StatusLineInstaller.merge(["statusLine": "x"], executable: me) }
        #expect(throws: HookInstaller.MergeError.self) {
            try StatusLineInstaller.merge(["statusLine": ["type": "other", "command": "x"]], executable: me)
        }
    }
}
