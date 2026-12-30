import { expect, test } from 'claude-code/testing'
import type { TestBody } from 'claude-code/testing'

import { assign, CELLS, clawd, colour, fiveHour, gauge, parts, PERIOD, PIES, ROUTINE, sentence, termFrame, tone } from './register'

const STRIP = (surface: 'desktop' | 'terminal', maxRows = 4, bodyColumns = 80) =>
  ({
    plugin: 'agent-strip',
    component: 'AbovePrompt',
    surface,
    props: {
      hasSurvey: false,
      isCollapsed: false,
      isWorking: false,
      maxRows,
      bodyColumns,
      scroll: { offset: 0, bodyRows: maxRows },
      view: {},
    },
  }) as const

const agent = (id: string, description: string, parentId?: string, status = 'running') =>
  ({
    id,
    description,
    type: 'general-purpose',
    status,
    model: 'claude-haiku-4-5-20251001',
    parentId,
    kind: 'local_agent' as const,
    taskStatus: status,
  }) as never

const NOW = new Date(2026, 0, 15, 12).getTime()

// The engine answers a fresh session: a title, a model, a 5-hour window, the given agents.
// `resetsAt` may be a function, for a window that changes during the test; `used` the percent used.
const engine = (
  on: Parameters<TestBody>[1],
  list: never[],
  resetsAt?: string | (() => string | undefined),
  used: () => number = () => 42,
) => {
  let timers = 0
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('turn.start', (_, e) => ({ turnId: e.turnId }))
  on('clock.now', () => ({ value: NOW }))
  on('clock.every', () => (timers++, { value: undefined }))
  on('session.info', () => ({ value: { transcriptPath: '/t.jsonl' } as never }))
  on('process.run', () => ({
    value: {
      exitCode: 0,
      stdout: '{"type":"ai-title","aiTitle":"refactor auth module"}\n',
      stderr: '',
      isStdoutTruncated: false,
      isStderrTruncated: false,
    },
  }))
  on('session.model', () => ({ value: 'claude-sonnet-5-5' }))
  const window = () => {
    const at = typeof resetsAt === 'function' ? resetsAt() : resetsAt
    return at ? [{ kind: 'five_hour' as const, percentUsed: used(), resetsAt: at }] : []
  }
  on('session.usage', () => ({
    value: { startedAt: 0, context: { tokens: 0, window: 0 }, rateLimits: window() } as never,
  }))
  on('session.measure', (_, e) => ({ changed: e.changed }))
  on('agent.list', () => ({ value: list }))

  return () => timers
}

const texts = async (mounted: { findAll: (q: { type: 'Text' }) => Promise<{ text?: string }[]> }) =>
  (await mounted.findAll({ type: 'Text' })).map(t => t.text ?? '')

test('desktop strip: a Clawd per agent, labelled lines with the new hierarchy', async ($, on) => {
  const timers = engine(on, [agent('a', 'write tests'), agent('b', 'review the diff', 'a')])

  await $.session.start({ cwd: '/w', surface: 'desktop', isInteractive: true })
  await $.turn.start({ text: 'a', turnId: 't1' })
  await $.turn.start({ text: 'b', turnId: 't2' })
  // Two timers, set once: agents every 2 s and the 5-hour limit once a minute.
  expect(timers()).toBe(2)

  const strip = await $.ui.mount(STRIP('desktop'))
  const icons = await strip.findAll({ type: 'Svg' })
  expect(icons.length).toBe(3)
  // Main agent coral, each sub-agent its own colour (a sub-agent's sub-agent too); all animated, with cheeks.
  const sources = icons.map(i => String(i.props.source))
  expect(sources.map(s => /<rect fill="(#[0-9A-F]{6})"/.exec(s)?.[1])).toEqual(['#D77757', '#8E7CF0', '#26A69A'])
  expect(sources.map(s => s.includes('<animate'))).toEqual([true, true, true])
  expect(sources[0]).toContain('#F2A08C')
  expect(sources[1]).toContain('#C4BAF7')
  // No two agents take the same step at the same moment.
  expect(/begin="([^"]+)"/.exec(sources[1]!)?.[1]).not.toBe(/begin="([^"]+)"/.exec(sources[2]!)?.[1])

  const all = (await texts(strip)).join('\n')
  // Sentence case for titles; role first, brand-cased model, parent, then the action as a clause.
  expect(all).toContain('Refactor auth module')
  expect(all).toContain('Write tests')
  expect(all).toContain('Review the diff')
  expect(all).toContain('Orchestrator · general-purpose · Haiku 4.5 · parent: this chat · working')
  expect(all).toContain('Sub-agent · general-purpose · Haiku 4.5 · parent: Write tests · working')
  expect(all).toContain('Sonnet 5.5')
  expect(all).toContain('Haiku 4.5')
  expect(all).toContain('parent: Write tests')
  expect(all).toContain('parent: this chat')
  // The main role takes the theme's Claude colour, never a hard-coded grey; no 5-hour figures, no caption or glyph.
  const lead = await strip.find({ type: 'Text', text: /^Orchestrator$/ })
  expect(lead?.props.color).toBe('claude')
  expect(all).not.toMatch(/%|[◔◑◕]/)
  await strip.unmount()
})

test('desktop strip: one line, caption and glyph, at the right end of the main title row, gone without figures or once the window ends', async ($, on) => {
  let used = 42
  let resetsAt: string | undefined = new Date(NOW + (2 * 60 + 13) * 60_000).toISOString()
  engine(on, [agent('a', 'write tests')], () => resetsAt, () => used)
  const measure = (at: string | undefined, percent = used) => {
    resetsAt = at
    used = percent
    const rateLimits = at ? [{ kind: 'five_hour' as const, percentUsed: percent, resetsAt: at }] : []
    return $.session.measure({ context: { tokens: 0, window: 0 } as never, rateLimits, changed: ['rateLimits'] })
  }
  await $.session.start({ cwd: '/w', surface: 'desktop', isInteractive: true })

  const strip = await $.ui.mount(STRIP('desktop', 4, 120))
  const clawds = async () => (await strip.findAll({ type: 'Svg' })).map(i => String(i.props.source))
  const glyph = async () => (await strip.findAll({ type: 'Text' })).find(t => /^[○◔◑◕●]$/.test(t.text))
  // One small, quiet line: the words, a muted separator, the percent in digits of one width, the glyph. No time left.
  const limit = await strip.find({ type: 'Text', text: /^5h limit · 42% ◑$/ })
  expect(limit?.props).toMatchObject({ size: 'caption', tabular: true, maxLines: 1 })
  expect((await strip.findAll({ type: 'Text', text: /^(5h limit|42%)$/ })).map(t => t.props.dimColor)).toEqual([true, true])
  expect((await strip.find({ type: 'Text', text: /^ · $/ }))?.props.color).toBe('subtle')
  const all = (await texts(strip)).join('\n')
  expect(all).not.toContain('resets')
  expect(all).not.toMatch(/2h 13m/)
  // 42% used: half a circle in the theme's quiet colour. No bar: the only pictures are the Clawds.
  expect([(await glyph())?.text, (await glyph())?.props.color]).toEqual(['◑', 'inactive'])
  const before = await clawds()
  expect(before.length).toBe(2)
  expect(before.every(s => s.includes('viewBox="0 0 44 30"'))).toBe(true)
  // On the title's line, at the right end and never shrinking; the title gives way first. The details line has
  // nothing on its right.
  expect((await strip.find({ type: 'Text', text: /^Refactor auth module$/ }))?.props.maxLines).toBe(1)
  const boxes = await strip.findAll({ type: 'Box' })
  expect(boxes.find(b => b.text === 'Refactor auth module' && b.props.flexShrink !== undefined)?.props).toEqual({
    flexShrink: 1,
    minWidth: 0,
  })
  expect(boxes.filter(b => b.props.flexShrink === 0).map(b => b.text)).toEqual(['5h limit · 42% ◑'])
  expect(boxes.filter(b => b.props.justifyContent === 'space-between').map(b => b.text)).toEqual([
    'Refactor auth module5h limit · 42% ◑',
  ])

  // The glyph fills with usage; amber from 70% used, red from 90%. The Clawds keep the same source.
  await measure(resetsAt, 75)
  expect(await strip.find({ type: 'Text', text: /^5h limit · 75% ◕$/ })).toBeDefined()
  expect((await glyph())?.props.color).toBe('warning')
  expect(await clawds()).toEqual(before)
  await measure(resetsAt, 95)
  expect([(await glyph())?.text, (await glyph())?.props.color]).toEqual(['●', 'error'])
  expect(await clawds()).toEqual(before)

  // The figures go, the caption and the glyph go; nothing stands in their place.
  await measure(undefined, 42)
  expect(await glyph()).toBeUndefined()
  expect((await texts(strip)).join('\n')).not.toMatch(/5h limit|%/)
  expect(await clawds()).toEqual(before)

  // Back again, then the window passes: no made-up value.
  await measure(new Date(NOW + 45 * 60_000).toISOString())
  expect(await glyph()).toBeDefined()
  await measure(new Date(NOW - 60_000).toISOString())
  expect(await glyph()).toBeUndefined()
  expect((await texts(strip)).join('\n')).not.toMatch(/5h limit|%/)
  expect(await clawds()).toEqual(before)
  await strip.unmount()
})

test('terminal strip without room for pictures: coloured dots, one row per sub-agent, the 5-hour caption and glyph on the right', async ($, on) => {
  engine(
    on,
    [agent('a', 'write tests'), agent('b', 'update docs', undefined, 'waiting')],
    new Date(NOW + (2 * 60 + 13) * 60_000).toISOString(),
  )
  await $.session.start({ cwd: '/w', surface: 'terminal', isInteractive: true })

  const strip = await $.ui.mount(STRIP('terminal', 4, 120))
  expect((await strip.findAll({ type: 'Svg' })).length).toBe(0)
  const dots = (await strip.findAll({ type: 'Text' })).filter(t => t.text === '●' || t.text === '○')
  // Main coral (the theme's own), the running sub-agent in its colour, the waiting one hollow and quiet.
  expect(dots.map(d => [d.text, d.props.color])).toEqual([
    ['●', 'claude'],
    ['●', '#8E7CF0'],
    ['○', 'inactive'],
  ])
  // 42% used: half a circle, in the theme's quiet colour, after a quiet caption; no time left.
  const glyph = (await strip.findAll({ type: 'Text' })).find(t => t.text === '◑')
  expect(glyph?.props.color).toBe('inactive')
  expect((await strip.findAll({ type: 'Box' })).find(b => b.props.flexShrink === 0)?.text).toBe('5h limit · 42% ◑')
  const all = (await texts(strip)).join('\n')
  expect(all).not.toMatch(/resets|2h 13m/)
  // `waiting` is no permission ask: a quiet "waiting", never the word approval.
  expect(all).not.toContain('approval')
  // Top-level sub-agents skip "parent: this chat" on the terminal: the indent says it.
  expect(all).not.toContain('parent: this chat')
  expect((await strip.find({ type: 'Text', text: /^waiting$/ }))?.props.color).toBe('inactive')
  await strip.unmount()

  // A narrow terminal (under 100 columns) drops the words and keeps the percent and the glyph.
  const narrow = await $.ui.mount(STRIP('terminal', 4, 80))
  expect((await narrow.findAll({ type: 'Box' })).find(b => b.props.flexShrink === 0)?.text).toBe('42% ◑')
  expect((await texts(narrow)).join('\n')).not.toContain('5h limit')
  await narrow.unmount()
})

test('an agent waiting on its own background work asks nothing; a real permission prompt shows "awaiting approval"', async ($, on) => {
  // Each Text that carries the text, by colour; filled once the strip is mounted.
  let colours: (text: RegExp) => Promise<unknown[]> = async () => []
  let during: unknown[] = []
  let other: unknown[] = []
  // b ended its turn and waits for its own background render: the engine says `waiting`.
  engine(on, [agent('a', 'write tests'), agent('b', 'render the video', undefined, 'waiting')])
  // The engine asks the person about a's command; the strip is read while the prompt is open, then it is allowed.
  on('tool.check', { tool: 'Bash' }, () => ({ decision: 'ask' as const }))
  on('classic.PermissionRequest', async (_, e) => {
    expect(e.agent_id).toBe('a')
    during = await colours(/^awaiting approval$/)
    other = await colours(/^Sub-agent · general-purpose · Haiku 4\.5 · parent: this chat · waiting$/)
    return { decision: { behavior: 'allow' as const } }
  })
  on('tool.run', () => ({ result: 'ok' }))
  await $.session.start({ cwd: '/w', surface: 'desktop', isInteractive: true })
  const strip = await $.ui.mount(STRIP('desktop', 4, 120))
  colours = async text => (await strip.findAll({ type: 'Text', text })).map(t => t.props.color)

  // 1. Background work: a quiet "waiting", no yellow, no "approval"; its Clawd grey and still.
  expect(await colours(/^Sub-agent · general-purpose · Haiku 4\.5 · parent: this chat · waiting$/)).toHaveLength(1)
  expect(await colours(/^waiting$/)).toEqual(['inactive'])
  expect((await texts(strip)).join('\n')).not.toContain('approval')
  const still = String((await strip.findAll({ type: 'Svg' }))[2]?.props.source)
  expect(still).not.toContain('<animate')
  expect(still).toContain('fill="#8F8A83"')

  // 2. A real permission prompt: while it is open a's row says "awaiting approval" in yellow, b's does not;
  // once it is answered the label goes.
  await ($.tool.call as unknown as (input: object) => Promise<unknown>)({ tool: 'Bash', command: 'ls', agentId: 'a' })
  expect(during).toEqual(['warning'])
  expect(other).toHaveLength(1)
  expect((await texts(strip)).join('\n')).not.toContain('approval')
  expect(await colours(/^Sub-agent · general-purpose · Haiku 4\.5 · parent: this chat · running a command$/)).toHaveLength(1)
  await strip.unmount()
})

test('terminal strip folds five sub-agents into one row of small Clawds', async ($, on) => {
  engine(on, ['a', 'b', 'c', 'd', 'e'].map(id => agent(id, `task ${id}`)))
  await $.session.start({ cwd: '/w', surface: 'terminal', isInteractive: true })

  const strip = await $.ui.mount(STRIP('terminal', 10))
  const all = (await texts(strip)).join('\n')
  expect(all).toContain('5 sub-agents, 5 running')
  expect((await strip.findAll({ type: 'Raster' })).length).toBe(6)
  expect(all).toContain('Task a · Task b · Task c · Task d · Task e')
  // No 5-hour figures: no glyph rather than a made-up one.
  expect(all).not.toMatch(/[◔◑◕]/)
  await strip.unmount()
})

test('the caption and glyph show the share used, only from true figures and before the window ends, and step only when their look would', () => {
  const at = (minutes: number) => new Date(NOW + minutes * 60_000).toISOString()
  const w = (percentUsed: number, minutes = 150) => fiveHour([{ kind: 'five_hour', percentUsed, resetsAt: at(minutes) }], NOW)
  expect(w(42)).toBe(42)
  expect(w(120)).toBe(100)
  // An ended window, missing figures or another limit: no value, so no caption and no glyph.
  expect(w(42, -1)).toBeUndefined()
  expect(fiveHour([{ kind: 'five_hour', percentUsed: 7 }], NOW)).toBeUndefined()
  expect(fiveHour([{ kind: 'seven_day', percentUsed: 7, resetsAt: at(60) }], NOW)).toBeUndefined()
  expect(gauge(undefined)).toBe('')
  // Quarters on the glyph, whole percents (rounded) in the caption: a change below a whole percent changes nothing.
  expect(gauge(w(42))).toBe('2|calm|42')
  expect(gauge(w(42.3))).toBe(gauge(w(41.6)))
  expect(gauge(w(0))).toBe('0|calm|0')
  expect(gauge(w(100))).toBe('4|error|100')
  // Filling up as usage grows: ○ ◔ ◑ ◕ ●.
  expect([0, 20, 42, 70, 95].map(u => PIES[Number(gauge(w(u)).split('|')[0])])).toEqual(['○', '◔', '◑', '◕', '●'])
  // Thresholds: calm, amber from 70%, red from 90%.
  expect([0, 69.9, 70, 89.9, 90, 100].map(tone)).toEqual(['calm', 'calm', 'warning', 'warning', 'error', 'error'])
  expect(gauge(w(72))).toBe('3|warning|72')
  expect(sentence('write tests')).toBe('Write tests')
})

test('a colour stays with its agent for life, a finished agent frees its colour', () => {
  let paint = assign({ slots: {}, next: 0 }, ['a', 'b', 'c'], 1)
  expect(['a', 'b', 'c'].map(id => paint.slots[id]?.slot)).toEqual([0, 1, 2])
  paint = assign(paint, ['a', 'c'], 2)
  paint = assign(paint, ['a', 'c', 'd'], 3)
  // b finished: a and c stay put, the newcomer d takes the next colour, not b's.
  expect(['a', 'c', 'd'].map(id => paint.slots[id]?.slot)).toEqual([0, 2, 3])
  expect(paint.slots.a?.since).toBe(1)
  const many = assign({ slots: {}, next: 0 }, Array.from({ length: 10 }, (_, i) => `x${i}`), 0)
  const fills = Object.values(many.slots).map(s => colour(s.slot)[0])
  expect(new Set(fills).size).toBe(10)
  for (const f of fills) expect(['#D77757', '#F2C230', '#8F8A83']).not.toContain(f)
})

// The Clawd's drawing is the same as before the 5-hour limit came: same markup, character for character.
const hash = (s: string) => {
  let x = 5381
  for (let i = 0; i < s.length; i++) x = ((x * 33) ^ s.charCodeAt(i)) >>> 0
  return x
}

test('the Clawd sources are unchanged', () => {
  expect(hash(clawd('#D77757', '#F2A08C', 0))).toBe(2684605093)
  expect(hash(clawd('#8F8A83', '#8F8A83'))).toBe(1494890291)
  expect(hash(clawd('#8E7CF0', '#C4BAF7', 3.21))).toBe(1662518245)
})

test('an idle Clawd is grey and still; the routine starts and ends standing in the middle', () => {
  const idle = clawd('#8F8A83', '#8F8A83')
  expect(idle).not.toContain('<animate')
  expect(idle).not.toContain('#F2A08C')
  expect(PERIOD).toBeGreaterThan(12)
  expect(JSON.stringify(parts(ROUTINE[0]![0]))).toBe(JSON.stringify(parts(ROUTINE.at(-1)![0])))
  // Every pose stays inside the 44x30 canvas.
  for (const [pose] of ROUTINE)
    for (const [x, y, w, h] of parts(pose))
      if (w) expect(x >= 0 && y >= 0 && x + w <= 44 && y + h <= 30).toBe(true)
})

test('six sub-agents on desktop become one row of small Clawds, none dropped', async ($, on) => {
  engine(on, ['a', 'b', 'c', 'd', 'e', 'f'].map(id => agent(id, `task ${id}`)))
  await $.session.start({ cwd: '/w', surface: 'desktop', isInteractive: true })
  const strip = await $.ui.mount(STRIP('desktop'))
  const icons = await strip.findAll({ type: 'Svg' })
  expect(icons.length).toBe(7)
  const fills = icons.map(i => /<rect fill="(#[0-9A-F]{6})"/.exec(String(i.props.source))?.[1])
  expect(new Set(fills).size).toBe(7)
  const all = (await texts(strip)).join('\n')
  expect(all).toContain('6 sub-agents, 6 running')
  expect(all).toContain('Task a · Task b')
  await strip.unmount()
})

test('terminal strip draws a Clawd of block characters per agent, grey and still when idle', async ($, on) => {
  engine(on, [agent('a', 'write tests'), agent('b', 'update docs', undefined, 'waiting')])
  await $.session.start({ cwd: '/w', surface: 'terminal', isInteractive: true })

  const strip = await $.ui.mount(STRIP('terminal', 7, 120))
  const pictures = await strip.findAll({ type: 'Raster' })
  expect(pictures.map(p => [p.props.columns, p.props.rows])).toEqual([
    [11, 3],
    [7, 2],
    [7, 2],
  ])
  // The foreground of each picture's cells: coral, the first sub-agent colour, grey.
  const ink = pictures.map(p => new Uint32Array(Uint8Array.from(atob(String(p.props.cells)), c => c.charCodeAt(0)).buffer)[1])
  expect(ink).toEqual([0xd77757, 0x8e7cf0, 0x8f8a83])
  expect((await texts(strip)).join('\n')).toContain('Sub-agent · general-purpose · Haiku 4.5 · working')
  await strip.unmount()
})

test('every terminal Clawd frame fills its box exactly', () => {
  for (const size of ['big', 'small'] as const)
    for (let at = 0; at < 12; at += 0.05) {
      const lines = termFrame(size, at)
      expect(lines.length).toBe(CELLS[size].rows)
      for (const line of lines) expect([...line].length).toBe(CELLS[size].columns)
    }
  expect(termFrame('big')).toEqual(termFrame('big', 0))
})
