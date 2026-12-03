import Foundation
import Testing
@testable import TouchBarClaudeCore

private let readyFacts = DesktopFacts(codeTabSelected: true, mainWindowFocused: true, customShortcuts: false, shortcutKey: physicalKeyI)

private func desktopCtx(front: String? = claudeDesktopBundleID, trusted: Bool = true, facts: DesktopFacts? = readyFacts,
                        sinceKey: Double = 60) -> PressContext {
    // No terminal facts at all: the desktop path must not need them.
    PressContext(frontmostBundleID: front, accessibilityTrusted: trusted, automation: .unknown, tabProcesses: nil,
                 sessions: [], secondsSinceUserKey: sinceKey, isAlive: { _ in false }, desktop: facts)
}

private final class Tapper {
    var gate = CommandGate()
    func press(_ context: PressContext, now: Double) -> Decision { gate.press(.model, context: context, now: now) }
}

/// The real Go menu of Claude 6.28899.6 as read through the accessibility API (separators have no title).
private let goMenu = [
    MenuItemFact(title: "Back", marked: false), MenuItemFact(title: "Forward", marked: false), MenuItemFact(title: nil, marked: false),
    MenuItemFact(title: "Claude", marked: false), MenuItemFact(title: "Code", marked: true), MenuItemFact(title: nil, marked: false),
    MenuItemFact(title: "Previous Session", marked: false), MenuItemFact(title: "Next Session", marked: false),
]
private let windowMenu = [MenuItemFact(title: "Minimize", marked: false), MenuItemFact(title: "Claude", marked: true)]

@Suite struct DesktopGateTests {
    @Test func opensTheModelMenuWithTheShortcutOnly() {
        #expect(Tapper().press(desktopCtx(), now: 100) == .openModelMenu(key: physicalKeyI))
        #expect(Decision.openModelMenu(key: physicalKeyI).logText == "send-shortcut")
    }

    @Test func planIsOneRecheckThenCommandShiftAndNothingElse() {
        let plan = desktopKeyPlan(key: physicalKeyI)
        #expect(plan == [.verify, .commandShift(physicalKeyI)])
        // Esc stops a running turn in the desktop app; Ctrl-C, text and Enter could touch the draft.
        for stroke in plan {
            switch stroke {
            case .escape, .interrupt, .character, .enter: Issue.record("desktop plan must not contain \(stroke)")
            default: break
            }
        }
    }

    @Test func everyMissingOrWrongFactRefuses() {
        func facts(_ change: (inout DesktopFacts) -> Void) -> DesktopFacts { var f = readyFacts; change(&f); return f }
        let cases: [(PressContext, Refusal)] = [
            (desktopCtx(trusted: false), .noAccessibility),
            (desktopCtx(facts: nil), .desktopUnknown),
            (desktopCtx(facts: facts { $0.codeTabSelected = nil }), .menuUnreadable),
            (desktopCtx(facts: facts { $0.axNotReady = true }), .axNotReady),
            (desktopCtx(facts: facts { $0.focusAgrees = false }), .focusUnknown),
            (desktopCtx(facts: facts { $0.codeTabSelected = false }), .notCodeTab),
            (desktopCtx(facts: facts { $0.mainWindowFocused = false }), .notMainWindow),
            (desktopCtx(facts: facts { $0.mainWindowFocused = nil }), .notMainWindow),
            (desktopCtx(facts: facts { $0.customShortcuts = nil }), .configUnreadable),
            (desktopCtx(facts: facts { $0.customShortcuts = true }), .customShortcuts),
            (desktopCtx(facts: facts { $0.shortcutKey = nil }), .noShortcutKey),
            (desktopCtx(sinceKey: 0.3), .userTyping),
        ]
        for (context, reason) in cases {
            let gate = Tapper()
            #expect(gate.press(context, now: 100) == .refuse(reason))
            #expect(gate.press(context, now: 101) == .refuse(reason))
        }
    }

    @Test func otherAppsStillDoNothing() {
        // Desktop facts never make another app eligible (e.g. a stale read), and a similar id is not Claude.
        for front in ["com.apple.Safari", "com.anthropic.claudefordesktop.helper", "com.anthropic.claude", nil] {
            #expect(Tapper().press(desktopCtx(front: front), now: 100) == .refuse(.notTerminal))
        }
    }

    @Test func sendsAreSpaced() {
        let gate = Tapper()
        #expect(gate.press(desktopCtx(), now: 100) == .openModelMenu(key: physicalKeyI))
        #expect(gate.press(desktopCtx(), now: 101) == .refuse(.tooSoon))
        #expect(gate.press(desktopCtx(), now: 102.6) == .openModelMenu(key: physicalKeyI))
    }

    @Test func recheckBeforeTheKey() {
        #expect(recheckDesktop(desktopCtx(), expectedKey: physicalKeyI) == nil)
        #expect(recheckDesktop(desktopCtx(front: "com.apple.Terminal"), expectedKey: physicalKeyI) == .notTerminal)
        var chat = readyFacts
        chat.codeTabSelected = false
        #expect(recheckDesktop(desktopCtx(facts: chat), expectedKey: physicalKeyI) == .notCodeTab)
        var sheet = readyFacts
        sheet.mainWindowFocused = false
        #expect(recheckDesktop(desktopCtx(facts: sheet), expectedKey: physicalKeyI) == .notMainWindow)
        #expect(recheckDesktop(desktopCtx(), expectedKey: 39) == .targetChanged)  // layout switched meanwhile
    }
}

@Suite struct DesktopLogTests {
    @Test func detailKeepsOnlyContentFreeNotes() {
        let line = commandLogLine(.model, frontmost: claudeDesktopBundleID, decision: "refused:menu-unreadable",
                                  now: Date(timeIntervalSince1970: 0), detail: ["menubar=ax-25211", "config=err257"])
        #expect(line == "1970-01-01T00:00:00Z command=/model front=com.anthropic.claudefordesktop "
                + "decision=refused:menu-unreadable detail=menubar=ax-25211,config=err257\n")
        // No detail: the line stays exactly as before.
        #expect(!commandLogLine(.model, frontmost: nil, decision: "sent", now: Date()).contains("detail"))
        // Titles or paths never get through as written (spaces, slashes, dots, newlines, non-ASCII dropped).
        let odd = commandLogLine(.model, frontmost: nil, decision: "d", now: Date(), detail: ["Code tab /tmp/x.json\nx"])
        let detail = odd.components(separatedBy: " detail=").last ?? ""
        #expect(odd.filter { $0 == "\n" }.count == 1)
        #expect(!detail.dropLast().contains { " /.".contains($0) || !$0.isASCII })
    }
}

@Suite struct DesktopFactsTests {
    @Test func codeTabFromGoMenu() {
        #expect(codeTabSelected(menus: [windowMenu, goMenu]) == true)
        var chat = goMenu
        chat[3].marked = true
        chat[4].marked = false
        #expect(codeTabSelected(menus: [chat]) == false)
        // Window > "Claude" (checked window name) alone is not the tab switch.
        #expect(codeTabSelected(menus: [windowMenu]) == nil)
        #expect(codeTabSelected(menus: []) == nil)
        // "Code" without "Claude" right before it (other version or language): unknown.
        #expect(codeTabSelected(menus: [[MenuItemFact(title: "Code", marked: true)]]) == nil)
    }

    @Test func onlyTheMainWindowWithoutSheet() {
        #expect(isMainClaudeWindow(WindowFact(subrole: "AXStandardWindow", title: "Claude", hasSheet: false)) == true)
        #expect(isMainClaudeWindow(WindowFact(subrole: "AXStandardWindow", title: "Claude", hasSheet: true)) == false)
        #expect(isMainClaudeWindow(WindowFact(subrole: "AXDialog", title: "Claude", hasSheet: false)) == false)
        #expect(isMainClaudeWindow(WindowFact(subrole: "AXStandardWindow", title: "Settings", hasSheet: false)) == false)
        #expect(isMainClaudeWindow(nil) == nil)
    }

    @Test func customShortcutsFromConfig() {
        func json(_ s: String) -> Data { Data(s.utf8) }
        #expect(customShortcutsSet(configJSON: nil) == false)  // no file: defaults
        #expect(customShortcutsSet(configJSON: json(#"{"preferences":{"epitaxyPrefs":{"starred":[]}}}"#)) == false)
        #expect(customShortcutsSet(configJSON: json(#"{"preferences":{"customShortcutsLatched":true}}"#)) == false)
        #expect(customShortcutsSet(configJSON: json(#"{}"#)) == false)
        #expect(customShortcutsSet(configJSON: json(#"{"preferences":{"epitaxyPrefs":{"customShortcuts":{}}}}"#)) == false)
        #expect(customShortcutsSet(configJSON: json(#"{"preferences":{"epitaxyPrefs":{"customShortcuts":null}}}"#)) == false)
        #expect(customShortcutsSet(configJSON:
            json(#"{"preferences":{"epitaxyPrefs":{"customShortcuts":{"openModelMenu":"cmd+shift+o"}}}}"#)) == true)
        #expect(customShortcutsSet(configJSON: json(#"{"preferences":{"epitaxyPrefs":{"customShortcuts":"x"}}}"#)) == true)
        #expect(customShortcutsSet(configJSON: Data()) == nil)  // exists but unreadable
        #expect(customShortcutsSet(configJSON: json("{not json")) == nil)
        #expect(customShortcutsSet(configJSON: json("[]")) == nil)
    }

    @Test func shortcutKeyPerLayout() {
        #expect(modelMenuKey(charOnKeyI: "i", keyTypingI: physicalKeyI) == physicalKeyI)  // US, ABC
        #expect(modelMenuKey(charOnKeyI: "ı", keyTypingI: 39) == physicalKeyI)  // Turkish Q: "i" sits on the quote key
        #expect(modelMenuKey(charOnKeyI: "ш", keyTypingI: nil) == physicalKeyI)  // Russian
        #expect(modelMenuKey(charOnKeyI: "c", keyTypingI: 5) == 5)  // Dvorak: the key that types "i"
        #expect(modelMenuKey(charOnKeyI: "c", keyTypingI: nil) == nil)
        #expect(modelMenuKey(charOnKeyI: nil, keyTypingI: nil) == nil)
        #expect(modelMenuKey(charOnKeyI: "1", keyTypingI: nil) == nil)
    }
}
