import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register, SessionRateLimit } from 'claude-code'

import type { Agent, Paint } from '../types'

const doing = atom({ plugin: 'agent-strip', key: 'doing' } as const, {})
const job = atom({ plugin: 'agent-strip', key: 'job' } as const, '')
const agents = atom({ plugin: 'agent-strip', key: 'agents' } as const, [])
const isMainBusy = atom({ plugin: 'agent-strip', key: 'isMainBusy' } as const, false)
// Each open sub-agent's colour and the moment it joined the strip; kept across reloads.
const paint = atom({ plugin: 'agent-strip', key: 'paint' } as const, { slots: {}, next: 0 })
// The 5-hour limit's usage, for every surface ("2|warning|68": the glyph's place in PIES, the tone, the rounded
// percent). It changes only when the caption, the glyph or its colour would, so the strip redraws for nothing else;
// '' when there is nothing true to show.
const pie = atom({ plugin: 'agent-strip', key: 'pie' } as const, '')
// The permission prompts the engine has put to the person: the loop ('main' or the agent's id) and the tool.
const asking = atom({ plugin: 'agent-strip', key: 'asking' } as const, {})

const CORAL = '#D77757'
const CORAL_CHEEK = '#F2A08C'
const GREY = '#8F8A83'

// Sub-agent colours: each new agent takes the next one, skips the colours of agents still running and
// keeps its colour for its whole life. Coral (main agent), yellow (permission) and grey (idle) are not
// in the list. The cheek is the body's light tone.
export const PALETTE: [string, string][] = [
  ['#8E7CF0', '#C4BAF7'],
  ['#26A69A', '#93D3CD'],
  ['#D65DB1', '#EBAED8'],
  ['#5DB04A', '#AED8A5'],
  ['#3F8FE8', '#9FC7F4'],
  ['#A35BD9', '#D1ADEC'],
  ['#22A0C0', '#91D0E0'],
  ['#8A9E2E', '#C5CF97'],
]

const hex = (c: number) => Math.round(c * 255).toString(16).padStart(2, '0').toUpperCase()

// With more than eight agents at once, new tones come from the golden angle; the red-yellow range is skipped.
export const colour = (slot: number): [string, string] => {
  const fixed = PALETTE[slot]
  if (fixed) return fixed
  let hue = (200 + (slot - PALETTE.length) * 137.5) % 360
  if (hue < 70) hue += 80
  if (hue > 340) hue -= 250
  // HSL(hue, 55%, 52%) to RGB.
  const rgb = [0, 8, 4].map(n => {
    const k = (n + hue / 30) % 12
    return 0.52 - 0.55 * 0.48 * Math.max(-1, Math.min(k - 3, 9 - k, 1))
  })

  return [`#${rgb.map(hex).join('')}`, `#${rgb.map(c => hex(c + (1 - c) * 0.5)).join('')}`]
}

// A new agent gets the next free colour: a finished agent's colour is freed, the others never change.
export const assign = (old: Paint, ids: string[], now: number): Paint => {
  const slots: Paint['slots'] = {}
  for (const id of ids) if (old.slots[id]) slots[id] = old.slots[id]
  const used = new Set(Object.values(slots).map(s => s.slot))
  let next = old.next
  for (const id of ids) {
    if (slots[id]) continue
    let slot = [...PALETTE.keys()].map(i => (next + i) % PALETTE.length).find(i => !used.has(i))
    if (slot === undefined) for (slot = PALETTE.length; used.has(slot); slot++);
    slots[id] = { slot, since: now }
    used.add(slot)
    if (slot < PALETTE.length) next = (slot + 1) % PALETTE.length
  }

  return { slots, next }
}

// Clawd choreography on a 44x30 pt canvas. Standing: body 24x16, feet on the ground.
// Each step is a pose and how long it holds.
type Arm = 'rest' | 'down' | 'out' | 'up' | 'high'
export type Pose = {
  x?: number
  y?: number
  body?: 'normal' | 'crouch' | 'stretch' | 'tuck' | 'sideL' | 'sideR' | 'back'
  legs?: 'down' | 'stepA' | 'stepB' | 'tucked' | 'dangle' | 'kickL' | 'kickR'
  armL?: Arm
  armR?: Arm
  eyes?: 'open' | 'closed' | 'left' | 'right' | 'happy' | 'wink'
  rot?: 0 | 90 | 180 | 270
  heart?: 0 | 1 | 2 | 3
}
export type Step = [Pose, number]

const arms = (left: Arm, right: Arm = left) => ({ armL: left, armR: right })

// Jump: crouch, rise stretched, tuck in the air, fall stretched, land squashed.
const jump = (x0: number, x1: number, h: number): Step[] => {
  const x = (f: number) => x0 + Math.round((x1 - x0) * f)
  return [
    [{ x: x0, body: 'crouch', ...arms('down') }, 0.16],
    [{ x: x(0.2), y: 2, body: 'stretch', legs: 'dangle', ...arms('up') }, 0.08],
    [{ x: x(0.45), y: h - 2, legs: 'tucked', ...arms('out') }, 0.08],
    [{ x: x(0.65), y: h, legs: 'tucked', ...arms('up') }, 0.16],
    [{ x: x(0.85), y: h - 3, body: 'stretch', legs: 'dangle', ...arms('out') }, 0.08],
    [{ x: x1, body: 'crouch', ...arms('down') }, 0.12],
  ]
}

// A spin in the air: front, side, back, other side, front again.
const spinJump = (x0: number, x1: number, h: number): Step[] => {
  const x = (f: number) => x0 + Math.round((x1 - x0) * f)
  return [
    [{ x: x0, body: 'crouch', ...arms('down') }, 0.18],
    [{ x: x(0.15), y: 3, body: 'stretch', legs: 'dangle', ...arms('high') }, 0.08],
    [{ x: x(0.35), y: h - 2, body: 'sideR', legs: 'tucked', ...arms('high') }, 0.08],
    [{ x: x(0.5), y: h, body: 'back', legs: 'tucked', ...arms('high') }, 0.1],
    [{ x: x(0.65), y: h, body: 'sideL', legs: 'tucked', ...arms('high') }, 0.08],
    [{ x: x(0.8), y: h - 2, legs: 'tucked', eyes: 'happy', ...arms('up') }, 0.1],
    [{ x: x(0.92), y: h - 5, body: 'stretch', legs: 'dangle', ...arms('out') }, 0.08],
    [{ x: x1, body: 'crouch', ...arms('down') }, 0.14],
  ]
}

// Flip: curls up like a ball and turns a full circle in the air.
const flip = (x: number): Step[] => [
  [{ x, body: 'crouch', ...arms('down') }, 0.2],
  [{ x, y: 3, body: 'stretch', legs: 'dangle', ...arms('high') }, 0.08],
  [{ x, y: 6, body: 'tuck', legs: 'tucked' }, 0.06],
  [{ x, y: 8, body: 'tuck', legs: 'tucked', rot: 90 }, 0.07],
  [{ x, y: 9, body: 'tuck', legs: 'tucked', rot: 180 }, 0.08],
  [{ x, y: 8, body: 'tuck', legs: 'tucked', rot: 270 }, 0.07],
  [{ x, y: 6, body: 'tuck', legs: 'tucked' }, 0.06],
  [{ x, y: 3, body: 'stretch', legs: 'dangle', ...arms('out') }, 0.07],
  [{ x, body: 'crouch', ...arms('down') }, 0.16],
]

// Side to side dance: crouches and rises on every beat, one arm up, eyes looking the way it moves.
const dance = (x: number, beats: number): Step[] =>
  Array.from({ length: beats }, (_, i): Step[] => {
    const isLeft = i % 2 === 0
    const eyes = isLeft ? 'left' : 'right'
    const at = x + (isLeft ? -1 : 1)
    return [
      [{ x: at, body: 'crouch', eyes, ...(isLeft ? arms('high', 'down') : arms('down', 'high')) }, 0.14],
      [{ x: at, legs: isLeft ? 'stepA' : 'stepB', eyes, ...(isLeft ? arms('high', 'out') : arms('out', 'high')) }, 0.16],
    ]
  }).flat()

// Cancan: one leg kicks out, the body leans the other way, the opposite arm goes up.
const kicks = (x: number, hold: number): Step[] => [
  [{ x: x + 1, legs: 'kickL', ...arms('out', 'high') }, hold],
  [{ x, body: 'crouch', ...arms('down') }, 0.1],
  [{ x: x - 1, legs: 'kickR', ...arms('high', 'out') }, hold],
  [{ x, body: 'crouch', ...arms('down') }, 0.1],
]

const wave = (x: number, times: number): Step[] =>
  Array.from({ length: times }, (): Step[] => [
    [{ x, ...arms('high', 'out') }, 0.13],
    [{ x, ...arms('out', 'high') }, 0.13],
  ]).flat()

// About 15 s; starts and ends standing in the middle, so the loop has no visible seam.
export const ROUTINE: Step[] = [
  [{}, 0.7],
  [{ eyes: 'closed' }, 0.12],
  [{}, 0.35],
  [{ eyes: 'left' }, 0.4],
  [{ eyes: 'right' }, 0.4],
  [{}, 0.2],
  ...jump(0, 4, 6),
  [{ x: 4 }, 0.25],
  ...dance(4, 6),
  [{ x: 4, ...arms('out') }, 0.15],
  ...kicks(4, 0.22),
  ...kicks(4, 0.16),
  [{ x: 4 }, 0.2],
  ...spinJump(4, -4, 8),
  [{ x: -4, eyes: 'happy', ...arms('high') }, 0.35],
  ...wave(-4, 4),
  [{ x: -4, eyes: 'happy', ...arms('high'), heart: 1 }, 0.25],
  [{ x: -4, y: 1, eyes: 'happy', ...arms('high'), heart: 2 }, 0.2],
  [{ x: -4, eyes: 'happy', ...arms('up'), heart: 3 }, 0.25],
  [{ x: -4, eyes: 'happy', ...arms('up') }, 0.3],
  [{ x: -4, eyes: 'wink', armR: 'high' }, 0.35],
  [{ x: -4 }, 0.25],
  [{ x: -3, legs: 'stepA' }, 0.14],
  [{ x: -2 }, 0.12],
  [{ x: -1, legs: 'stepB' }, 0.14],
  [{ x: 0 }, 0.3],
  ...flip(0),
  [{ eyes: 'happy', ...arms('high') }, 0.5],
  [{}, 0.8],
  [{ eyes: 'closed' }, 0.12],
  [{}, 0.6],
  [{ eyes: 'right' }, 0.5],
  [{}, 0.6],
]
export const PERIOD = +ROUTINE.reduce((sum, [, s]) => sum + s, 0).toFixed(2)

type Rect = [number, number, number, number]
const NONE: Rect = [0, 0, 0, 0]
// Draw order: body, 2 arms, 4 legs, 2 eyes (the top of the arc when happy), 4 arc ends, 2 glints,
// 2 cheeks, 5 heart pixels.
const PAINTS = 'bbbbbbbeeeeeewwccbbbbb'
const SIZE = { normal: [12, 16], crouch: [13, 14], stretch: [11, 18], tuck: [11, 12], sideL: [8, 16], sideR: [8, 16], back: [12, 16] }
const LIFT: Record<Arm, number> = { rest: 0, down: 2, out: -2, up: -4, high: -7 }
const HEART: Rect[] = [[0, 0, 2, 1], [3, 0, 2, 1], [0, 1, 5, 1], [1, 2, 3, 1], [2, 3, 1, 1]]

// A pose's rectangles (x, y, width, height; pt, y down); a hidden part is 0x0.
export const parts = (p: Pose): Rect[] => {
  const body = p.body ?? 'normal'
  const [half, height] = SIZE[body] as [number, number]
  const cx = 22 + (p.x ?? 0)
  const bottom = 26 - (p.y ?? 0) + (body === 'crouch' ? 2 : 0)
  const top = bottom - height
  const out: Rect[] = Array.from({ length: PAINTS.length }, () => NONE)
  out[0] = [cx - half, top, 2 * half, height]

  // Curled into a ball the arms hug the body; seen from the side the far arm is hidden.
  const armY = top + (body === 'crouch' ? 7 : 8)
  if (body !== 'tuck' && body !== 'sideR') out[1] = [cx - half - 4, armY + LIFT[p.armL ?? 'rest'], 4, 4]
  if (body !== 'tuck' && body !== 'sideL') out[2] = [cx + half, armY + LIFT[p.armR ?? 'rest'], 4, 4]

  const legs = body === 'sideL' || body === 'sideR' ? [-6, -4, 2, 4] : [-10, -6, 4, 8]
  const l = p.legs ?? 'down'
  legs.forEach((at, i) => {
    if (l === 'kickL' && i === 0) out[3] = [cx - 16, bottom, 7, 2]
    else if (l === 'kickR' && i === 3) out[6] = [cx + 9, bottom, 7, 2]
    else {
      const long = l === 'tucked' ? 1 : l === 'dangle' ? 5 : body === 'crouch' ? 2 : 4
      const isLifted = (l === 'stepA' && i % 2 === 0) || (l === 'stepB' && i % 2 === 1)
      out[3 + i] = [cx + at, bottom, 2, isLifted ? 2 : long]
    }
  })

  const eyeTop = top + (body === 'crouch' || body === 'tuck' ? 3 : 4)
  const eyes = p.eyes ?? 'open'
  const look = eyes === 'left' ? -1 : eyes === 'right' ? 1 : 0
  const seen = body === 'sideR' ? [[1, 2]] : body === 'sideL' ? [[0, -6]] : body === 'back' ? [] : [[0, -9], [1, 5]]
  for (const [i, o] of seen as [number, number][]) {
    const e = eyes === 'wink' ? (i === 0 ? 'happy' : 'open') : eyes
    if (e === 'closed') out[7 + i] = [cx + o, eyeTop + 2, 4, 2]
    else if (e === 'happy') {
      out[7 + i] = [cx + o, eyeTop + 1, 4, 2]
      out[9 + 2 * i] = [cx + o - 1, eyeTop + 3, 2, 2]
      out[10 + 2 * i] = [cx + o + 3, eyeTop + 3, 2, 2]
    } else {
      out[7 + i] = [cx + o + look, eyeTop, 4, 6]
      out[13 + i] = [cx + o + look + 2, eyeTop, 2, 2]
    }
  }
  // Cheeks under the eyes; one pt higher when smiling.
  const cheekY = eyeTop + (eyes === 'happy' ? 5 : 6)
  if (body !== 'back' && body !== 'sideR') out[15] = [cx - half, cheekY, 4, 2]
  if (body !== 'back' && body !== 'sideL') out[16] = [cx + half - 4, cheekY, 4, 2]

  const heart = p.heart ?? 0
  if (heart) HEART.forEach(([x, y, w, h], i) => (out[17 + i] = [cx + 9 + x, top - 3 - 2 * heart + y, w, h]))

  // Flip: every part turns around the body's centre.
  const cy = top + height / 2
  const turn = ([x, y, w, h]: Rect): Rect =>
    p.rot === 90
      ? [cx - (y + h - cy), cy + (x - cx), h, w]
      : p.rot === 180
        ? [2 * cx - x - w, 2 * cy - y - h, w, h]
        : [cx + (y - cy), cy - (x + w - cx), h, w]

  return p.rot ? out.map(r => (r === NONE ? r : turn(r))) : out
}

const svg = (inner: string) =>
  `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 44 30" shape-rendering="crispEdges">${inner}</svg>`

// The animated Clawd is built once per colour; each draw only changes `begin`.
const templates = new Map<string, string>()
const routine = (fill: string, cheek: string) => {
  const cached = templates.get(fill + cheek)
  if (cached) return cached
  const frames = ROUTINE.map(([pose]) => parts(pose))
  let start = 0
  const starts = ROUTINE.map(([, s]) => ((start += s), (start - s) / PERIOD))
  const paint: Record<string, string> = { b: fill, e: '#1E1E1E', w: '#FFFFFF', c: cheek }
  let inner = ''
  for (let slot = 0; slot < PAINTS.length; slot++) {
    let attrs = ''
    let moves = ''
    ;['x', 'y', 'width', 'height'].forEach((name, k) => {
      const values: number[] = []
      const times: number[] = []
      frames.forEach((f, i) => {
        const v = f[slot]![k]!
        if (values.at(-1) !== v) values.push(v), times.push(+starts[i]!.toFixed(4))
      })
      if (values.length === 1) attrs += ` ${name}="${values[0]}"`
      else
        moves +=
          `<animate attributeName="${name}" values="${values.join(';')}" keyTimes="${times.join(';')}" ` +
          `dur="${PERIOD}s" begin="BEGIN" calcMode="discrete" repeatCount="indefinite"/>`
    })
    if (moves || frames[0]![slot]![2]) inner += `<rect fill="${paint[PAINTS[slot]!]}"${attrs}>${moves}</rect>`
  }
  templates.set(fill + cheek, svg(inner))

  return svg(inner)
}

// Idle: grey, no cheeks, still; the first rectangle is the body.
const still = (fill: string) =>
  svg(
    parts({})
      .map((r, i) => {
        const p = PAINTS[i]
        if (!r[2] || p === 'c') return ''
        const [x, y, w, h] = r
        return `<rect fill="${p === 'e' ? '#1E1E1E' : p === 'w' ? '#FFFFFF' : fill}" x="${x}" y="${y}" width="${w}" height="${h}"/>`
      })
      .join(''),
  )

// `phase`: how many seconds into the routine. Worked out from the clock and put in the source as a negative
// `begin`: when the strip is redrawn and the picture reloads, Clawd carries on where it was instead of
// going back to the first jump.
export const clawd = (fill: string, cheek: string, phase?: number) =>
  phase === undefined ? still(fill) : routine(fill, cheek).replaceAll('BEGIN', `-${phase.toFixed(2)}s`)

export const phaseOf = (now: number, since: number, slot: number) =>
  ((((now - since) / 1000 + slot * 2.7) % PERIOD) + PERIOD) % PERIOD

// The terminal's Clawd: block characters in a fixed box of cells, since a terminal draws no SVG. The big one
// (main agent) is 9 cells by 3, the small one (sub-agents) 5 by 2; one spare column each side to sway into.
type Size = 'big' | 'small'
type TermPose = 'rest' | 'blink' | 'left' | 'right' | 'up' | 'upL' | 'upR' | 'stepA' | 'stepB' | 'crouch'
const TERM: Record<Size, Record<TermPose, string[]>> = {
  big: {
    rest: [' ▐▛███▜▌ ', '▝▜█████▛▘', '  ▘▘ ▝▝  '],
    blink: [' ▐█████▌ ', '▝▜█████▛▘', '  ▘▘ ▝▝  '],
    left: [' ▐▟███▟▌ ', '▝▜█████▛▘', '  ▘▘ ▝▝  '],
    right: [' ▐▙███▙▌ ', '▝▜█████▛▘', '  ▘▘ ▝▝  '],
    up: ['▗▟▛███▜▙▖', ' ▜█████▛ ', '  ▘▘ ▝▝  '],
    upL: ['▗▟▛███▜▌ ', ' ▜█████▛▘', '  ▘▘ ▝▝  '],
    upR: [' ▐▛███▜▙▖', '▝▜█████▛ ', '  ▘▘ ▝▝  '],
    stepA: [' ▐▛███▜▌ ', '▝▜█████▛▘', '  ▘  ▝   '],
    stepB: [' ▐▛███▜▌ ', '▝▜█████▛▘', '   ▘  ▝  '],
    crouch: ['         ', ' ▐▛███▜▌ ', '▝▜█████▛▘'],
  },
  small: {
    rest: ['▗▛█▜▖', ' ▛▀▜ '],
    blink: ['▗███▖', ' ▛▀▜ '],
    left: ['▗▟█▟▖', ' ▛▀▜ '],
    right: ['▗▙█▙▖', ' ▛▀▜ '],
    up: ['▝▛█▜▘', ' ▛▀▜ '],
    upL: ['▝▛█▜▖', ' ▛▀▜ '],
    upR: ['▗▛█▜▘', ' ▛▀▜ '],
    stepA: ['▗▛█▜▖', ' ▛▀▀ '],
    stepB: ['▗▛█▜▖', ' ▀▀▜ '],
    crouch: ['     ', '▗▛█▜▖'],
  },
}
export const CELLS = { big: { columns: 11, rows: 3 }, small: { columns: 7, rows: 2 } }

// Pose, sideways step (-1, 0, 1) and seconds; starts and ends standing in the middle.
const TERM_ROUTINE: [TermPose, number, number][] = [
  ['rest', 0, 0.9],
  ['blink', 0, 0.15],
  ['left', 0, 0.45],
  ['right', 0, 0.45],
  ...Array.from({ length: 3 }, (): [TermPose, number, number][] => [
    ['upL', -1, 0.3],
    ['crouch', 0, 0.15],
    ['upR', 1, 0.3],
    ['crouch', 0, 0.15],
  ]).flat(),
  ['stepA', -1, 0.3],
  ['stepB', 0, 0.3],
  ['stepA', 1, 0.3],
  ['stepB', 0, 0.3],
  ['crouch', 0, 0.3],
  ['up', 0, 0.45],
  ['crouch', 0, 0.15],
  ['up', 0, 0.45],
  ['rest', 0, 0.6],
]
const TERM_PERIOD = TERM_ROUTINE.reduce((sum, [, , s]) => sum + s, 0)

// The lines of the box at a moment (seconds); without one Clawd stands still.
export const termFrame = (size: Size, at?: number) => {
  let left = at === undefined ? 0 : ((at % TERM_PERIOD) + TERM_PERIOD) % TERM_PERIOD
  const step = TERM_ROUTINE.find(([, , s]) => (left -= s) < 0) ?? TERM_ROUTINE[0]!
  const [pose, x] = step

  return TERM[size][pose].map(line => ' '.repeat(1 + x) + line + ' '.repeat(1 - x))
}

// RasterProps.cells: [code point, foreground, background] per cell; bit 24 is the terminal's own colour.
export const cellsOf = (lines: string[], fill: string) => {
  const colour = parseInt(fill.slice(1), 16)
  const words = Uint32Array.from([...lines.join('')].flatMap(c => [c.codePointAt(0)!, colour, 0x01000000]))

  return btoa(String.fromCharCode(...new Uint8Array(words.buffer)))
}

// The moving Clawds of the strip as last drawn; the timer repaints them in place, without a redraw.
type Sprite = { key: string; size: Size; fill: string; since: number; slot: number; last: string }
let stage: { requestId: string; sprites: Sprite[] } | undefined
const spriteCells = (s: Omit<Sprite, 'last'>, now: number) =>
  cellsOf(termFrame(s.size, (now - s.since) / 1000 + s.slot * 1.7), s.fill)

async function animate($: EngineInterface) {
  const now = stage?.sprites.length ? await $.clock.now() : 0
  const shown = stage
  if (!shown) return
  for (const s of shown.sprites) {
    const cells = spriteCells(s, now)
    if (cells === s.last) continue
    s.last = cells
    await $.ui.blit({ requestId: shown.requestId, key: s.key, cells })
  }
}

const OPEN = ['pending', 'running', 'waiting', 'idle']
// `waiting` is no permission ask: the agent waits on its own background work, on a plan's approval (a
// teammate's, which its lead gives) or on its sub-agent. "awaiting approval" shows only while the engine has a
// permission prompt open for it (`asking`).
const WAITING: Record<string, string> = { pending: 'pending', waiting: 'waiting', idle: 'idle' }

// What the agent is doing right now, from its tool call.
const ACTIONS: [RegExp, string][] = [
  [/^Bash$/, 'running a command'],
  [/^Agent$|^Workflow$/, 'running a sub-agent'],
  [/wrap_up/, 'wrapping up'],
  [/update_plan/, 'updating the plan'],
  [/AskUserQuestion/, 'asking you a question'],
  [/^Skill$|guide|read_me/, 'reading instructions'],
  [/ToolSearch/, 'looking for a tool'],
  [/SendMessage|Handback/, 'reporting back'],
  [/show_widget/, 'drawing a visual'],
  [/SendUserFile/, 'sending a file'],
  [/Web|search|fetch|Grep|Glob/i, 'researching'],
  [/Browser|chrome/i, 'working in the browser'],
  [/computer/i, 'using the computer'],
]

export const describe = (tool: string, input: Record<string, unknown>) => {
  const file = String(input.file_path ?? '').split(/[\\/]/).pop()
  if (tool === 'Read') return `reading ${file}`
  if (tool === 'Edit' || tool === 'Write') return `writing ${file}`

  return ACTIONS.find(([pattern]) => pattern.test(tool))?.[1] ?? 'using a tool'
}

// 'claude-haiku-4-5-20251001' becomes 'Haiku 4.5', 'haiku' becomes 'Haiku'.
export const modelName = (id: string) => {
  const m = /(opus|sonnet|haiku|fable)(?:-(\d{1,2})(?!\d))?(?:-(\d{1,2})(?!\d))?/i.exec(id)
  if (!m) return id || 'unknown model'
  const version = [m[2], m[3]].filter(Boolean).join('.')

  return `${m[1]![0]!.toUpperCase()}${m[1]!.slice(1).toLowerCase()}${version ? ` ${version}` : ''}`
}

// Sentence case: the first letter capital, the rest as written (names and models keep their own case).
export const sentence = (text: string) => text.charAt(0).toLocaleUpperCase('en') + text.slice(1)

// The conversation's title: the answer to "which job".
export const titleFrom = (lines: string) => {
  const last = lines.trim().split('\n').pop() ?? ''
  try {
    const record = JSON.parse(last) as { customTitle?: string; aiTitle?: string }

    return record.customTitle ?? record.aiTitle ?? ''
  } catch {
    return ''
  }
}

// The percent of the 5-hour limit used (0 to 100); undefined when it is missing or the window is over (an
// ended window's usage says nothing), never a made-up value.
export const fiveHour = (limits: readonly SessionRateLimit[], now: number) => {
  const w = limits.find(l => l.kind === 'five_hour')
  const at = Date.parse(w?.resetsAt ?? '')
  if (!w || !(w.percentUsed >= 0) || !(at > now)) return undefined

  return Math.min(100, w.percentUsed)
}

// Calm until 70% used, amber from 70%, red from 90%.
export type Tone = 'calm' | 'warning' | 'error'
export const tone = (used: number): Tone => (used >= 90 ? 'error' : used >= 70 ? 'warning' : 'calm')

// The glyph fills in quarters (○ ◔ ◑ ◕ ●), the caption in whole percents: a change below a whole percent redraws
// nothing.
export const PIES = ['○', '◔', '◑', '◕', '●']
export const gauge = (used: number | undefined) =>
  used === undefined ? '' : `${Math.round((used / 100) * (PIES.length - 1))}|${tone(used)}|${Math.round(used)}`
// A value an earlier version stored, without the percent, counts as empty: never a made-up figure.
const GAUGE = /^\d+\|(calm|warning|error)\|\d+$/

async function loadJob($: EngineInterface) {
  try {
    const { transcriptPath } = await $.session.info()
    const { stdout } = await $.process.run([
      'grep',
      '-E',
      '^\\{"type":"(custom-title|ai-title)"',
      transcriptPath,
    ])
    const title = titleFrom(stdout)
    if (title) await update($, job, () => title)
  } catch {
    // Without a title the first line of the last prompt stays.
  }
}

async function loadLimit($: EngineInterface) {
  try {
    const { rateLimits } = await $.session.usage()
    const next = gauge(fiveHour(rateLimits, await $.clock.now()))
    if (next !== (await read($, pie))) await update($, pie, () => next)
  } catch {
    // No figures, no caption and no glyph.
  }
}

let isTicking = false
let isTerminal = false
let mainSince = 0

async function loadAgents($: EngineInterface) {
  const list: Agent[] = (await $.agent.list()).map(a => ({
    id: a.id,
    name: a.description || a.name || a.type,
    type: a.type,
    status: a.status,
    parentId: a.parentId ?? '',
    model: a.model ?? '',
  }))

  // Colours are written before the list, so the strip never draws a new agent without one.
  const old = await read($, paint)
  const ids = list.filter(a => OPEN.includes(a.status)).map(a => a.id)
  const next = assign(old, ids, await $.clock.now())
  if (JSON.stringify(next) !== JSON.stringify(old)) await update($, paint, () => next)

  if (JSON.stringify(list) !== JSON.stringify(await read($, agents))) {
    await update($, agents, () => list)
  }
}

// Surfaces that draw an Svg; the terminal gets a coloured dot in its place.
const PICTURES = ['desktop', 'mobile', 'vscode']

// A permission prompt closed: a call of the same tool started or ended (refused, cut), or the turn ended.
async function settle($: EngineInterface, key: string, tool?: string) {
  const all = await read($, asking)
  if (!(key in all) || (tool !== undefined && all[key] !== tool)) return
  const { [key]: _, ...rest } = all
  await update($, asking, () => rest)
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    isTerminal = e.surface === 'terminal'
    const result = await next(e)
    await loadAgents($)
    await loadJob($)
    await loadLimit($)

    return result
  })

  on('tool.call', async ($, e, next) => {
    const key = e.agentId ?? 'main'
    const what = describe(e.tool, e as unknown as Record<string, unknown>)
    await update($, doing, all => ({ ...all, [key]: what }))
    const result = await next(e)
    await settle($, key, e.tool)

    return result
  })

  // The engine is about to open a permission prompt for this call. If a hook beneath decides, none opens.
  on('classic.PermissionRequest', async ($, e, next) => {
    const key = e.agent_id ?? 'main'
    await update($, asking, all => ({ ...all, [key]: e.tool_name }))
    const result = await next(e)
    if (result.decision) await settle($, key)

    return result
  })

  // Allowed: the call starts to run.
  on('tool.run', async ($, e, next) => {
    await settle($, e.agentId ?? 'main', e.tool)

    return next(e)
  })

  // Until there is a title, the job name is the first line of the prompt.
  on('prompt.submit', async ($, e, next) => {
    const first = e.text.trim().split('\n')[0]?.slice(0, 60) ?? ''
    if (first && !e.isMeta) await update($, job, old => old || first)

    return next(e)
  })

  on('turn.start', async ($, e, next) => {
    // The timers are set once, on the first turn: agents every 2 s, the 5-hour limit once a minute, the
    // terminal's Clawds at 150 ms (nothing is sent while they stand still).
    if (!isTicking) {
      isTicking = true
      $.clock.every(2000, () => loadAgents($))
      $.clock.every(60_000, () => loadLimit($))
      if (isTerminal) $.clock.every(150, () => animate($))
    }
    await loadJob($)
    // The main Clawd starts every job from the top of the routine: waking up and looking around.
    if (!(await read($, isMainBusy))) mainSince = await $.clock.now()
    await update($, isMainBusy, () => true)

    return next(e)
  })

  on('turn.complete', async ($, e, next) => {
    if (e.agentId === undefined) await update($, isMainBusy, () => false)
    await settle($, e.agentId ?? 'main')
    await loadAgents($)

    return next(e)
  })

  on('session.measure', async ($, e, next) => {
    const result = await next(e)
    await loadLimit($)

    return result
  })

  // A narrow strip above the prompt: the job, each agent, and what it is doing right now.
  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    if (e.surface === 'terminal') stage = undefined
    if (e.props.hasSurvey) return next(e)
    const ui = $.ui.resolve(e)
    const Svg = PICTURES.includes(e.surface) && 'Svg' in ui ? ui.Svg : undefined
    const { Box, Text } = ui

    const live = (await read($, agents)).filter(a => OPEN.includes(a.status))
    const busy = await read($, isMainBusy)
    const now = await read($, doing)
    const ids = new Set(live.map(a => a.id))
    const { slots } = await read($, paint)
    const clock = await $.clock.now()
    const name = sentence((await read($, job)) || 'This chat')

    // Each agent dances in its own colour and at its own moment; an idle one is grey and still.
    const look = (a: Agent | undefined, isActive: boolean) => {
      if (!isActive) return { fill: GREY, source: clawd(GREY, GREY) }
      if (!a) return { fill: CORAL, source: clawd(CORAL, CORAL_CHEEK, phaseOf(clock, mainSince, 0)) }
      const { slot, since } = slots[a.id] ?? { slot: 0, since: clock }
      const [fill, cheek] = colour(slot)

      return { fill, source: clawd(fill, cheek, phaseOf(clock, since, slot)) }
    }

    // The terminal's stand-in for the picture: a dot in the agent's colour, hollow and quiet when idle.
    const dot = (a: Agent | undefined, isActive: boolean) => (
      <Text color={!isActive ? 'inactive' : a ? look(a, true).fill : 'claude'}>{isActive ? '●' : '○'}</Text>
    )

    // The details line: the role first and a little stronger, then the quieter facts, muted separators.
    type Run = { text: string; tone?: 'role' | 'lead' | 'warn' | 'idle' }
    const runs = (items: Run[]) =>
      items.flatMap((r, i) => [
        ...(i > 0 ? [<Text color="subtle"> · </Text>] : []),
        r.tone === 'lead' ? (
          <Text color="claude" weight="medium">
            {r.text}
          </Text>
        ) : r.tone === 'role' ? (
          <Text weight="medium">{r.text}</Text>
        ) : r.tone === 'warn' ? (
          <Text color="warning">{r.text}</Text>
        ) : r.tone === 'idle' ? (
          <Text color="inactive">{r.text}</Text>
        ) : (
          <Text dimColor>{r.text}</Text>
        ),
      ])
    const details = (items: Run[]) => (
      <Text size="caption" wrap="truncate-end" maxLines={1}>
        {runs(items)}
      </Text>
    )
    const title = (text: string) => (
      <Text size="caption" weight="semibold" wrap="truncate-end" maxLines={1}>
        {text}
      </Text>
    )
    // The 5-hour limit at the right end of the main agent's title row, one line: a quiet caption and a glyph that fills
    // with usage ("5h limit · 42% ◑"); a narrow terminal (under 100 columns) keeps the percent and the glyph only. The
    // glyph is calm until 70%, amber from 70%, red from 90%, in theme colours that suit the light and the dark band. It
    // is no taller than its line, so the strip keeps its height as it comes and goes. When room runs short the title
    // gives way first.
    const raw = await read($, pie)
    const state = GAUGE.test(raw) ? raw : ''
    const [step, shade, percent] = state.split('|')
    const t: Tone = shade === 'warning' || shade === 'error' ? shade : 'calm'
    const isNarrow = !Svg && e.props.bodyColumns < 100
    const limit = (
      <Text size="caption" tabular wrap="truncate-end" maxLines={1}>
        {isNarrow ? [] : [<Text dimColor>5h limit</Text>, <Text color="subtle"> · </Text>]}
        <Text dimColor>{`${percent}%`}</Text>
        {' '}
        <Text color={t === 'calm' ? 'inactive' : t}>{PIES[Math.min(Number(step), PIES.length - 1)]}</Text>
      </Text>
    )
    // Text that may shorten on the left, an extra that never does on the right.
    const pair = (left: JSX.Element, right: JSX.Element | null) => (
      <Box flexDirection="row" justifyContent="space-between" alignItems="center" gap={2}>
        <Box flexShrink={1} minWidth={0}>
          {left}
        </Box>
        {right ? <Box flexShrink={0}>{right}</Box> : null}
      </Box>
    )
    const headline = (text: string) => pair(title(text), state ? limit : null)
    // Yellow only while a permission prompt is open (a question by its own name); `waiting` is quiet, it asks
    // nothing of the person.
    const asks = await read($, asking)
    const asked = (key: string): Run | undefined => {
      const tool = asks[key]
      if (tool === undefined) return undefined

      return { text: /AskUserQuestion/.test(tool) ? describe(tool, {}) : 'awaiting approval', tone: 'warn' }
    }
    const action = (key: string, status: string, what: string): Run =>
      asked(key) ?? (status === 'running' ? { text: what } : { text: WAITING[status] ?? status, tone: 'idle' })

    // Sub-agents sit one step in under the agent that opened them. `boss`: the orchestrator that opened it.
    type Line = { a: Agent; depth: number; boss: string; isLead: boolean }
    const tree = (a: Agent, depth: number, boss: string): Line[] => {
      const team = live.filter(child => child.parentId === a.id)

      return [{ a, depth, boss, isLead: team.length > 0 }, ...team.flatMap(child => tree(child, depth + 1, sentence(a.name)))]
    }
    const lines = live.filter(a => !ids.has(a.parentId)).flatMap(a => tree(a, 1, 'this chat'))
    const running = lines.filter(l => l.a.status === 'running').length

    const isMainActive = busy || live.length > 0
    const mainRuns: Run[] = [
      { text: live.length > 0 ? 'Orchestrator' : 'Main agent', tone: 'lead' },
      ...(live.length > 0 ? [{ text: `${live.length} ${live.length === 1 ? 'agent' : 'agents'}` }] : []),
      { text: modelName(await $.session.model()) },
      asked('main') ?? (isMainActive ? { text: now.main ?? 'working' } : { text: 'idle', tone: 'idle' as const }),
    ]
    const subRuns = ({ a, depth, boss, isLead }: Line, isShort: boolean): Run[] => [
      { text: isLead ? 'Orchestrator' : 'Sub-agent', tone: 'role' },
      ...(a.type ? [{ text: a.type }] : []),
      { text: modelName(a.model) },
      // The terminal's indent already says a top-level sub-agent belongs to this chat.
      ...(isShort && depth === 1 ? [] : [{ text: `parent: ${boss}` }]),
      action(a.id, a.status, now[a.id] ?? 'working'),
    ]
    const summary = () => [
      <Text weight="medium">{`${lines.length} sub-agents, ${running} running`}</Text>,
      <Text color="subtle">{': '}</Text>,
      <Text dimColor>{lines.map(l => sentence(l.a.name)).join(' · ')}</Text>,
    ]

    const Raster = e.surface === 'terminal' && e.props.bodyColumns >= 50 && 'Raster' in ui ? ui.Raster : undefined
    const count = lines.length
    // Pictures only where they fit: the big Clawd is 3 rows, a small one 2, the folded team 2 and a line of names.
    const isTeam = count >= 5
    const isFull = !isTeam && 3 + 2 * count <= e.props.maxRows
    if (Raster && (isTeam ? 6 : 3 + count) <= e.props.maxRows) {
      const sprites: Sprite[] = []
      const picture = (key: string, size: Size, a: Agent | undefined, isActive: boolean) => {
        const { fill } = look(a, isActive)
        const { slot, since } = (a && slots[a.id]) ?? { slot: 0, since: a ? clock : mainSince }
        const sprite = { key, size, fill, since, slot }
        const cells = isActive ? spriteCells(sprite, clock) : cellsOf(termFrame(size), fill)
        if (isActive) sprites.push({ ...sprite, last: cells })

        return (
          <Box flexShrink={0}>
            <Raster key={key} {...CELLS[size]} cells={cells} />
          </Box>
        )
      }
      const beside = (key: string, art: JSX.Element, head: JSX.Element, info: Run[], indent: number) => (
        <Box key={key} flexDirection="row" gap={1} paddingLeft={indent}>
          {art}
          <Box flexDirection="column" flexGrow={1} flexShrink={1} minWidth={0}>
            {head}
            {details(info)}
          </Box>
        </Box>
      )
      const tree = (
        <Box flexDirection="column">
          {beside('main', picture('clawd-main', 'big', undefined, isMainActive), headline(name), mainRuns, 0)}
          {isTeam ? (
            <Box key="team" flexDirection="column" paddingLeft={2}>
              <Box flexDirection="row" height={2} overflow="hidden">
                {lines
                  .slice(0, Math.floor((e.props.bodyColumns - 2) / CELLS.small.columns))
                  .map(({ a }) => picture(`clawd-${a.id}`, 'small', a, a.status === 'running'))}
              </Box>
              <Text wrap="truncate-end" maxLines={1}>
                {summary()}
              </Text>
            </Box>
          ) : (
            lines.map(line => {
              const { a, depth } = line
              const isActive = a.status === 'running'
              if (isFull) {
                const art = picture(`clawd-${a.id}`, 'small', a, isActive)
                return beside(a.id, art, title(sentence(a.name)), subRuns(line, true), depth * 2)
              }

              return (
                <Box key={a.id} flexDirection="row" gap={1} paddingLeft={depth * 2}>
                  {dot(a, isActive)}
                  <Box flexShrink={1}>{title(sentence(a.name))}</Box>
                  <Box flexShrink={1}>{details(subRuns(line, true))}</Box>
                </Box>
              )
            })
          )}
        </Box>
      )
      if (!e.props.isCollapsed) stage = { requestId: e.requestId, sprites }

      return tree
    }

    if (!Svg) {
      // Terminal without room for pictures: few rows. The main agent takes two rows, the 5-hour caption and glyph at the right of the
      // first; each sub-agent one row; five or more (or too little room) fold into one row of dots.
      const main = (
        <Box key="main" flexDirection="row" gap={1}>
          {dot(undefined, isMainActive)}
          <Box flexDirection="column" flexGrow={1} flexShrink={1}>
            {headline(name)}
            {details(mainRuns)}
          </Box>
        </Box>
      )
      if (lines.length === 0) return main
      if (lines.length >= 5 || lines.length + 2 > e.props.maxRows) {
        return (
          <Box flexDirection="column">
            {main}
            <Box key="team" paddingLeft={2}>
              <Text wrap="truncate-end" maxLines={1}>
                {lines.map(({ a }) => dot(a, a.status === 'running'))}
                {' '}
                {summary()}
              </Text>
            </Box>
          </Box>
        )
      }

      return (
        <Box flexDirection="column">
          {main}
          {lines.map(line => (
            <Box key={line.a.id} flexDirection="row" gap={1} paddingLeft={line.depth * 2}>
              {dot(line.a, line.a.status === 'running')}
              <Box flexShrink={1}>{title(sentence(line.a.name))}</Box>
              <Box flexShrink={1}>{details(subRuns(line, true))}</Box>
            </Box>
          ))}
        </Box>
      )
    }

    // A large icon with two small lines beside it: which job, who, and what it is doing right now. The main
    // agent's text column runs to the end of the row, with the 5-hour caption and glyph at the right end of its title row.
    const row = (key: string, text: string, info: Run[], source: string, depth: number) => (
      <Box key={key} flexDirection="row" gap={1} paddingLeft={depth * 4} alignItems="center">
        <Svg source={source} alt={text} width={depth === 0 ? 52 : 42} />
        <Box flexDirection="column" flexGrow={depth === 0 ? 1 : 0} flexShrink={1} minWidth={0}>
          {depth === 0 ? headline(text) : title(text)}
          {details(info)}
        </Box>
      </Box>
    )
    const main = row('main', name, mainRuns, look(undefined, isMainActive).source, 0)

    // From five sub-agents (or when the rows do not fit) they all become one row of small Clawds: none is dropped.
    if (lines.length >= 5 || lines.length + 1 > e.props.maxRows) {
      return (
        <Box flexDirection="column">
          {main}
          <Box key="team" flexDirection="row" flexWrap="wrap" gap={1} paddingLeft={4} alignItems="center">
            {lines.map(({ a }) => (
              <Svg key={a.id} source={look(a, a.status === 'running').source} alt={a.name} width={32} />
            ))}
          </Box>
          <Box key="names" paddingLeft={4}>
            <Text size="caption" wrap="truncate-end" maxLines={1}>
              {summary()}
            </Text>
          </Box>
        </Box>
      )
    }

    return (
      <Box flexDirection="column">
        {main}
        {lines.map(line => {
          const isActive = line.a.status === 'running'
          return row(line.a.id, sentence(line.a.name), subRuns(line, false), look(line.a, isActive).source, line.depth)
        })}
      </Box>
    )
  })
}
