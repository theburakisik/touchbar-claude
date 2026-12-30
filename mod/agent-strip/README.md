# agent-strip

A Claude Code mod that adds a narrow strip above the prompt: the conversation's job, then one row per
agent (the main agent and each sub-agent) with its role, type, model and what it is doing right now. Each agent
has its own colour. A row says "awaiting approval" in yellow only while Claude Code has a permission prompt
open for that agent; an agent that only waits for its own background work says "waiting", in grey.

It does not need a Touch Bar or the touchbar-claude app. **It is the part of this project that works on any
Mac.**

![The main agent alone, with the 5-hour caption and glyph at the right end](../../docs/images/strip-main.png)

From five sub-agents on (or when the rows do not fit) the strip turns compact: one row of small Clawds,
and the sub-agents' jobs on one line.

![Eight sub-agents in the compact layout](../../docs/images/strip-compact.png)

| Where | What you see | Status |
| --- | --- | --- |
| Claude desktop app | An animated pixel Clawd per agent, plus the text rows | Verified |
| Claude Code in a terminal | An animated Clawd of block characters per agent (▐▛███▜▌), plus the text rows | Verified on Windows 11, Claude Code 2.1.358 |
| Claude Code in a terminal with little room | A coloured dot in place of the Clawd (fewer rows than the pictures need, or under 50 columns) | Covered by the tests only |
| Both | How much of the 5-hour limit is used, as one line at the right end of the main agent's title row: a small quiet caption and a glyph that fills with use ("5h limit · 42% ◑", glyphs ○ ◔ ◑ ◕ ●). The glyph takes the theme's quiet colour, amber from 70% used and red from 90%. In a terminal under 100 columns only the percent and the glyph stay. The percent is the used share, rounded; hidden when there are no figures or the window has ended | Added, not yet verified in the real apps |

![The 5-hour caption and its glyph at 5%, 25%, 50%, 75% and 95% used, on the dark and the light theme](../../docs/images/strip-limit-visual.png)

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

On Windows (PowerShell; the terminal strip is tested on Windows 11, the desktop app there is not):

```powershell
git clone https://github.com/theburakisik/touchbar-claude
New-Item -ItemType Directory -Force "$HOME\.claude\skills" | Out-Null
Copy-Item -Recurse touchbar-claude\mod\agent-strip "$HOME\.claude\skills\"
```

Without `grep` on the PATH the strip shows the first line of your prompt in place of the conversation's title.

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
