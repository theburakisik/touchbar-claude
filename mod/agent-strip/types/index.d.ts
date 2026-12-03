export type Agent = {
  id: string
  name: string
  type: string
  status: string
  parentId: string
  model: string
}

// Each open sub-agent's palette slot (PALETTE) and the moment it joined the strip; `next`: the next slot.
export type Paint = { slots: Record<string, { slot: number; since: number }>; next: number }

declare module 'claude-code' {
  interface PluginState {
    'agent-strip': {
      agents: Agent[]
      isMainBusy: boolean
      doing: Record<string, string>
      job: string
      paint: Paint
      dial: string
      pie: string
      asking: Record<string, string>
    }
  }
}
