import type { EngineInterface, Register, SessionRateLimit } from 'claude-code'

// The app's UsageStore file: <state dir>/usage/<session>.json, the state dir being
// $TOUCHBAR_CLAUDE_STATE_DIR or ~/Library/Application Support/TouchBarClaude. Folders made 0700, the
// file 0644, written under a temp name and renamed. $PPID is the Claude process: the app ignores a
// snapshot whose process is gone. $1 is the session id, $2 the JSON object without its pid.
const WRITE = `d="\${TOUCHBAR_CLAUDE_STATE_DIR:-$HOME/Library/Application Support/TouchBarClaude}/usage"
umask 077 && mkdir -p "$d" && umask 022 && t="$d/.$1.$$" &&
printf '{"pid":%d,%s' "$PPID" "\${2#?}" > "$t" && mv -f "$t" "$d/$1.json" || { rm -f "$t"; exit 1; }`

// The app's file name rule (StateStore.fileURL).
const SAFE_ID = /^[A-Za-z0-9_-]{1,128}$/

// A window with both figures, resetsAt as epoch seconds; else nothing.
export const usageWindow = (limits: readonly SessionRateLimit[], kind: string) => {
  const w = limits.find(l => l.kind === kind)
  const resetsAt = Date.parse(w?.resetsAt ?? '') / 1000
  return w && w.percentUsed >= 0 && resetsAt > 0 ? { usedPercent: w.percentUsed, resetsAt } : undefined
}

// $.session.model() gives the id ('claude-opus-5-5'); the status line shows 'Opus 5.5'. Any id
// outside that pattern is kept as it is.
export const displayName = (id: string) => {
  const m = /^claude-([a-z]+)-(\d+)(?:-(\d{1,2}))?(?:-\d{8})?(?:\[1m\])?$/.exec(id)
  return m ? `${m[1]!.charAt(0).toUpperCase()}${m[1]!.slice(1)} ${m[2]}${m[3] ? `.${m[3]}` : ''}` : id
}

// effort.level of the last main-thread Stop, as the status line reports it.
let effort: string | undefined

async function save($: EngineInterface) {
  try {
    const session = await $.session.id()
    if (!SAFE_ID.test(session)) return
    const [model, usage, root, now] = await Promise.all([
      $.session.model(),
      $.session.usage(),
      $.session.root(),
      $.clock.now(),
    ])
    const tokens = usage.context.tokens
    const snapshot = {
      session,
      updated: now / 1000,
      model: displayName(model) || undefined,
      effort,
      contextUsed: tokens !== undefined && tokens > 0 ? tokens : undefined,
      contextSize: usage.context.window > 0 ? usage.context.window : undefined,
      fiveHour: usageWindow(usage.rateLimits, 'five_hour'),
      sevenDay: usageWindow(usage.rateLimits, 'seven_day'),
      project: root.split('/').filter(Boolean).pop(),
    }
    await $.process.run(['/bin/sh', '-c', WRITE, 'sh', session, JSON.stringify(snapshot)], {
      cwd: '/',
      timeoutMs: 5000,
    })
  } catch {
    // The Touch Bar is a nicety: a failed write never reaches the session.
  }
}

export const register: Register = on => {
  // Each conversation's own activity makes its snapshot the newest, which is the one the app shows.
  on('session.start', async ($, e, next) => {
    const result = await next(e)
    await save($)
    return result
  })
  on('turn.start', async ($, e, next) => {
    const result = await next(e)
    if (e.agentId === undefined) await save($)
    return result
  })
  on('session.measure', async ($, e, next) => {
    const result = await next(e)
    await save($)
    return result
  })
  on('classic.Stop', async ($, e, next) => {
    const result = await next(e)
    effort = e.effort?.level || undefined
    await save($)
    return result
  })
}
