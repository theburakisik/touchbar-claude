# Known limits

## Platform

- **Private API.** Keeping the Touch Bar while a terminal or the Claude desktop app is in front (our app
  never is) needs Apple's private "system modal" Touch Bar API. Apple does not document it and can change or remove it in any macOS update. The
  app looks every private call up at runtime and skips it when missing, so the likely failure is "no
  bar", not a crash. For the same reason the app can never be on the Mac App Store.
- **Touch Bar only.** The app needs a MacBook Pro with a Touch Bar. On any other Mac use
  [mod/agent-strip](../mod/agent-strip/README.md), which shows the agents above the chatbox instead.
- **Tested on one machine.** MacBook Pro 13-inch M2 (2022, `Mac14,7`), macOS 26.6.2, Claude Code 2.1.332,
  Claude desktop app 6.28899.6. Intel Touch Bar Macs and other macOS versions have not been tested.
- **Ad-hoc signing.** A plain `make app` signs the app ad hoc. macOS ties the Accessibility grant to that
  exact build, so after every rebuild the grant has to be given again (see the README, Permissions).

## What Claude Code tells hooks

- **Esc is invisible.** No hook fires when you press Esc to interrupt a turn or to deny a permission
  prompt. The Clawd keeps moving (or stays yellow) until your next prompt, Claude Code's idle
  notification (about 60 s later, when it sends one) or 30 minutes without any event.
- **Approving a prompt** fires no hook until the approved tool finishes, so the Clawd stays yellow while
  that tool runs.
- **A sub-agent that ends without `SubagentStop`** keeps its Clawd until the next `Stop`, the idle
  notification or 10 minutes of silence.
- **Not tried for real:** a background sub-agent outliving `Stop`, and whether a sub-agent's permission
  prompt always carries its `agent_id`. Several sub-agents have been tested with fake state and single hook
  calls only.

## Usage numbers

- **Only after the first reply.** Claude Code sends context and limit numbers only after the first
  response of a session. Before that the strip shows "—".
- **Limit bars are for claude.ai subscribers.** API key users get no `rate_limits`, so 5 HOURS and WEEK stay
  "—".
- **The Claude desktop app has no status line.** Its sessions only get usage numbers through
  `mod/touchbar-usage`. Without the mod the Clawds still work (hooks fire there) but the strip shows "—".
- **The bar follows your last prompt,** not the window on screen. The app cannot see which terminal tab
  or desktop conversation you are looking at.

## When the panel shows

- **It follows the front app, not the front tab.** Any Terminal or iTerm2 window shows the panel, also a
  tab that does not run Claude Code. Following the tab would need polling (switching tabs inside a
  terminal sends no notification) and an AppleScript query with the Automation permission on every check;
  the app-level rule needs neither and cannot flicker while you type.
- **Only three apps by default:** Terminal, iTerm2 and the Claude desktop app. Claude Code in another
  terminal or an editor (Ghostty, Warp, VS Code, ...) needs `defaults write dev.touchbar-claude ShowInApps
  -array <bundle id>`; otherwise the panel steps aside there and only the Clawd in the Control Strip stays.
- **The close box hides it until the next switch.** After X the panel stays hidden while that app stays in
  front; the next time a Claude app comes to the front (or the Mac wakes) it returns. Tapping the Clawd in
  the Control Strip shows it in any app until the next app switch.
- **Short delay.** The decision waits 0.12 s after an app switch, so a burst of switches ends in one change.

## /model button

- The terminal path needs Accessibility and Automation, an idle session and the hooks installed. iTerm2 has
  the code path but has not been tested.
- "Idle" is what the hooks last reported. If a hook event is missed or fails, the state can be stale; a
  stale idle state would let a tap send its keys while a turn runs, and the first key, Esc, interrupts it.
- `--debug-presses` is for testing only: an app started with it accepts `touchbar-claude --debug-press model`
  (and `--debug-bar`) from any process of yours. `make app`, `open` and Login Items never pass it.
- The desktop path needs the Code tab, the main window and the app's default shortcuts. Whether ⌘⇧I opens
  the menu while focus is outside the prompt box (sidebar, terminal pane) has not been checked on every
  layout; if nothing opens, click into the prompt box once.

## Touch Bar and chatbox strip may disagree on colours

The Touch Bar and [mod/agent-strip](../mod/agent-strip/README.md) use the same palette and the same rule
for giving each sub-agent a colour, but they keep no shared state. The mod counts every agent the mod API
lists (including a finished one that lingers as idle), the hook frees a colour at `SubagentStop`, and the
two may see agents start in a different order. So the same agent can have different colours in the two
places.

## Not verified on the device

- Reduce Motion on the real Touch Bar (unit tested only).
- Stepping aside and coming back on a real app switch made by hand. The dismiss and present path was
  tested on the device with simulated switches (`--debug-front`); the decisions are unit tested.
- Tapping the bar's own close box and bringing the bar back from the Control Strip by hand (the close box
  cannot be tapped programmatically; minimize and dismiss were tested).
