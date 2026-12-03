# Safety model of the /model button

The /model button is the only part of touchbar-claude that sends keys. It never picks a model for you,
and it sends keys only to the process of an app it has checked first. In a terminal it types only when
the hooks report that tab's Claude Code session as idle, so a running turn is safe as long as the hooks
are up to date; a missed or failed hook event could leave stale state behind (see
[known limits](known-limits.md)). Everything else in the app only reads files.

## Claude Code in Terminal (or iTerm2)

A tap types `/model` only when all of these hold. They are checked on the tap and again before every
key:

1. The front app is Terminal (`com.apple.Terminal`) or iTerm2, and both views of "who is in front"
   agree (NSWorkspace and the accessibility focused application).
2. Accessibility is granted (to post keys) and Automation is granted for that terminal (to ask it for
   the tty of the front tab).
3. The foreground process of that tty looks like Claude Code and is a process the hook recorded. So the
   hooks must be installed.
4. That session is idle: not thinking, not running a tool, no permission prompt open (a prompt could
   catch the keys).
5. No real key was pressed in the last 1.5 s, and the last send was at least 2.5 s ago.

Keys go to the terminal's process only (`CGEvent.postToPid`), never to "whatever is in front".

Key sequence: `Esc`, 250 ms, `Ctrl-C`, 150 ms, `/model` one character at a time (as Unicode, so the
keyboard layout does not matter), 300 ms, `Return`.

- `Esc` closes an open picker without choosing. Typing into an open `/model` picker and pressing Return
  would save the highlighted model as your default, so the picker is always closed first.
- `Ctrl-C` clears a draft. Claude Code keeps it in history: press ↑ to get it back.
- Two `Ctrl-C` within about a second exit Claude Code, hence the 2.5 s gap and the typing guard.

iTerm2 has the same code path but has not been tested.

## Claude desktop app (Code tab)

In the Claude desktop app the button presses the app's own documented shortcut ⌘⇧I, "Open model menu"
(<https://code.claude.com/docs/en/desktop>, Keyboard shortcuts). It sends no Esc, no Ctrl-C, no text and
no Return, so your draft and a running turn stay as they are. It does so only when:

1. The front app is `com.anthropic.claudefordesktop` and the app itself reports it is frontmost.
2. Accessibility is granted (Automation is not needed here).
3. The Go menu shows the Code tab as current. In the Chat tab ⌘⇧I starts a new incognito chat, so the
   button refuses there.
4. The focused window is the main window, with no sheet open.
5. You have not changed the app's keyboard shortcuts (custom shortcuts in the app's config file).
6. The same typing and timing guards as above.

The key is sent to the app's process only. Choosing a model is always left to you.

## What every refusal means

The bar shows a short message and `commands.log` gets one line. The full list is in
[Troubleshooting](../README.md#troubleshooting).
