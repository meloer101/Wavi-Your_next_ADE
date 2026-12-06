// When main forgets a session's Claude inbox (src/main/dispatch): on its end, on a respawn of its id, and for what the
// pty daemon no longer runs when the app connects. Electron, hooks and the daemon are stubbed.
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { IPC } from '@shared/ipc'
import type { HostEvent } from '../../pty-host/protocol'

const forgetInbox = vi.fn()
const keepInboxesOf = vi.fn()
let onEvent: (event: HostEvent) => void
let daemonUp = true
const handlers = new Map<string, (...args: unknown[]) => unknown>()
const listed = [{ id: 'running', pid: 1 }]
const screen = { data: '', cols: 80, rows: 24 } as unknown as Extract<HostEvent, { type: 'attached' }>['screen']

vi.mock('electron', () => ({
  app: { on: () => {}, getPath: () => '/nowhere', getVersion: () => '0' },
  ipcMain: { handle: (channel: string, handler: (...args: unknown[]) => unknown) => handlers.set(channel, handler), on: () => {} },
  utilityProcess: { fork: () => ({ on: () => {}, postMessage: () => {}, kill: () => {} }) }
}))
vi.mock('../dispatch', () => ({ forgetInbox, keepInboxesOf, dispatchLaunchFor: async () => null, leaderArgsFor: async () => [] }))
vi.mock('../hooks', () => ({
  adoptAgentSession: () => {},
  armStartWatchdog: () => {},
  endAgentSession: () => {},
  handleRelayedHook: () => {},
  piGatePath: () => '',
  prepareAgentLaunch: async () => null,
  prepareShellLaunch: async () => null,
  recordMissedInbox: async () => {},
  setHookTarget: () => {}
}))
vi.mock('../repo-scripts', () => ({ approvedScript: async () => null, portFor: () => null }))
vi.mock('./daemon-client', () => ({
  daemonLocation: () => ({ dir: '/nowhere' }),
  openDaemon: async (options: { handlers: { onEvent: (event: HostEvent) => void } }) => {
    if (!daemonUp) throw new Error('no daemon')
    onEvent = options.handlers.onEvent
    return { sessions: listed, hooks: null, pipes: true, post: () => {}, close: () => {} }
  }
}))

async function boot(): Promise<void> {
  vi.resetModules()
  const { registerPtyHandlers } = await import('./index')
  registerPtyHandlers()
  await new Promise((resolve) => setTimeout(resolve, 0))
}

describe('forgetting inboxes', () => {
  beforeEach(() => {
    daemonUp = true
    forgetInbox.mockClear()
    keepInboxesOf.mockClear()
  })

  it('prunes to the daemon’s sessions on connect, not when the daemon cannot be reached', async () => {
    await boot()
    expect(keepInboxesOf.mock.calls).toEqual([[listed]])
    keepInboxesOf.mockClear()
    daemonUp = false
    vi.spyOn(console, 'error').mockImplementationOnce(() => {})
    await boot()
    expect(keepInboxesOf).not.toHaveBeenCalled()
  })

  it('forgets on an exit (a terminal’s or a pipe’s), an attach to an ended session and a miss, not on a live attach', async () => {
    await boot()
    onEvent({ type: 'exit', id: 'a', exitCode: 0 })
    onEvent({ type: 'pipe-exit', id: 'g', exitCode: 0, stderr: '' })
    onEvent({ type: 'attached', id: 'b', pid: 1, seq: 0, screen, exit: { exitCode: 1 } })
    onEvent({ type: 'attach-miss', id: 'c' })
    onEvent({ type: 'attached', id: 'running', pid: 1, seq: 0, screen })
    expect(forgetInbox.mock.calls.map((c) => c[0])).toEqual(['a', 'g', 'b', 'c'])
  })

  it('forgets when an id is spawned again', async () => {
    await boot()
    const owner = { once: () => {}, send: () => {}, isDestroyed: () => false }
    void (handlers.get(IPC.ptySpawn)!({ sender: owner }, { sessionId: 's1', cwd: '/tmp', cols: 80, rows: 24 }) as Promise<unknown>).catch(() => {})
    expect(forgetInbox).toHaveBeenCalledWith('s1')
    // Answered, so no timeout is left waiting.
    await new Promise((resolve) => setTimeout(resolve, 0))
    onEvent({ type: 'spawned', id: 's1', pid: 2 })
  })
})
