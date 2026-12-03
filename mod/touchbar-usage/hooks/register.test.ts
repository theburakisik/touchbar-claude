import type { On } from 'claude-code'
import { expect, test } from 'claude-code/testing'

import { displayName } from './register'

const NOW = Date.UTC(2026, 11, 1, 12)

const USAGE = {
  startedAt: 0,
  context: { tokens: 40_000, window: 1_000_000, percent: 4 },
  rateLimits: [
    { kind: 'five_hour', percentUsed: 23.5, resetsAt: '2026-12-01T14:00:00Z' },
    { kind: 'seven_day', percentUsed: 7, resetsAt: '2026-12-05T00:00:00Z' },
  ],
}

const engine = (on: On, usage: object = USAGE, isFailing = false) => {
  const writes: Record<string, unknown>[] = []
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('turn.start', (_, e) => ({ turnId: e.turnId }))
  on('session.measure', (_, e) => ({ changed: e.changed }))
  on('classic.Stop', () => ({}))
  on('session.id', () => ({ value: 'abc-123_X' }))
  on('session.model', () => ({ value: 'claude-opus-5-5' }))
  on('session.usage', () => ({ value: usage as never }))
  on('session.root', () => ({ value: '/home/dev/src/my-app' }))
  on('clock.now', () => ({ value: NOW }))
  on('process.run', (_, e) => {
    if (isFailing) throw new Error('disk full')
    expect(e.argv.slice(0, 2)).toEqual(['/bin/sh', '-c'])
    expect(e.argv[4]).toBe('abc-123_X')
    writes.push(JSON.parse(e.argv[5]!))
    return { value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  })
  return writes
}

test('writes the snapshot the app reads, project name only, nothing invented', async ($, on) => {
  const writes = engine(on)
  await $.session.start({ cwd: '/x', surface: 'desktop', isInteractive: true })

  expect(writes).toEqual([
    {
      session: 'abc-123_X',
      updated: NOW / 1000,
      model: 'Opus 5.5',
      contextUsed: 40_000,
      contextSize: 1_000_000,
      fiveHour: { usedPercent: 23.5, resetsAt: Date.UTC(2026, 11, 1, 14) / 1000 },
      sevenDay: { usedPercent: 7, resetsAt: Date.UTC(2026, 11, 5) / 1000 },
      project: 'my-app',
    },
  ])
})

test('effort comes from the main Stop; subagent turns write nothing', async ($, on) => {
  const writes = engine(on, { startedAt: 0, context: { window: 200_000 }, rateLimits: [] })
  await $.turn.start({ text: '', turnId: 't1', agentId: 'sub' })
  expect(writes).toHaveLength(0)

  await $.classic.Stop({ stop_hook_active: false, effort: { level: 'high' } } as never)
  await $.session.measure({ context: { window: 200_000 }, rateLimits: [], changed: ['context'] })
  expect(writes[1]).toEqual({
    session: 'abc-123_X',
    updated: NOW / 1000,
    model: 'Opus 5.5',
    effort: 'high',
    contextSize: 200_000,
    project: 'my-app',
  })
})

test('a failed write leaves the session alone', async ($, on) => {
  engine(on, USAGE, true)
  expect(await $.session.start({ cwd: '/x', surface: null, isInteractive: false })).toEqual({ cwd: '/x' })
})

test('model ids read as the status line names them', () => {
  expect(displayName('claude-opus-5-5')).toBe('Opus 5.5')
  expect(displayName('claude-haiku-4-5-20251001')).toBe('Haiku 4.5')
  expect(displayName('claude-opus-4-20250514')).toBe('Opus 4')
  expect(displayName('claude-sonnet-5-5[1m]')).toBe('Sonnet 5.5')
  expect(displayName('my-gateway-model')).toBe('my-gateway-model')
})
