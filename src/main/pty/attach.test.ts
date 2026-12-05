// An attach the daemon is slow to answer (PRD §6.8): it is waited for while the daemon lists the session, and a late
// reply never detaches a newer process under the id. Electron, hooks and the daemon are stubbed.
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { IPC } from '@shared/ipc'
import type { HostEvent, HostRequest, HostSessionInfo } from '../../pty-host/protocol'

let onEvent: (event: HostEvent) => void
let posted: HostRequest[] = []
const handlers = new Map<string, (...args: unknown[]) => unknown>()
const screen = { data: '', cols: 80, rows: 24 } as unknown as Extract<HostEvent, { type: 'attached' }>['screen']

vi.mock('electron', () => ({
  app: { on: () => {}, getPath: () => '/nowhere', getVersion: () => '0' },
  ipcMain: { handle: (channel: string, handler: (...args: unknown[]) => unknown) => handlers.set(channel, handler), on: () => {} },
  utilityProcess: { fork: () => ({ on: () => {}, postMessage: () => {}, kill: () => {} }) }
}))
vi.mock('../dispatch', () => ({ forgetInbox: () => {}, keepInboxesOf: () => {}, dispatchLaunchFor: async () => null, leaderArgsFor: async () => [] }))
vi.mock('../hooks', () => ({
  adoptAgentSession: () => {},
  armStartWatchdog: () => {},
  endAgentSession: () => {},
  handleRelayedHook: () => {},
  piGatePath: () => '',
  prepareAgentLaunch: async () => null,
  prepareShellLaunch: async () => null,
  setHookTarget: () => {}
}))
vi.mock('../repo-scripts', () => ({ approvedScript: async () => null, portFor: () => null }))
vi.mock('./daemon-client', () => ({
  daemonLocation: () => ({ dir: '/nowhere' }),
  openDaemon: async (options: { handlers: { onEvent: (event: HostEvent) => void } }) => {
    onEvent = options.handlers.onEvent
    return { sessions: [], hooks: null, pipes: true, post: (m: HostRequest) => posted.push(m), close: () => {} }
  }
}))

const owner = { once: () => {}, send: () => {}, isDestroyed: () => false }
const alive: HostSessionInfo[] = [{ id: 's1', pid: 7 }]
const attached: HostEvent = { type: 'attached', id: 's1', pid: 7, seq: 3, screen }

async function boot() {
  vi.resetModules()
  const index = await import('./index')
  index.registerPtyHandlers()
  await vi.advanceTimersByTimeAsync(0)
  posted = []
  return index
}

/** Starts an attach and reports what it resolved to (`undefined` while waiting). */
async function attach(): Promise<{ result: unknown }> {
  const state: { result: unknown } = { result: undefined }
  void (handlers.get(IPC.ptyAttach)!({ sender: owner }, 's1') as Promise<unknown>).then((r) => (state.result = r))
  await vi.advanceTimersByTimeAsync(0)
  return state
}

const answerList = async (sessions: HostSessionInfo[]): Promise<void> => {
  onEvent({ type: 'sessions', sessions })
  await vi.advanceTimersByTimeAsync(0)
}
const types = (): string[] => posted.map((m) => m.type)

beforeEach(() => vi.useFakeTimers())
afterEach(() => vi.useRealTimers())

describe('attachKeepsWaiting', () => {
  it('waits for a listed, running session up to the cap, and for nothing else', async () => {
    const { attachKeepsWaiting, ATTACH_MAX_WAIT_MS } = await boot()
    expect(attachKeepsWaiting('s1', 5_000, alive)).toBe(true)
    expect(attachKeepsWaiting('s1', 5_000)).toBe(true)
    expect(attachKeepsWaiting('s1', ATTACH_MAX_WAIT_MS, alive)).toBe(false)
    expect(attachKeepsWaiting('s1', ATTACH_MAX_WAIT_MS)).toBe(false)
    expect(attachKeepsWaiting('s1', 5_000, [])).toBe(false)
    expect(attachKeepsWaiting('s1', 5_000, [{ id: 's1', pid: 7, exit: { exitCode: 0 } }])).toBe(false)
  })
})

describe('a slow attach', () => {
  it('is waited for while the daemon lists the session', async () => {
    await boot()
    const state = await attach()
    await vi.advanceTimersByTimeAsync(5_000)
    expect(types()).toEqual(['attach', 'list'])
    await answerList(alive)
    await vi.advanceTimersByTimeAsync(2_000)
    onEvent(attached)
    await vi.advanceTimersByTimeAsync(0)
    expect(state.result).toMatchObject({ pid: 7, seq: 3 })
    expect(types()).not.toContain('detach')
  })

  it('is given up when the daemon no longer lists it, and the late reply detaches', async () => {
    await boot()
    const state = await attach()
    await vi.advanceTimersByTimeAsync(5_000)
    await answerList([])
    expect(state.result).toBeNull()
    onEvent(attached)
    expect(types()).toContain('detach')
  })

  it('is given up after 60 s even when no list is answered', async () => {
    await boot()
    const state = await attach()
    await vi.advanceTimersByTimeAsync(59_999)
    expect(state.result).toBeUndefined()
    await vi.advanceTimersByTimeAsync(1)
    expect(state.result).toBeNull()
  })

  it('does not detach the process spawned over the id meanwhile', async () => {
    const { lateAttachNeedsDetach } = await boot()
    expect(lateAttachNeedsDetach(new Map([['s1', {}]]), 's1')).toBe(false)
    expect(lateAttachNeedsDetach(new Map(), 's1')).toBe(true)
    await attach()
    await vi.advanceTimersByTimeAsync(5_000)
    await answerList([])
    void (handlers.get(IPC.ptySpawn)!({ sender: owner }, { sessionId: 's1', cwd: '/tmp', cols: 80, rows: 24 }) as Promise<unknown>).catch(() => {})
    await vi.advanceTimersByTimeAsync(0)
    onEvent(attached)
    expect(types()).not.toContain('detach')
    onEvent({ type: 'spawned', id: 's1', pid: 8 })
  })
})
