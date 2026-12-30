# touchbar-claude

**A Claude Code control panel on the MacBook Pro Touch Bar.** An animated pixel Clawd for every running
agent, your model and effort, context use, 5-hour and weekly limits, the project, and a /model button.

![touchbar-claude on a MacBook Pro Touch Bar](docs/images/hero.png)

> **Unofficial.** This is a fan project. It is not affiliated with, endorsed by or supported by Anthropic.
> Clawd is Anthropic's mascot; the pixel art here is a fan rendering drawn in code, not an official asset.
> "Claude" and "Claude Code" are Anthropic's names.

No Touch Bar? The project also ships [**agent-strip**](mod/agent-strip/README.md), a Claude Code mod that
shows the same agents above the chatbox on any Mac: an animated pixel Clawd per agent in the Claude desktop
app and, in block characters, in the terminal.

![agent-strip above the chatbox in the Claude desktop app](docs/images/strip-team.png)

## Windows

The Touch Bar app is for MacBook Pro only. On Windows you can install **agent-strip**, the strip above the
chatbox. It is a folder you copy, not a package: there is nothing to find in npm, winget or a plugin store.
Tested in the terminal on Windows 11; not yet in the Windows desktop app.

```powershell
git clone https://github.com/theburakisik/touchbar-claude
New-Item -ItemType Directory -Force "$HOME\.claude\skills" | Out-Null
Copy-Item -Recurse touchbar-claude\mod\agent-strip "$HOME\.claude\skills\"
```

Then start a new conversation (or run `/reload-plugins`).

## Contents

- [Features](#features)
- [Requirements](#requirements)
- [Install](#install)
- [Permissions](#permissions)
- [Privacy](#privacy)
- [Uninstall](#uninstall)
- [How it works](#how-it-works)
- [Known limits](#known-limits)
- [Troubleshooting](#troubleshooting)
- [For AI coding agents](#for-ai-coding-agents)
- [Contributing](#contributing)
- [License](#license)

## Features

![Clawds animating on the Touch Bar](docs/images/touchbar-animation.gif)

- **One Clawd per agent.** The main agent is grey when idle and coral while it works. Every running
  sub-agent gets its own small Clawd in its own colour. Any agent waiting for your permission turns
  **yellow**, in every session, so you see it from across the room.
- **Usage strip.** MODEL (with effort level), CONTEXT used of the window, **5 HOURS** and **WEEK** limit
  use with the time left until each resets, and PROJECT. Bars turn orange at 70% and red at 90%.
- **/model button.** Opens Claude Code's model picker and never chooses a model for you. In the Claude
  desktop app it presses the app's own shortcut ⌘⇧I and leaves your draft alone. In Terminal it runs only
  when the hooks report the tab's Claude Code session as idle (a missed hook event could leave that state
  stale); it clears the input line first (your draft comes back with ↑), then types `/model`. See
  [docs/safety.md](docs/safety.md).
- **Works with the terminal and the Claude desktop app.** Hooks feed the Clawds in both. Usage numbers come
  from the status line in the terminal and from a small mod in the desktop app, which has no status line.
- **Steps aside when you leave Claude.** The panel shows while Terminal, iTerm2 or the Claude desktop app
  is in front. Switch to any other app (Chrome, say) and that app's own Touch Bar comes back; switch back
  and the panel returns by itself. The Clawd in the Control Strip brings it up in any app with one tap.
  Want it always on? See [Start the app](#2-start-the-app).
- **Light.** Idle Clawds stand still with no timer; animation pauses when the bar is hidden or the screen
  sleeps, and respects Reduce Motion. About 1-3% of one core while agents work (M2).
- **Private by design.** Nothing leaves your Mac. State files hold no prompts, commands or paths.

| State | Touch Bar |
| --- | --- |
| No Claude Code session | ![No session](docs/images/touchbar-no-session.png) |
| Idle | ![Idle](docs/images/touchbar-idle.png) |
| Main agent working | ![Working](docs/images/touchbar-working.png) |
| 4 sub-agents | ![4 sub-agents](docs/images/touchbar-subagents-4.png) |
| 8 sub-agents | ![8 sub-agents](docs/images/touchbar-subagents-8.png) |
| Waiting for permission | ![Waiting for permission](docs/images/touchbar-waiting.png) |

The /model button: ![/model button](docs/images/touchbar-model-button.png)

The screenshots are real Touch Bar captures (`screencapture -b`) of the app running on made-up demo data
(macOS 26.6.2, MacBook Pro M2). The animation above is drawn by the app's own drawing code
(`touchbar-claude --contact-sheet`), 15 s at real timing, with one of four sub-agents waiting for
permission.

## Requirements

| | Tested | Notes |
| --- | --- | --- |
| Mac | MacBook Pro 13-inch M2, 2022 (`Mac14,7`) with Touch Bar | Every MacBook Pro with a Touch Bar should work; Intel models are untested |
| macOS | 26.6.2 (25G83) | The package targets macOS 13 or later; only 26.6.2 has been tested |
| Build tools | Xcode Command Line Tools, Swift 6.3.2 (no full Xcode) | Swift 6.0 or later. Install with `xcode-select --install` |
| Claude Code | 2.1.332 (CLI) | Hooks and the status line fields used here are documented |
| Claude desktop app | 6.28899.6 (Code tab) | Optional |
| Mods | Claude Code 2.1.330 and 2.1.332 | Only for `mod/touchbar-usage` and `mod/agent-strip` |

Check your tools:

```sh
sw_vers -productVersion   # macOS
swift --version           # 6.0 or later
claude --version
```

## Install

About ten minutes. Every step that changes a Claude Code setting shows you the change first and only
writes with `--write`, keeping a backup.

### 1. Build and test

```sh
git clone https://github.com/theburakisik/touchbar-claude.git   # your fork or the published repository
cd touchbar-claude
make test     # optional: runs the unit tests
make app      # builds build/TouchBarClaude.app
```

### 2. Start the app

```sh
open build/TouchBarClaude.app
```

The Touch Bar now shows a grey Clawd, dashes in the strip and the /model button. A small Clawd in the
Control Strip brings the bar back if you close it. To start it at login, add `build/TouchBarClaude.app`
under System Settings › General › Login Items. To quit it: `make stop`.

The panel shows only while Terminal, iTerm2 or the Claude desktop app is in front; in other apps it steps
aside and leaves the Clawd in the Control Strip. Two settings change that (quit and reopen the app after
either):

```sh
defaults write dev.touchbar-claude AlwaysShow -bool true     # always on, in every app (the old behaviour)
defaults write dev.touchbar-claude ShowInApps -array com.mitchellh.ghostty   # also show in these apps
defaults delete dev.touchbar-claude AlwaysShow               # back to stepping aside
```

`open build/TouchBarClaude.app --args --always-show` does the same as `AlwaysShow` for one run. Find an
app's bundle id with `osascript -e 'id of app "Ghostty"'`.

### 3. Put the hook somewhere stable

Claude Code will run this binary for every hook event, so give it a fixed home outside the repository:

```sh
BIN="$HOME/Library/Application Support/TouchBarClaude/bin"
mkdir -p "$BIN"
chmod 700 "$BIN/.."    # TouchBarClaude also holds your session state: only you can read it
cp .build/release/touchbar-claude-hook "$BIN/"
HOOK="$BIN/touchbar-claude-hook"
```

`bin` itself keeps the usual 755; it sits inside the private `TouchBarClaude` folder. After pulling a new
version, run `make app` and repeat the `cp`.

### 4. Install the hooks (dry run first)

```sh
"$HOOK" install            # prints the hook entries it would add; writes nothing
"$HOOK" install --write    # merges the hooks in; keeps settings.json.bak-<time>
```

The dry run prints only what would change, one `+` or `-` line per hook entry (and the status line
command for step 5), never the rest of your settings, so it is safe to show on screen or to an agent.
`install` only adds entries; your own hooks and settings stay. Running it again changes nothing. Start a
new Claude Code session afterwards: hooks are read when a session starts.

Want to try it first without touching your settings? Run one session with only these hooks:

```sh
TRY=$(mktemp -d)    # a private temporary folder
"$HOOK" print-settings > "$TRY/touchbar-hooks.json"
claude --settings "$TRY/touchbar-hooks.json"
```

### 5. Install the status line capture (dry run first)

This feeds MODEL, CONTEXT, 5 HOURS, WEEK and PROJECT in the terminal. It wraps your existing status
line: the wrapper saves the numbers, then runs your old command with the same input, so your status line
looks exactly as before. Without an existing status line it adds one that prints nothing.

```sh
"$HOOK" install-statusline            # prints statusLine.command before and after; writes nothing
"$HOOK" install-statusline --write    # keeps settings.json.bak-<time>
```

### 6. Install the usage mod (for the Claude desktop app)

The desktop app has no status line, so this mod writes the same numbers. Copy it into your skills
folder, where Claude Code loads it in every new conversation:

```sh
mkdir -p ~/.claude/skills
cp -R mod/touchbar-usage ~/.claude/skills/
```

Or load it for a single session: `claude --plugin-dir "$PWD/mod/touchbar-usage"`. A conversation that is
already open picks it up after `/reload-plugins`. Details: [mod/touchbar-usage](mod/touchbar-usage/README.md).

### 7. Optional: the chatbox strip

[mod/agent-strip](mod/agent-strip/README.md) shows the agents above the prompt as well. Install it the same
way: `cp -R mod/agent-strip ~/.claude/skills/`.

![agent-strip with the main agent alone and the 5-hour caption and glyph](docs/images/strip-main.png)

### 8. Check

Start Claude Code and send a prompt. The Clawd turns coral; after the first reply the strip fills in.
Nothing happening? See [Troubleshooting](#troubleshooting).

## Permissions

The Clawds and the strip need no permission at all. Only the /model button does, and macOS asks the first
time you tap it.

| Permission | Asked when | Used for |
| --- | --- | --- |
| **Accessibility** | First /model tap in Terminal or the Claude desktop app | Posting the keys (to that app's process only) and reading which app and window are in front, and the desktop app's Go menu |
| **Automation › Terminal** (or iTerm2) | First /model tap in a terminal | Asking the terminal for the tty of the front tab, to check that Claude Code runs there. Not needed for the desktop app |

Turn them off any time in System Settings › Privacy & Security. The button then refuses and says why.

**Rebuilding resets the Accessibility grant.** `make app` signs the app ad hoc, and macOS ties the grant
to that exact build. After a rebuild the switch in Accessibility may still look on but no longer applies:
select TouchBarClaude, remove it with "−", tap /model again and allow it. To keep the grant across rebuilds,
sign with a real certificate:

```sh
security find-identity -v -p codesigning     # pick a name or SHA-1 hash from the list
make app SIGN="Apple Development: Your Name (XXXXXXXXXX)"
```

A self-signed code signing certificate made in Keychain Access (Certificate Assistant › Create a
Certificate…, type Code Signing) works too. Grant once more after switching; later builds with the same
`SIGN` keep it until the certificate expires.

## Privacy

- **Nothing leaves your Mac.** No network code, no analytics, no update checks.
- **What is written to disk:**
  - `~/Library/Application Support/TouchBarClaude/sessions/<session id>.json`: phase (idle, thinking,
    running, waiting), short tool name (for example `Edit`), Claude's process id, times, opaque sub-agent
    ids and their colour slots.
  - `~/Library/Application Support/TouchBarClaude/usage/<session id>.json`: model name, effort, context
    tokens, limit percentages and reset times, the project folder's **name** only.
  - `~/Library/Logs/TouchBarClaude/commands.log`: one line per /model tap: time, command, front app's
    bundle id, decision.
  - `settings.json.bak-<time>` next to your `settings.json`, when you install with `--write`. If
    `settings.json` is a symlink (a dotfiles setup), the backup lands next to the real file, perhaps
    inside your dotfiles repository: keep `*.bak-*` out of version control, since it is a full copy of
    your settings.
- **Not stored anywhere:** prompts, replies, commands, tool input or output, file paths, file contents.
- **What it reads, only in memory and only on a /model tap:** the desktop app's config file
  `~/Library/Application Support/Claude/claude_desktop_config.json` (to check you have not set custom
  shortcuts), the desktop app's menu items and window title through Accessibility (to check the Code tab
  and the main window are in front), the front terminal tab's tty through AppleScript, and the command
  line arguments of the processes in that tab (to find Claude Code). None of it is kept: `commands.log`
  gets only the line above, with reason codes filtered to letters, digits and `-=,`.
- **Readable only by you:** the `TouchBarClaude` state folder and its `sessions` and `usage` folders, and
  `~/Library/Logs/TouchBarClaude`, are created with mode 0700; `commands.log` and the hook's debug log
  (see [Troubleshooting](#troubleshooting)) with 0600. Files of ended sessions are deleted automatically.

## Uninstall

```sh
HOOK="$HOME/Library/Application Support/TouchBarClaude/bin/touchbar-claude-hook"

# 1. Take the hooks and the status line wrapper out of ~/.claude/settings.json (dry run, then write).
#    Your original status line command comes back exactly as it was.
"$HOOK" uninstall
"$HOOK" uninstall --write

# 2. Remove the mods (if installed).
rm -rf ~/.claude/skills/touchbar-usage ~/.claude/skills/agent-strip

# 3. Quit the app and delete its files.
pkill -TERM -x touchbar-claude    # same as `make stop`
rm -rf "$HOME/Library/Application Support/TouchBarClaude" "$HOME/Library/Logs/TouchBarClaude"
defaults delete dev.touchbar-claude 2>/dev/null    # the AlwaysShow / ShowInApps settings, if set

# 4. Forget its permissions.
tccutil reset Accessibility dev.touchbar-claude
tccutil reset AppleEvents dev.touchbar-claude
```

Also remove it from Login Items if you added it.

**Alternative: restore the backup.** Every `--write` saved a copy of your previous settings:

```sh
ls -lt ~/.claude/settings.json.bak-*
cp ~/.claude/settings.json.bak-<time> ~/.claude/settings.json
```

This also undoes any other change you made to `settings.json` since that backup, so prefer `uninstall`.

## How it works

```
Claude Code ── hook events ──────► touchbar-claude-hook ──► sessions/<id>.json ─┐
            ── status line JSON ─► touchbar-claude-hook ──► usage/<id>.json ────┤
Claude desktop app ── mod API ───► mod/touchbar-usage ────► usage/<id>.json ────┤
                                                                                ▼
                                      touchbar-claude (reads every 0.25 s) ──► Touch Bar
```

- `touchbar-claude-hook` runs as a Claude Code hook for each event (prompt submitted, tool started,
  permission requested, sub-agent started or stopped, turn stopped, ...) and writes one small file per
  session. It always exits 0 within 2 seconds and prints nothing, so it can never block Claude.
- As the status line it saves the documented usage fields, then runs your old status line.
- The app reads those files four times a second and shows the session you prompted last. A permission
  wait in any session wins.
- The bar stays up while a terminal or the Claude desktop app is in front, through Apple's private
  "system modal" Touch Bar API. When any other app comes to the front the app dismisses it (the system
  tells it, no polling) and presents it again when a Claude app returns.

More: [docs/how-it-works.md](docs/how-it-works.md) (where every number comes from, colours, layout) and
[docs/safety.md](docs/safety.md) (every check the /model button makes).

## Known limits

- **Private API.** The always-on bar uses an undocumented macOS API. A macOS update can break it at any
  time, and the app can never be on the App Store.
- **Esc is invisible to hooks.** After you interrupt a turn or deny a prompt with Esc, the Clawd keeps
  moving (or stays yellow) until your next prompt, Claude Code's idle notification or 30 minutes.
- **The desktop app has no status line.** Its usage numbers need `mod/touchbar-usage`; without it the
  strip shows dashes there (the Clawds still work).
- **Numbers appear after the first reply.** Claude Code sends context and limit data only after a
  session's first response.
- **Limit bars are for claude.ai subscribers.** With an API key, 5 HOURS and WEEK stay empty.
- **The bar follows your last prompt,** not the window on screen.
- **Any Terminal or iTerm2 window counts as Claude.** The panel also shows over a tab that does not run
  Claude Code; it follows the front app, not the front tab. Other terminals need `ShowInApps`.
- **Colours can differ between the Touch Bar and agent-strip.** Same palette and rule, no shared state.
- **Tested on one Mac** (M2, macOS 26.6.2). iTerm2 support is written but untested.

Full list: [docs/known-limits.md](docs/known-limits.md).

## Troubleshooting

**The panel is gone after a restart.** The app does not add itself to Login Items. Start it with
`open build/TouchBarClaude.app`, then add it under System Settings › General › Login Items › Open at Login
so it comes back by itself.

**The Touch Bar is black in screenshots or looks off.** The Touch Bar dims after about a minute without
keyboard or trackpad input; touch a key.

**Nothing changes when Claude works.** Check that the hooks are installed (`"$HOOK" install >/dev/null`
should say "already installed") and that you started a new session after installing. Session files should appear:

```sh
ls "$HOME/Library/Application Support/TouchBarClaude/sessions"
```

To see every hook call, start Claude Code with a debug log; each line is the event, the first 8
characters of the session id and the resulting state, nothing else:

```sh
LOG="$(mktemp -d)/touchbar-hook.log"; echo "$LOG"    # private folder; the log itself is made 0600
TOUCHBAR_CLAUDE_DEBUG_LOG="$LOG" claude
```

In a second terminal: `tail -f <the path printed above>`.

**The strip shows only dashes.** Normal before the first reply. In the terminal, check the status line
capture is installed (`"$HOOK" install-statusline >/dev/null` says "already installed"); in the desktop app, install
`mod/touchbar-usage`. Usage files appear in `.../TouchBarClaude/usage/`.

**See what the app is doing.** Quit it (`make stop`) and run it in a terminal; it logs to stderr:

```sh
build/TouchBarClaude.app/Contents/MacOS/touchbar-claude
```

**The /model button does nothing.** Read the message on the bar, then `~/Library/Logs/TouchBarClaude/commands.log`.
Each tap writes a line like
`2026-12-01T13:55:09Z command=/model front=com.apple.Terminal decision=send`, followed by `decision=sent`
or `decision=aborted:<reason>`.

| `decision=` | Meaning |
| --- | --- |
| `send`, then `sent` | `/model` was typed into the terminal tab |
| `send-shortcut`, then `sent` | ⌘⇧I was pressed in the Claude desktop app |
| `aborted:<reason>` | Something changed between the checks (usually focus); nothing more was sent |
| `refused:not-a-terminal` | The front app is neither Terminal, iTerm2 nor the Claude desktop app |
| `refused:no-accessibility` | Accessibility not granted (or no longer valid after a rebuild, see [Permissions](#permissions)) |
| `refused:no-automation` | Automation for the terminal not granted |
| `refused:tab-unknown` | The terminal's front tab could not be read |
| `refused:no-claude-in-tab` | No Claude Code process (with our hook) runs in the front tab |
| `refused:claude-busy` | That session is thinking, running a tool or showing a prompt |
| `refused:user-typing` | A key was pressed in the last 1.5 s; tap again |
| `refused:too-soon` | Less than 2.5 s since the last send |
| `refused:busy-sending` | The previous tap is still being sent |
| `refused:not-code-tab` | Claude desktop app is in the Chat tab (⌘⇧I means something else there) |
| `refused:not-main-window` | A settings window or sheet is in front |
| `refused:custom-shortcuts` | You changed the desktop app's keyboard shortcuts |
| `refused:no-shortcut-key` | Your keyboard layout has no key for ⌘⇧I |
| `refused:ax-not-ready` | Accessibility reports itself off although granted: quit and reopen the app |
| `refused:focus-unknown`, `menu-unreadable`, `config-unreadable`, `desktop-unreadable` | The desktop app could not be read; `detail=` names the step (only step names and error numbers) |

**After `make app` the button says "Allow it in Accessibility" again.** Expected with ad-hoc signing; see
[Permissions](#permissions).

## For AI coding agents

Instructions for an agent (such as Claude Code) asked to install this project for a human.

**Rules**

- Never change `~/.claude/settings.json` without the human's explicit approval. Always run the dry run
  first (`install`, `install-statusline`, `uninstall` without `--write`), show the human its output (the
  lines it would add or remove), and only then run the same command with `--write`.
- Do not print, `cat` or `diff` the whole `settings.json`: it can hold tokens and keys. The dry run shows
  only the hook entries and the status line command.
- Do not approve macOS permission prompts for the human; tell them what each one is for (see
  [Permissions](#permissions)).

**Step 0: which system?** On Windows, do not stop at "this is a macOS project": install only agent-strip with
the commands under [Windows](#windows), and tell the human it is not yet tested there. The steps below are for
macOS.

**Step 1: does this Mac have a Touch Bar?**

```sh
model=$(sysctl -n hw.model)
case "$model" in
  MacBookPro13,[23]|MacBookPro14,[23]|MacBookPro15,[1-4]|MacBookPro16,[1-4]|MacBookPro17,1|Mac14,7) by_model=yes ;;
  *) by_model=no ;;
esac
if pgrep -qx TouchBarServer; then server=yes; else server=no; fi
echo "model=$model touch_bar_model=$by_model touchbarserver_running=$server"
```

How reliable this is:

- `touch_bar_model` is the deciding signal. The list holds every MacBook Pro model identifier that came
  with a Touch Bar (2016 to 2022; Apple made no Touch Bar Mac after the 13-inch M2, `Mac14,7`). The
  identifiers come from Apple's [Identify your MacBook Pro model](https://support.apple.com/en-us/108052)
  page; which of them have a Touch Bar is from the models' specifications.
- `touchbarserver_running` is only a hint: `TouchBarServer` is a system service started on demand.
- Tested on one Mac with a Touch Bar (`Mac14,7`): `touch_bar_model=yes touchbarserver_running=yes`. **A Mac
  without a Touch Bar has not been tested;** there the model check should say `no`. If the two signals
  disagree, or the model is unknown, ask the human.

**Step 2a: no Touch Bar → install only agent-strip.** Skip the app, the hooks, the status line and the
usage mod; they do nothing without a Touch Bar.

```sh
mkdir -p ~/.claude/skills
cp -R mod/agent-strip ~/.claude/skills/
claude plugin test mod/agent-strip     # optional
```

Then tell the human: new conversations load it; an open one needs `/reload-plugins`. What they get:

- Claude desktop app: an animated pixel Clawd per agent plus the text rows (verified).
- Claude Code in a terminal: an animated Clawd of block characters per agent plus the text rows (verified on
  Windows 11); where there is little room, a coloured dot in place of the Clawd (covered by the tests only).
- The 5-hour usage at the right end of the main agent's title row, one line on both surfaces: a small caption and
  a glyph that fills with use ("5h limit · 42% ◑"), is added and **not yet verified** in the real apps.

**Step 2b: Touch Bar → install both.** Follow [Install](#install) steps 1 to 7 in order. Steps 4 and 5
change `~/.claude/settings.json`: run the dry run, show its output, wait for approval, then `--write`:

```sh
HOOK="$HOME/Library/Application Support/TouchBarClaude/bin/touchbar-claude-hook"
"$HOOK" install               # stdout: one "+ hooks.<Event>: <command>" line per hook it would add
"$HOOK" install-statusline    # stdout: "- statusLine.command: ..." (if any) and "+ statusLine.command: ..."
```

Both write nothing and say so on stderr ("dry run: ..." or "already installed; nothing to do"). With
`--write` the installer rewrites the file with sorted keys and its own indentation: values are preserved,
but formatting, key order and number notation may change (for example `0.1` can be written back as
`0.10000000000000001`, the same value as a double). The
`settings.json.bak-<time>` copy keeps the original byte for byte.

## Contributing

Issues and pull requests are welcome.

- `make test` must pass (Swift Testing; Command Line Tools are enough). Mods: `claude plugin test mod/<name>`.
- Keep the rules the code follows: no invented numbers (missing means "—"), nothing personal in state files
  or logs, the hook never blocks Claude, the /model button refuses rather than guesses.
- `touchbar-claude --contact-sheet DIR` renders every animation frame and a GIF of the bar for each number
  of sub-agents, without needing a Touch Bar. `--worst-case` draws the widest texts to check nothing is cut.
- Run the app with a scratch state folder to test without touching your real sessions:
  `TOUCHBAR_CLAUDE_STATE_DIR="$(mktemp -d)" .build/release/touchbar-claude`.
- `--debug-presses` is for testing only. An app started with it accepts `touchbar-claude --debug-press model`
  (and `--debug-bar`, and `--debug-front <bundle id>`, which acts as if that app came to the front) from any
  process of yours, so it can press /model without a tap. Never start the app with it for daily use;
  `make app` and the Login Item do not.
- `--debug` logs every app activation with its bundle id and each decision. Without it the log shows only
  the panel's changes (`panel: shown -> stepped-aside, step-aside (other app, activated)`).

## License

[MIT](LICENSE). Clawd and the Claude names belong to Anthropic; see the notice at the top.
