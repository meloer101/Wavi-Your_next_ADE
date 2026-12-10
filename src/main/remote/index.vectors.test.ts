// What index.ts puts in 设置 · 手机's status (PRD F22): which of the Mac's addresses a phone can reach, the Mac's name
// (`scutil --get ComputerName`, else the host name), the MagicDNS name from `tailscale status --json`, the pairing code
// and link, and the paired devices, for the native app's Swift port to replay (PRD §6.21: the TS implementation is
// the behaviour reference until N5). Electron, the server and the device file are fakes; each case loads index.ts
// afresh. `WAVI_WRITE_VECTORS=1 npx vitest run src/main/remote/index.vectors.test.ts` writes the file after a
// deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/RemoteMacTests.swift.
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterAll, describe, expect, it, vi } from 'vitest'
import { REMOTE_IPC, type RemoteStatus } from '@shared/remote'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/remote-index.json')
const TAILSCALE_CLI = '/usr/local/bin/tailscale'

interface Iface {
  address: string
  family: 'IPv4' | 'IPv6'
  internal: boolean
}

interface Case {
  name: string
  port: number
  enabled: boolean
  /** The server cannot listen: start rejects with this. */
  startError?: string
  interfaces: Iface[]
  /** `tailscale status --json`'s stdout; null: the CLI is not installed. */
  tailscale: string | null
  /** `scutil --get ComputerName`'s stdout; null: it failed. */
  scutil: string | null
  hostname: string
  hasCode: boolean
  locked: boolean
  online: string[]
  devices: Array<{ id: string; name: string; secret: string; lastSeenAt: number | null }>
  /** 设置 · 手机 asked (a code is made when none is showing). */
  withCode: boolean
}

const state = vi.hoisted(() => ({
  current: null as unknown as Case,
  dir: '',
  handlers: new Map<string, (...args: unknown[]) => unknown>()
}))

vi.mock('electron', () => ({
  app: { getPath: () => state.dir, getVersion: () => '1.0.0', on: () => {} },
  ipcMain: {
    handle: (channel: string, fn: (...args: unknown[]) => unknown) => state.handlers.set(channel, fn),
    on: (channel: string, fn: (...args: unknown[]) => unknown) => state.handlers.set(channel, fn)
  }
}))
vi.mock('node:child_process', () => ({
  execFile: (file: string, _args: string[], _options: unknown, done: (error: Error | null, stdout: string) => void) => {
    if (file === '/usr/sbin/scutil') done(state.current.scutil === null ? new Error('scutil failed') : null, state.current.scutil ?? '')
    else if (file === TAILSCALE_CLI) done(null, state.current.tailscale ?? '')
    else done(new Error(`unexpected ${file}`), '')
  }
}))
vi.mock('node:os', async (original) => ({
  ...(await original<typeof import('node:os')>()),
  hostname: () => state.current.hostname,
  networkInterfaces: () => ({ en0: state.current.interfaces })
}))
vi.mock('node:fs', async (original) => {
  const real = await original<typeof import('node:fs')>()
  return { ...real, existsSync: (path: string) => (path.includes('tailscale') || path.includes('Tailscale') ? path === TAILSCALE_CLI && state.current.tailscale !== null : real.existsSync(path)) }
})
vi.mock('../agents-installed', () => ({ detectAgents: async () => ({}) }))
vi.mock('../app-windows', () => ({ appWindows: () => [] }))
vi.mock('../git-graph', () => ({ changes: async () => null, fileDiff: async () => '' }))
vi.mock('../gui', () => ({ answerGuiPrompt: () => false, isGuiSession: () => false, setGuiPrompts: () => {} }))
vi.mock('../hooks', () => ({
  answerFromRemote: async () => false,
  promptHeld: async () => false,
  respondFromRemote: async () => false,
  setRemoteHooks: () => {},
  transcriptSource: () => null
}))
vi.mock('../hooks/agent-title', () => ({ claudeTranscriptPath: () => null, defaultAgentDataDirs: () => ({ claudeProjects: [], codexHome: '' }) }))
vi.mock('../github-board', () => ({ boardDetail: async () => ({}), listBoard: async () => ({}), prStart: async () => ({}) }))
vi.mock('../settings', () => ({
  getSettings: () => ({ remote: { enabled: state.current.enabled, port: state.current.port } }),
  onSettingsChange: () => {}
}))
vi.mock('../worktree-create', () => ({ newSessionInfo: async () => ({}) }))
vi.mock('../worktree-files', () => ({ readSessionFile: async () => ({}) }))
vi.mock('./crypto', () => ({
  identityFromPem: () => ({ publicKey: 'MAC-PUBLIC-KEY' }),
  identityToPem: () => 'pem',
  newIdentity: () => ({ publicKey: 'MAC-PUBLIC-KEY' })
}))
vi.mock('./devices', () => ({
  DeviceStore: class {
    list() {
      return state.current.devices
    }
    remove() {}
  }
}))
vi.mock('./server', () => ({
  RemoteServer: class {
    listening = false
    get pairingLocked() {
      return state.current.locked
    }
    async start() {
      if (state.current.startError) throw new Error(state.current.startError)
      this.listening = true
    }
    async stop() {}
    online() {
      return new Set(state.current.online)
    }
    hasCode() {
      return state.current.hasCode
    }
    pairing() {
      return state.current.locked ? null : { code: '4KX92Q', expiresAt: 1_700_000_300_000 }
    }
    connections() {
      return []
    }
    broadcast() {}
  }
}))

const LAN: Iface = { address: '192.168.1.20', family: 'IPv4', internal: false }
const TS: Iface = { address: '100.101.102.103', family: 'IPv4', internal: false }
const LOOP: Iface = { address: '127.0.0.1', family: 'IPv4', internal: true }
const V6: Iface = { address: 'fe80::1', family: 'IPv6', internal: false }
const ip = (address: string): Iface => ({ address, family: 'IPv4', internal: false })
const DEVICE = { id: 'dev-aaaaaaaa', name: 'iPhone 17', secret: 'x', lastSeenAt: 1_700_000_000_000 }
const NEVER = { id: 'dev-bbbbbbbb', name: 'Old phone', secret: 'y', lastSeenAt: null }
const STATUS = (name: string) => JSON.stringify({ Self: { DNSName: name } })

const BASE: Case = {
  name: 'listening, a LAN address, no code yet',
  port: 7429,
  enabled: true,
  interfaces: [LOOP, LAN, V6],
  tailscale: null,
  scutil: 'Jacoy’s MacBook Pro\n',
  hostname: 'Jacoys-MacBook-Pro.local',
  hasCode: false,
  locked: false,
  online: [],
  devices: [],
  withCode: false
}

const CASES: Case[] = [
  BASE,
  { ...BASE, name: 'off', enabled: false },
  { ...BASE, name: 'off, asked for a code', enabled: false, withCode: true },
  { ...BASE, name: 'the port is taken', startError: 'listen EADDRINUSE: address already in use 0.0.0.0:7429', withCode: true },
  { ...BASE, name: 'asked for a code', withCode: true },
  { ...BASE, name: 'a code is showing', hasCode: true },
  { ...BASE, name: 'locked after wrong codes', withCode: true, locked: true },
  { ...BASE, name: 'another port', port: 8123, withCode: true },
  { ...BASE, name: 'scutil failed: the host name without .local', scutil: null, withCode: true },
  { ...BASE, name: 'scutil printed nothing', scutil: '  \n', withCode: true },
  { ...BASE, name: 'a host name without .local', scutil: null, hostname: 'studio', withCode: true },
  { ...BASE, name: 'a host name with .local inside', scutil: null, hostname: 'a.local.lan', withCode: true },
  { ...BASE, name: 'a long computer name is cut at 80', scutil: `  ${'名'.repeat(90)}  \n`, withCode: true },
  { ...BASE, name: 'Tailscale with a MagicDNS name', interfaces: [LAN, TS], tailscale: STATUS('mac.tail1234.ts.net.'), withCode: true },
  { ...BASE, name: 'Tailscale, a name without the dot', interfaces: [TS, LAN], tailscale: STATUS('mac.ts.net') },
  { ...BASE, name: 'Tailscale, no name', interfaces: [TS], tailscale: STATUS(''), withCode: true },
  { ...BASE, name: 'Tailscale, no Self', interfaces: [TS], tailscale: '{}' },
  { ...BASE, name: 'Tailscale, a number for a name', interfaces: [TS], tailscale: JSON.stringify({ Self: { DNSName: 5 } }) },
  { ...BASE, name: 'Tailscale, not JSON', interfaces: [TS, LAN], tailscale: 'Tailscale is stopped.' },
  { ...BASE, name: 'Tailscale CLI missing', interfaces: [TS, LAN], tailscale: null },
  {
    ...BASE,
    name: 'ranges',
    interfaces: [
      ip('10.0.0.1'), ip('10.255.255.255'), ip('11.0.0.1'), ip('172.15.255.255'), ip('172.16.0.1'), ip('172.31.255.255'), ip('172.32.0.1'),
      ip('192.168.0.1'), ip('192.169.0.1'), ip('100.63.255.255'), ip('100.64.0.1'), ip('100.127.255.255'), ip('100.128.0.1'),
      ip('8.8.8.8'), ip('169.254.1.1'), { address: '10.1.1.1', family: 'IPv4', internal: true }, { address: '::1', family: 'IPv6', internal: true }
    ],
    tailscale: STATUS('box.ts.net.')
  },
  { ...BASE, name: 'no addresses', interfaces: [LOOP], withCode: true },
  { ...BASE, name: 'devices, one online', devices: [DEVICE, NEVER], online: ['dev-aaaaaaaa', 'dev-zzzzzzzz'] },
  { ...BASE, name: 'devices while off', enabled: false, devices: [DEVICE, NEVER], online: ['dev-aaaaaaaa'] }
]

const tick = () => new Promise((resolve) => setImmediate(resolve))

async function statusOf(c: Case): Promise<RemoteStatus> {
  state.current = c
  state.handlers.clear()
  vi.resetModules()
  const { registerRemoteHandlers } = await import('./index')
  registerRemoteHandlers(() => null, () => null)
  for (let i = 0; i < 5; i++) await tick()
  const get = c.withCode ? state.handlers.get(REMOTE_IPC.getStatus) : state.handlers.get(REMOTE_IPC.revoke)
  // `revoke` with no device id answers status(false) and changes nothing.
  return (c.withCode ? get!({}) : get!({}, 42)) as RemoteStatus
}

state.dir = mkdtempSync(join(tmpdir(), 'wavi-remote-index-'))
afterAll(() => rmSync(state.dir, { recursive: true, force: true }))

describe('remote index vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/remote-index.json is what the TS computes', async () => {
    const statuses = []
    for (const c of CASES) statuses.push({ ...c, out: await statusOf(c) })
    const now = JSON.stringify({ tailscaleCli: TAILSCALE_CLI, statuses }, null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
