# agent-strip

A Claude Code mod that adds a narrow strip above the prompt: the conversation's job, then one row per
agent (the main agent and each sub-agent) with its role, model and what it is doing right now. Each agent
has its own colour. A row says "awaiting approval" in yellow only while Claude Code has a permission prompt
open for that agent; an agent that only waits for its own background work says "waiting", in grey.

It does not need a Touch Bar or the touchbar-claude app. **It is the part of this project that works on any
Mac.**

![The main agent alone, with the captioned 5-hour usage bar at the right end](../../docs/images/strip-main.png)

From five sub-agents on (or when the rows do not fit) the strip turns compact: one row of small Clawds,
and the sub-agents' jobs on one line.

![Eight sub-agents in the compact layout](../../docs/images/strip-compact.png)

| Where | What you see | Status |
| --- | --- | --- |
| Claude desktop app | An animated pixel Clawd per agent, plus the text rows | Verified |
| Claude Code in a terminal | The text rows (the animated Clawd is drawn with an SVG, which only the desktop app shows) | Verified |
| Claude Code in a terminal | A coloured text glyph in place of the Clawd | Added, not yet verified in a real terminal |
| Both | How much of the 5-hour limit is used, at the right end of the main agent's row. In the desktop app a small quiet caption ("5h limit · 42%") sits on the title's line and a slim bar under it on the details line, filling from the left over a faint track (soft blue, amber from 70% used, red from 90%). In the terminal the caption and one glyph that fills the same way (○ ◔ ◑ ◕ ●) share the title row; under 100 columns only the percent and the glyph stay. The percent is the used share, rounded; hidden when there are no figures or the window has ended | Added, not yet verified in the real apps |

![The captioned 5-hour usage bar at 20%, 55%, 75% and 95% used](../../docs/images/strip-limit-visual.png)

Unofficial: not affiliated with or endorsed by Anthropic. Clawd is Anthropic's mascot; the pixel art here
is a fan rendering.

## Privacy

The strip shows the first 60 characters of the first line of your prompt (until the conversation has a
title), the conversation's title, each sub-agent's description, and the file name (not the path) of a file
an agent is reading or writing. To find the title it searches the conversation's transcript file with
`grep` for its title line. These texts are shown on screen and kept in the mod's own state inside Claude
Code; the mod writes no files of its own and sends nothing anywhere.

## Install

Copy it into your skills folder (loads in every new conversation):

```sh
mkdir -p ~/.claude/skills
cp -R mod/agent-strip ~/.claude/skills/
```

or load it for one session only:

```sh
claude --plugin-dir /path/to/touchbar-claude/mod/agent-strip
```

A conversation that is already open picks it up after `/reload-plugins`.

## Remove

```sh
rm -rf ~/.claude/skills/agent-strip
```

## Test

```sh
claude plugin test mod/agent-strip
```

## Colours

Same palette and assignment rule as the Touch Bar app, but no shared state, so one agent can have
different colours on the Touch Bar and in the strip. See [docs/known-limits.md](../../docs/known-limits.md).
