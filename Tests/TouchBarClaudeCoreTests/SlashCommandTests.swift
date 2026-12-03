import Foundation
import Testing
@testable import TouchBarClaudeCore

private let claudePID: Int32 = 500
private let tabWithClaude = [
    TTYProcess(pid: 400, processGroup: 400, foregroundGroup: 500, looksLikeClaude: false),  // login shell
    TTYProcess(pid: claudePID, processGroup: 500, foregroundGroup: 500, looksLikeClaude: true),
]
private let idleSession = SessionState(session: "s1", phase: .idle, updated: 1, pid: claudePID)

private func ctx(front: String? = "com.apple.Terminal", trusted: Bool = true, automation: Permission = .granted,
                 tab: [TTYProcess]? = tabWithClaude, sessions: [SessionState] = [idleSession],
                 sinceKey: Double = 60) -> PressContext {
    PressContext(frontmostBundleID: front, accessibilityTrusted: trusted, automation: automation, tabProcesses: tab,
                 sessions: sessions, secondsSinceUserKey: sinceKey, isAlive: { $0 != 999 })
}

/// Reference wrapper: #expect cannot call mutating methods.
private final class Tapper {
    var gate = CommandGate()
    func press(_ c: SlashCommand, context: PressContext, now: Double) -> Decision { gate.press(c, context: context, now: now) }
}

private let terminalTarget = Target(terminal: .appleTerminal, claudePID: claudePID)

@Suite struct CommandSetTests {
    @Test func onlyModelIsLeft() {
        #expect(SlashCommand.allCases.map(\.text) == ["/model"])
        #expect(SlashCommand(rawValue: "context") == nil)
        #expect(SlashCommand(rawValue: "init") == nil)
        #expect(SlashCommand(rawValue: "review") == nil)
    }

    @Test func keyPlanTypesExactlyTheCommandAndVerifiesBeforeEveryPhase() {
        for command in SlashCommand.allCases {
            let plan = keyPlan(for: command)
            let typed = String(plan.compactMap { if case .character(let c) = $0 { c } else { nil } })
            #expect(typed == command.text)
            #expect(plan.first == .verify)
            #expect(Array(plan.suffix(2)) == [.verify, .enter])
            #expect(plan.filter { $0 == .enter }.count == 1)
            // Esc then a pause long enough that Esc + Ctrl-C is not read as Alt-Ctrl-C.
            let esc = plan.firstIndex(of: .escape)!, ctrlC = plan.firstIndex(of: .interrupt)!
            #expect(esc < ctrlC)
            #expect(plan[esc + 1] == .pause(0.25))
            // Every keystroke that could leave the prompt (Ctrl-C) is followed by a re-check before typing.
            let firstChar = plan.firstIndex { if case .character = $0 { true } else { false } }!
            #expect(plan[ctrlC..<firstChar].contains(.verify))
        }
    }

    @Test func logLineHasOnlyCommandFrontmostAndDecision() {
        let line = commandLogLine(.model, frontmost: "com.apple.Terminal", decision: "sent", now: Date(timeIntervalSince1970: 0))
        #expect(line == "1970-01-01T00:00:00Z command=/model front=com.apple.Terminal decision=sent\n")
        #expect(commandLogLine(.model, frontmost: nil, decision: "refused:not-a-terminal", now: Date(timeIntervalSince1970: 0))
            .contains("front=none decision=refused:not-a-terminal"))
        #expect(!commandLogLine(.model, frontmost: "evil app\nx=y", decision: "d", now: Date()).contains("\nx"))
    }

    @Test func ttyValidation() {
        #expect(isValidTTY("/dev/ttys004"))
        #expect(!isValidTTY("/dev/ttys"))
        #expect(!isValidTTY("/dev/ttys004; rm"))
        #expect(!isValidTTY("missing value"))
        #expect(!isValidTTY("/dev/console"))
    }
}

@Suite struct TabDetectionTests {
    @Test func findsForegroundClaudeWithHookSession() {
        #expect(foregroundClaudeSession(tabWithClaude, sessions: [idleSession], isAlive: { _ in true }) == idleSession)
    }

    @Test func plainShellHasNoSession() {
        let shell = [TTYProcess(pid: 400, processGroup: 400, foregroundGroup: 400, looksLikeClaude: false)]
        #expect(foregroundClaudeSession(shell, sessions: [idleSession], isAlive: { _ in true }) == nil)
    }

    @Test func suspendedClaudeIsNotForeground() {
        // Ctrl-Z: Claude still on the tty, but the shell owns the foreground.
        let tab = [TTYProcess(pid: 400, processGroup: 400, foregroundGroup: 400, looksLikeClaude: false),
                   TTYProcess(pid: claudePID, processGroup: 500, foregroundGroup: 400, looksLikeClaude: true)]
        #expect(foregroundClaudeSession(tab, sessions: [idleSession], isAlive: { _ in true }) == nil)
    }

    @Test func needsHookSessionNameAndLiveProcess() {
        #expect(foregroundClaudeSession(tabWithClaude, sessions: [], isAlive: { _ in true }) == nil)
        let otherTab = SessionState(session: "s2", phase: .idle, updated: 1, pid: 777)
        #expect(foregroundClaudeSession(tabWithClaude, sessions: [otherTab], isAlive: { _ in true }) == nil)
        let reused = [TTYProcess(pid: claudePID, processGroup: 500, foregroundGroup: 500, looksLikeClaude: false)]
        #expect(foregroundClaudeSession(reused, sessions: [idleSession], isAlive: { _ in true }) == nil)
        #expect(foregroundClaudeSession(tabWithClaude, sessions: [idleSession], isAlive: { _ in false }) == nil)
        let noPid = SessionState(session: "s3", phase: .idle, updated: 1)
        #expect(foregroundClaudeSession(tabWithClaude, sessions: [noPid], isAlive: { _ in true }) == nil)
    }
}

@Suite struct GateTests {
    @Test func modelSendsToTerminalTabOnOneTap() {
        #expect(Tapper().press(.model, context: ctx(), now: 100) == .send(terminalTarget))
        let gate = Tapper()
        #expect(gate.press(.model, context: ctx(front: "com.googlecode.iterm2"), now: 100)
            == .send(Target(terminal: .iTerm2, claudePID: claudePID)))
    }

    @Test func otherAppsAndMissingFactsDoNothing() {
        let cases: [(PressContext, Refusal)] = [
            (ctx(front: "com.apple.Safari"), .notTerminal),
            (ctx(front: "com.microsoft.VSCode"), .notTerminal),
            (ctx(front: nil), .notTerminal),
            (ctx(trusted: false), .noAccessibility),
            (ctx(automation: .notDetermined), .noAutomation),
            (ctx(automation: .denied), .noAutomation),
            (ctx(automation: .unknown), .noAutomation),
            (ctx(tab: nil), .tabUnknown),
            (ctx(tab: []), .noClaude),
            (ctx(sessions: []), .noClaude),
            (ctx(sinceKey: 0.3), .userTyping),
        ]
        for (context, reason) in cases {
            for command in SlashCommand.allCases {
                let gate = Tapper()
                #expect(gate.press(command, context: context, now: 100) == .refuse(reason))
                // A second tap does not get through either.
                #expect(gate.press(command, context: context, now: 101) == .refuse(reason))
            }
        }
    }

    @Test func onlyAnIdleSessionReceivesKeys() {
        for phase in [Phase.thinking, .running, .waiting] {
            let busy = SessionState(session: "s1", phase: phase, tool: "Bash", updated: 1, pid: claudePID)
            let gate = Tapper()
            #expect(gate.press(.model, context: ctx(sessions: [busy]), now: 100) == .refuse(.busy))
        }
    }

    @Test func backgroundSubagentsAllowButTheirPermissionDialogBlocks() {
        let background = SessionState(session: "s1", phase: .idle, updated: 1, pid: claudePID, agents: ["a": 1])
        #expect(Tapper().press(.model, context: ctx(sessions: [background]), now: 100) == .send(terminalTarget))
        var asking = background
        asking.waitingAgent = "a"
        #expect(Tapper().press(.model, context: ctx(sessions: [asking]), now: 100) == .refuse(.busy))
    }

    @Test func sendsAreSpacedSoCtrlCNeverDoubles() {
        let gate = Tapper()
        #expect(gate.press(.model, context: ctx(), now: 100) == .send(terminalTarget))
        #expect(gate.press(.model, context: ctx(), now: 101) == .refuse(.tooSoon))
        #expect(gate.press(.model, context: ctx(), now: 102.6) == .send(terminalTarget))
    }

    @Test func recheckCatchesEveryChangeBeforeKeys() {
        #expect(recheck(ctx(), expected: terminalTarget) == nil)
        #expect(recheck(ctx(front: "com.apple.finder"), expected: terminalTarget) == .notTerminal)
        #expect(recheck(ctx(tab: [TTYProcess(pid: 400, processGroup: 400, foregroundGroup: 400, looksLikeClaude: false)]),
                        expected: terminalTarget) == .noClaude)  // Claude exited or another tab
        let thinking = SessionState(session: "s1", phase: .thinking, updated: 2, pid: claudePID)
        #expect(recheck(ctx(sessions: [thinking]), expected: terminalTarget) == .busy)
        #expect(recheck(ctx(front: "com.googlecode.iterm2"), expected: terminalTarget) == .targetChanged)
    }
}
