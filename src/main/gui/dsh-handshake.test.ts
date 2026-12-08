// The real DeepSeek Harness through Wavi's own GUI launch code and ACP driver: `initialize` + `session/new` against a
// scratch DSH_HOME, no prompt sent, no tokens. Skipped where dsh is not installed (neither on PATH nor in the desktop
// app's bundle).
import { spawn } from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import type { GuiConfigOption, GuiEvent } from '@shared/gui-chat'
import { launchPermissionOf } from '@shared/gui-agents'
import { agentBinaryPath } from '../agents-installed'
import { createAcpDriver } from './acp-driver'
import { isRec, type DriverIO } from './driver'
import { guiArgv, guiEnv } from './launch'

const dsh = agentBinaryPath('dsh', process.env.PATH ?? '')

describe.skipIf(dsh === null)('dsh --profile acp (the installed one)', () => {
  it('answers initialize and session/new with the model and reasoning_effort pickers', async () => {
    const home = mkdtempSync(join(tmpdir(), 'wavi-dsh-'))
    const cwd = mkdtempSync(join(tmpdir(), 'wavi-dsh-cwd-'))
    const argv = guiArgv({ agent: 'dsh', realCwd: cwd, launch: { permission: 'ask' } })!
    const child = spawn(dsh!, argv.slice(1), { cwd, env: { ...process.env, ...guiEnv('dsh', 'ask'), DSH_HOME: home }, stdio: ['pipe', 'pipe', 'ignore'] })
    let config: GuiConfigOption[] = []
    let session: string | undefined
    let failure: string | undefined
    let ready = false
    const io: DriverIO = {
      write: (message) => child.stdin.write(`${JSON.stringify(message)}\n`),
      emit: (events: GuiEvent[]) => {
        for (const event of events) if (event.type === 'config') config = event.config
      },
      ready: () => {
        ready = true
      },
      agentSession: (id) => {
        session = id
      },
      title: () => {},
      context: () => {},
      turnEnd: () => {},
      fail: (reason) => {
        failure = reason
      },
      image: () => Promise.resolve(null),
      relaunch: () => Promise.resolve(false)
    }
    const driver = createAcpDriver(io, { cwd, clientVersion: '0.0.0-test', label: 'DeepSeek Harness', permission: 'ask', launchPermission: launchPermissionOf('dsh') })
    let buffer = ''
    child.stdout.setEncoding('utf8')
    child.stdout.on('data', (chunk: string) => {
      buffer += chunk
      for (let end = buffer.indexOf('\n'); end >= 0; end = buffer.indexOf('\n')) {
        const line = buffer.slice(0, end)
        buffer = buffer.slice(end + 1)
        try {
          const message: unknown = JSON.parse(line)
          if (isRec(message)) driver.line(message, false)
        } catch {
          // not JSON: dsh's own log line
        }
      }
    })
    try {
      driver.start()
      const end = Date.now() + 40_000
      while (!ready && failure === undefined && Date.now() < end) await new Promise((resolve) => setTimeout(resolve, 100))
      expect(failure).toBeUndefined()
      expect(ready).toBe(true)
      expect(session).toBeTruthy()
      expect(config.find((o) => o.category === 'model')?.values.length).toBeGreaterThan(0)
      expect(config.find((o) => o.id === 'reasoning_effort')?.values.map((v) => v.value)).toEqual(expect.arrayContaining(['off', 'low', 'high', 'max']))
      expect(config.find((o) => o.category === 'permission')?.values.map((v) => v.value)).toEqual(['ask', 'full-access'])
    } finally {
      child.kill('SIGKILL')
      rmSync(home, { recursive: true, force: true })
      rmSync(cwd, { recursive: true, force: true })
    }
  }, 60_000)
})
