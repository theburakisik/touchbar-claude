# How it works

touchbar-claude has four parts. None of them talks to the network.

| Part | What it is | Where it runs |
| --- | --- | --- |
| `touchbar-claude` | The app (`build/TouchBarClaude.app`): draws the Touch Bar and handles the /model button | A background app (no Dock icon) |
| `touchbar-claude-hook` | A small command line tool: Claude Code hook, status line wrapper and installer | Started by Claude Code for each hook event and status line refresh |
| `mod/touchbar-usage` | A Claude Code mod that writes the same usage numbers the status line gives | Inside Claude Code (needed for the Claude desktop app, which has no status line) |
| `mod/agent-strip` | An independent mod: animated agents above the chatbox | Inside Claude Code; works on any Mac, Touch Bar or not |

```
Claude Code ── hook events ──────► touchbar-claude-hook ──► sessions/<id>.json ─┐
            ── status line JSON ─► touchbar-claude-hook ──► usage/<id>.json ────┤
Claude desktop app ── mod API ───► mod/touchbar-usage ────► usage/<id>.json ────┤
                                                                                ▼
                                      touchbar-claude (reads every 0.25 s) ──► Touch Bar
```

## State files

All under `~/Library/Application Support/TouchBarClaude/` (or `$TOUCHBAR_CLAUDE_STATE_DIR`). The hook and
the usage mod create that folder and its `sessions` and `usage` folders with mode 0700 (a folder that
already exists keeps its mode; the README's install step sets `TouchBarClaude` to 0700 after making
`bin` in it):

- `sessions/<session id>.json`: one per Claude Code session, written by the hook. Holds the phase (idle,
  thinking, running, waiting), the short tool name, the Claude process id, times, opaque sub-agent ids
  with when each was last heard from, and each sub-agent's colour slot. No prompts, no commands, no file
  paths, no tool input or output.
- `usage/<session id>.json`: written by the status line wrapper or the usage mod. Model display name,
  effort level, context tokens used and window size, the 5-hour and weekly limit percentages with their
  reset times, and the project folder's last path component (only the name, never the full path).
- `sessions/.lock`: an empty file the hook locks so parallel hook calls do not overwrite each other.

Every file is written to a temporary name and renamed, so a reader never sees half a file. The hook
deletes the files of sessions whose Claude process has ended, or that have not changed for 24 hours
(session files at the next `SessionStart` or `SessionEnd`, usage files at the next status line refresh).
The app ignores files that are not valid JSON, are not regular files or are larger than 256 KB.

The app also writes `~/Library/Logs/TouchBarClaude/commands.log` (one line per /model press, see
[Troubleshooting](../README.md#troubleshooting)). It creates the `TouchBarClaude` logs folder with mode
0700 and the log with 0600. The hook's optional debug log (`$TOUCHBAR_CLAUDE_DEBUG_LOG`) is made 0600 too.

## Which session the bar shows

You may have several Claude Code sessions open. The bar describes the live session in which you sent a
prompt most recently (sub-agent activity and status line refreshes never count). Two exceptions:

- A permission prompt in any session turns the main Clawd yellow, because it needs you.
- The 5-hour and weekly limits are account wide, so they come from the newest reading of any live session.

The app cannot see which terminal tab or desktop conversation is on screen.

## Where each number comes from

No number is invented. A value that has no documented source yet is drawn as "—".

| On the bar | Source |
| --- | --- |
| MODEL, effort | Status line `model.display_name`, `effort.level` (mod: `$.session.model()` and the effort of the last Stop) |
| CONTEXT | Status line `context_window.current_usage` (input + cache creation + cache read) over `context_window.context_window_size`. Empty before the first reply and right after `/compact` |
| 5 HOURS, WEEK | Status line `rate_limits.five_hour` / `seven_day`: percent used (rounded down) and the countdown to `resets_at`. Only for claude.ai subscribers, only after the first reply. A window past its reset time is dropped |
| PROJECT | Last path component of `workspace.project_dir` |
| Clawd colours | Hook events: `UserPromptSubmit`, `PreToolUse`, `PermissionRequest`, `Stop`, `SubagentStart`, `SubagentStop` and others (see `HookInstaller.events`) |

Status line fields: <https://code.claude.com/docs/en/statusline#available-data>.
Hook events: <https://code.claude.com/docs/en/hooks>.

## Clawds and colours

- Main agent: grey when idle, coral while working, yellow while a permission prompt is open.
- Each running sub-agent gets its own small Clawd and its own colour (eight fixed colours, then generated
  ones). An agent keeps its colour while it runs; the hook stores the colour slots, so they survive an app
  restart. A sub-agent with an open permission prompt turns yellow.
- 1 to 4 sub-agents: two columns of small Clawds; 5 to 8: four; 9 or more: six columns, then "+N". The
  usage strip gets narrower by the same amount, so the /model button and the system keys never move. The
  area grows at once and shrinks only after 8 seconds with fewer agents.
- Idle Clawds stand still and use no timer. Working and waiting Clawds animate with one shared one-shot
  timer (at most 30 redraws a second, only changed cells), paused while the bar is hidden, the displays
  sleep or Reduce Motion is on. Measured CPU on an M2: about 0.6% idle, 1.4% with the main agent
  working, 3% with 8 sub-agents.

## When the panel shows

The panel belongs to the apps Claude Code runs in: Terminal, iTerm2 and the Claude desktop app (plus any
bundle id in the `ShowInApps` default). The app listens for `NSWorkspace.didActivateApplicationNotification`
(no polling) and checks the front app once at launch, after wake and after a user switch. Decisions wait
0.12 s and use the last app of a burst. The decision itself is a pure function
(`panelAction` and `PanelPresence` in `TouchBarClaudeCore`, unit tested):

| State | A Claude app comes to the front | Another app comes to the front |
| --- | --- | --- |
| shown | nothing | step aside: dismiss the bar, keep the Clawd in the Control Strip |
| stepped aside | present the bar again | nothing |
| closed (close box) | present the bar again | step aside |

Our own app or an unknown front app changes nothing. Tapping the Clawd in the Control Strip presents the
bar in any app (state: shown) until the next switch. The bar's visibility is observed: "hidden" while shown
means the close box (state: closed); after stepping aside the state is already set, so the same "hidden" is
not taken for the close box. When the number of sub-agents changes the layout, the app presents the bar
again (otherwise the system can leave the Control Strip hidden); it never does that while stepped aside or
closed. While the panel is not shown the animation timer stops and the state files are read once
a second (only the Control Strip Clawd's colour needs them). `AlwaysShow` (or `--always-show`) turns all of
this off: the bar stays up in every app as before.

## The /model button

See [safety.md](safety.md) for every check a press goes through. In short: in Terminal (or iTerm2) it
types `/model` into the front tab only when that tab runs an idle Claude Code session; in the Claude
desktop app's Code tab it presses the app's own documented shortcut ⌘⇧I (open the model menu). It never
chooses a model.

## Private API

A normal app only gets the Touch Bar while it is the front app. touchbar-claude is a background app that
keeps the bar all the time, which needs the private "system modal" Touch Bar API
(`+[NSTouchBar presentSystemModalTouchBar:systemTrayItemIdentifier:]` and friends, and
`DFRElementSetControlStripPresenceForIdentifier` from the private DFRFoundation framework). Each call is
looked up at runtime and becomes a no-op if it is missing, so a macOS update can make the bar disappear
but should not crash the app. The Clawd in the Control Strip brings the bar back after you close it or
while it steps aside for another app.
