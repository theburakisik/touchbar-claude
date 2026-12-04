import Testing
@testable import TouchBarClaudeCore

// The panel steps aside in other apps and comes back in Claude apps, without polling and without a tap.

private let terminal = "com.apple.Terminal"
private let iterm = "com.googlecode.iterm2"
private let desktop = "com.anthropic.claudefordesktop"
private let chrome = "com.google.Chrome"
private let finder = "com.apple.finder"
private let own = "dev.touchbar-claude"

private func presence(_ settings: PanelSettings = .init(), state: PanelState) -> PanelPresence {
    PanelPresence(settings: settings, ownBundleID: own, state: state)
}

@Suite struct PanelDecisionTests {
    @Test func claudeSurfacesAreTheDesktopAppAndBothTerminals() {
        #expect(claudeSurfaceBundleIDs == [terminal, iterm, desktop])
        let settings = PanelSettings()
        for id in [terminal, iterm, desktop] { #expect(settings.isClaudeSurface(id)) }
        for id in [chrome, finder, own, "", "com.apple.terminal", "com.anthropic.claude"] { #expect(!settings.isClaudeSurface(id)) }
    }

    @Test func everyFrontAppAndStateCombination() {
        let s = PanelSettings()
        // (front, state) -> action
        let table: [(String?, PanelState, PanelAction)] = [
            (terminal, .shown, .none), (terminal, .steppedAside, .present), (terminal, .closed, .present),
            (iterm, .steppedAside, .present), (desktop, .steppedAside, .present), (desktop, .shown, .none),
            (chrome, .shown, .stepAside), (chrome, .steppedAside, .none), (chrome, .closed, .stepAside),
            (finder, .shown, .stepAside),
            // Unknown or our own app: no change in any state.
            (nil, .shown, .none), (nil, .steppedAside, .none), (nil, .closed, .none),
            ("", .shown, .none), (own, .shown, .none), (own, .steppedAside, .none),
        ]
        for (front, state, expected) in table {
            #expect(panelAction(front: front, ownBundleID: own, settings: s, state: state) == expected,
                    "front \(front ?? "nil") state \(state)")
        }
    }

    @Test func alwaysShowNeverActsOnAppSwitches() {
        let s = PanelSettings(alwaysShow: true)
        for front in [terminal, chrome, desktop, nil] {
            for state in [PanelState.shown, .steppedAside, .closed] {
                #expect(panelAction(front: front, ownBundleID: own, settings: s, state: state) == .none)
            }
        }
    }

    @Test func extraAppsCountAsClaudeSurfaces() {
        let s = PanelSettings(extraApps: ["com.mitchellh.ghostty"])
        #expect(panelAction(front: "com.mitchellh.ghostty", ownBundleID: own, settings: s, state: .steppedAside) == .present)
        #expect(panelAction(front: chrome, ownBundleID: own, settings: s, state: .shown) == .stepAside)
    }

    @Test func settingsFromFlagAndDefaults() {
        #expect(PanelSettings(arguments: ["app"], alwaysShowDefault: false, showInAppsDefault: nil) == PanelSettings())
        #expect(PanelSettings(arguments: ["app", "--always-show"], alwaysShowDefault: false, showInAppsDefault: nil).alwaysShow)
        #expect(PanelSettings(arguments: ["app"], alwaysShowDefault: true, showInAppsDefault: nil).alwaysShow)
        #expect(!PanelSettings(arguments: ["app", "--debug"], alwaysShowDefault: false, showInAppsDefault: nil).alwaysShow)
        let extra = PanelSettings(arguments: [], alwaysShowDefault: false, showInAppsDefault: [" com.mitchellh.ghostty ", "", "  "])
        #expect(extra.extraApps == ["com.mitchellh.ghostty"])
    }
}

@Suite struct PanelStateMachineTests {
    @Test func launchInClaudeAppShows() {
        var p = presence(state: .steppedAside)
        #expect(p.launch(front: terminal) == .present)
        #expect(p.state == .shown)
    }

    @Test func launchWhileAnotherAppIsInFrontOnlyKeepsTheTray() {
        var p = presence(state: .steppedAside)
        #expect(p.launch(front: chrome) == .stepAside)
        #expect(p.state == .steppedAside)
        // Coming to a Claude app later brings it up without a tap.
        #expect(p.frontChanged(desktop) == .present)
        #expect(p.state == .shown)
    }

    @Test func launchWithUnknownFrontShowsLikeBefore() {
        for front in [nil, "", own] {
            var p = presence(state: .steppedAside)
            #expect(p.launch(front: front) == .present)
        }
    }

    @Test func launchWithAlwaysShowShowsInAnyApp() {
        var p = presence(PanelSettings(alwaysShow: true), state: .steppedAside)
        #expect(p.launch(front: chrome) == .present)
        #expect(p.frontChanged(finder) == .none)
        #expect(p.state == .shown)
    }

    @Test func altTabRoundTrip() {
        var p = presence(state: .shown)
        #expect(p.frontChanged(chrome) == .stepAside)
        #expect(p.frontChanged(finder) == .none)  // still aside, no second dismiss
        #expect(p.frontChanged(terminal) == .present)
        #expect(p.frontChanged(desktop) == .none)  // between Claude apps: stays up, no flicker
        #expect(p.frontChanged(iterm) == .none)
        #expect(p.state == .shown)
    }

    @Test func intentionalDismissIsNotTakenForTheCloseBox() {
        var p = presence(state: .shown)
        #expect(p.frontChanged(chrome) == .stepAside)
        // The observation reports the bar hidden after our own dismiss.
        let changed = p.barVisibility(false)
        #expect(!changed)
        #expect(p.state == .steppedAside)
        #expect(!p.mayRepresent)
    }

    @Test func closeBoxHidesUntilTheNextSwitchToAClaudeApp() {
        var p = presence(state: .shown)
        let closed = p.barVisibility(false)
        #expect(closed)
        #expect(p.state == .closed)
        #expect(!p.mayRepresent)  // a layout change must not bring it back
        #expect(p.frontChanged(terminal) == .present)
        let reopened = p.barVisibility(true)
        #expect(!reopened)  // already .shown after the present
        #expect(p.state == .shown)
    }

    @Test func closedThenOtherAppStepsAside() {
        var p = presence(state: .shown)
        p.barVisibility(false)
        #expect(p.frontChanged(chrome) == .stepAside)
        #expect(p.state == .steppedAside)
        #expect(p.frontChanged(terminal) == .present)
    }

    @Test func trayTapBringsItBackInAnyAppUntilTheNextSwitch() {
        var p = presence(state: .shown)
        _ = p.frontChanged(chrome)
        #expect(p.trayTapped() == .present)
        #expect(p.state == .shown)
        #expect(p.frontChanged(chrome) == .stepAside)  // e.g. a second Chrome window activates Chrome again
        _ = p.trayTapped()
        #expect(p.frontChanged(terminal) == .none)  // already up
        #expect(p.state == .shown)
    }

    @Test func lateVisibleAfterSteppingAsideCannotKeepThePanelOverAnotherApp() {
        var p = presence(state: .closed)
        #expect(p.frontChanged(terminal) == .present)
        // A stale "hidden" from before the present arrives, then a switch to Chrome, then the "visible".
        p.barVisibility(false)
        #expect(p.state == .closed)
        #expect(p.frontChanged(chrome) == .stepAside)
        p.barVisibility(true)
        #expect(p.state == .shown)
        // The next decision corrects it; the app also re-reads isVisible when the observation fires.
        #expect(p.frontChanged(chrome) == .stepAside)
    }

    @Test func burstEndsInOneDecisionForTheLastApp() {
        // The app debounces and only applies the last front app of a burst; the state machine alone also
        // never dismisses or presents twice in a row.
        var p = presence(state: .shown)
        let burst = [chrome, finder, chrome, terminal, chrome, finder]
        let actions = burst.map { p.frontChanged($0) }
        #expect(actions == [.stepAside, .none, .none, .present, .stepAside, .none])
        var debounced = presence(state: .shown)
        #expect(debounced.frontChanged(burst.last) == .stepAside)
        #expect(debounced.state == p.state)
    }

    @Test func ownActivationAndUnknownChangeNothing() {
        for state in [PanelState.shown, .steppedAside, .closed] {
            var p = presence(state: state)
            #expect(p.frontChanged(own) == .none)
            #expect(p.frontChanged(nil) == .none)
            #expect(p.state == state)
        }
    }
}
