# touchbar-usage

A small Claude Code mod with no UI. It writes the model, effort, context and rate-limit numbers of the
current session to the file the touchbar-claude app reads, so the Touch Bar's usage strip also works in
the **Claude desktop app**, which has no status line. In the terminal the status line wrapper does the
same job; having both is fine (the newest write wins).

It is only useful together with the touchbar-claude app on a Mac with a Touch Bar.

## What it writes

`~/Library/Application Support/TouchBarClaude/usage/<session id>.json` (or under
`$TOUCHBAR_CLAUDE_STATE_DIR`), folder mode 0700:

```json
{"pid": 12345, "session": "<session id>", "updated": 1796125830.6, "model": "Opus 5.5", "effort": "high",
 "contextUsed": 84000, "contextSize": 200000,
 "fiveHour": {"usedPercent": 23, "resetsAt": 1796133000}, "sevenDay": {"usedPercent": 41, "resetsAt": 1796400000},
 "project": "my-app"}
```

Only the project folder's name, never its path. No prompts, no messages, nothing sent anywhere. A failed
write is ignored and never reaches your session.

It writes when a session starts, when a main-agent turn starts, when Claude Code measures usage, and at
each main-agent `Stop`.

## Install

Either copy it into your skills folder (loads in every new conversation):

```sh
mkdir -p ~/.claude/skills
cp -R mod/touchbar-usage ~/.claude/skills/
```

or load it for one session only:

```sh
claude --plugin-dir /path/to/touchbar-claude/mod/touchbar-usage
```

A conversation that is already open picks it up after `/reload-plugins`.

## Remove

```sh
rm -rf ~/.claude/skills/touchbar-usage
```

## Test

```sh
claude plugin test mod/touchbar-usage
```
