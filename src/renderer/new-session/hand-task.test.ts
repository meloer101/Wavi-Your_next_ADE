import { beforeEach, describe, expect, it, vi } from 'vitest'

const calls: string[] = []
const worktree = vi.hoisted(() => ({ made: Promise.resolve(true) }))

vi.mock('../dispatch/store', () => ({ setLaunch: (id: string, launch: { initialPrompt: string; byUser?: boolean }) => calls.push(`launch ${id} ${launch.initialPrompt} ${launch.byUser}`) }))
vi.mock('../session-io', () => ({
  whenAgentReady: async (id: string) => void calls.push(`ready ${id}`),
  submitPrompt: async (id: string, text: string) => void calls.push(`submit ${id} ${text}`)
}))
vi.mock('../state/workspace', () => ({ useWorkspace: { getState: () => ({ patchSession: () => {} }) } }))
vi.mock('./creation', () => ({ startEagerly: (id: string) => calls.push(`start ${id}`), whenWorktreeReady: () => worktree.made }))

const { sendFirstMessage } = await import('./hand-task')

const settle = () => new Promise((resolve) => setTimeout(resolve))

beforeEach(() => {
  calls.length = 0
  worktree.made = Promise.resolve(true)
})

describe('sendFirstMessage', () => {
  it('starts the session at once and puts the message on its launch', () => {
    sendFirstMessage('s', 'claude', 'cli', '修登录')
    expect(calls).toEqual(['start s', 'launch s 修登录 true'])
  })

  it('keeps a message that begins with - from reading as an option on a command line', () => {
    sendFirstMessage('s', 'pi', 'cli', '- 修登录')
    sendFirstMessage('g', 'claude', 'gui', '- 修登录')
    expect(calls).toEqual(['start s', 'launch s  - 修登录 true', 'start g', 'launch g - 修登录 true'])
  })

  it('types it into an agent that takes none on its command line, once the worktree is there', async () => {
    let done = (_made: boolean): void => {}
    worktree.made = new Promise((resolve) => (done = resolve))
    sendFirstMessage('s', 'goose', 'cli', '修登录')
    await settle()
    expect(calls).toEqual(['start s'])
    done(true)
    await settle()
    expect(calls).toEqual(['start s', 'ready s', 'submit s 修登录'])
  })

  it('types nothing when the worktree could not be made, and nothing for a terminal', async () => {
    worktree.made = Promise.resolve(false)
    sendFirstMessage('s', 'goose', 'cli', '修登录')
    sendFirstMessage('t', 'shell', 'cli', '修登录')
    await settle()
    expect(calls).toEqual(['start s'])
  })
})
