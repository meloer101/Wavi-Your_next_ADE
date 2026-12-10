// Inputs and outputs of browser.ts's port scanning parts (F14: ps / lsof parsing, the process tree, tag labels, the
// agent-CLI filter, merging and change detection) for the native app's Swift port to replay (PRD §6.21: the TS
// implementation is the behaviour reference until N5). This test recomputes them, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/browser.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/ListeningPortsTests.swift. Numbers that JSON cannot hold (NaN, the
// infinities) are written as their names.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { AGENT_SPECS } from './agents'
import { isAgentCli, mergePorts, parseLsofListen, parsePs, portsChanged, portUrl, processTree, serverLabel, sessionListener, type ListeningPort, type ProcessInfo } from './browser'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/browser-ports.json')

const PS_OUTPUTS = [
  ['  100     1 -zsh', '  200   100 node /x/node_modules/.bin/vite --port 5173', '  300   200 esbuild --service', '  400     1 other', ''].join('\n'),
  '',
  '\n\n',
  '1 0 /sbin/launchd',
  '1 0',
  '1 0 ',
  '12 34',
  '\t7\t8\targs  with   spaces  \t',
  'x 1 2 bad pid',
  '-1 2 negative',
  '1.5 2 fraction',
  '5 6 line with a carriage return\r',
  '5 6 trailing CR is fine here\r\n6 7 next',
  '  9 10  nbsp-padded args ',
  ' 11 12 nbsp before the pid',
  '13　14　ideographic space',
  '15 16 line separator',
  '０1 2 full-width digit',
  '00017 00018 leading zeros',
  '19 20 中文 参数 🚀',
  '21 21 own parent'
]

const proc = (pid: number, ppid: number, args = ''): ProcessInfo => ({ pid, ppid, args })

// [processes, root]
const TREES: Array<[ProcessInfo[], number]> = [
  [parsePs(PS_OUTPUTS[0] ?? ''), 100],
  [parsePs(PS_OUTPUTS[0] ?? ''), 200],
  [parsePs(PS_OUTPUTS[0] ?? ''), 999],
  [parsePs(PS_OUTPUTS[0] ?? ''), 1],
  [[], 5],
  [[proc(1, 2, 'a'), proc(2, 1, 'b')], 1],
  [[proc(1, 2, 'a'), proc(2, 3, 'b'), proc(3, 1, 'c'), proc(4, 3, 'd')], 2],
  [[proc(7, 7, 'self parent'), proc(8, 7, 'child')], 7],
  [[proc(5, 1, 'first'), proc(5, 1, 'second'), proc(6, 5, 'child')], 5],
  [[proc(10, 1, 'root'), proc(11, 10, 'a'), proc(12, 10, 'b'), proc(13, 11, 'aa'), proc(14, 12, 'ba'), proc(15, 13, 'aaa'), proc(11, 12, 'dup pid')], 10],
  [[proc(0, 0, 'kernel'), proc(1, 0, 'launchd'), proc(2, 1, 'x')], 0],
  [[proc(20, 1, 'x'), proc(21, 20, 'y')], 21]
]

const LSOF_OUTPUTS = [
  ['p200', 'f21', 'n127.0.0.1:5173', 'f22', 'n[::1]:5173', 'p300', 'f9', 'n*:6006', ''].join('\n'),
  '',
  ['p1', 'n192.168.1.5:3000', 'n[fe80::1]:4000'].join('\n'),
  ['p1', 'n192.168.1.5:3000', 'n[::]:3000'].join('\n'),
  ['p1', 'n[::]:3000', 'p2', 'n192.168.1.5:3000'].join('\n'),
  ['p1', 'n10.0.0.2:3000', 'p2', 'n10.0.0.3:3000', 'p3', 'n0.0.0.0:3000', 'p4', 'n*:3000'].join('\n'),
  ['p1', 'n*:0', 'n*:65535', 'n*:65536', 'n*:99999999999999999999', 'n*:-1', 'n*:', 'n*:80a', 'n*:0080'].join('\n'),
  ['n*:3000', 'p0', 'n*:3001', 'p-4', 'n*:3002', 'p', 'n*:3003', 'p 12 ', 'n*:3004'].join('\n'),
  ['pabc', 'n*:4000', 'p5', 'n*:4000', 'n*:4001'].join('\n'),
  ['p1.5', 'n*:4100', 'p0x10', 'n*:4101', 'p1e3', 'n*:4102', 'pInfinity', 'n*:4103', 'p+7', 'n*:4104'].join('\n'),
  ['p9', 'n127.0.0.1:1', 'n127.1.2.3:2', 'n::1:3', 'n[::ffff:127.0.0.1]:4', 'n::ffff:127.0.0.1:5', 'nlocalhost:6', 'n[localhost]:7', 'n128.0.0.1:8', 'n127:9', 'n[127.0.0.1]:10'].join('\n'),
  ['p9', 'n[2001:db8::1]:443', 'n2001:db8::2:8443', 'nfe80::1%en0:4000', 'n[fe80::1%lo0]:4001', 'nhost.local:4002', 'n:4003', 'n[]:4004', 'n[:4005', 'n]:4006', 'n[[::]]:4007'].join('\n'),
  ['p9', 'n*:3000\r', 'n*:3001 ', 'n *:3002', 'n*:3003 ', 'N*:3004', 'nx:3005->y:80', 'n*:3006:3007'].join('\n'),
  ['p9', 'n*:９０', 'n*:٣٠٠٠', 'nhost:30'].join('\n'),
  ['p9', 'fcwd', 'tIPv4', 'n*:8080', 'p10', 'f3', 'n127.0.0.1:8080', 'p11', 'n[::1]:8080'].join('\n'),
  ['p3', 'n*:3000', 'p2', 'n*:2000', 'p1', 'n*:1000', 'p4', 'n*:2500'].join('\n'),
  'p1\r\nn*:3000\r\n'
]

const port = (p: number, pid: number, host = 'localhost', label = ''): ListeningPort => ({ port: p, pid, host, label })
const vite = port(5173, 200, 'localhost', 'vite')
const api = port(3000, 201, '192.168.1.5', '')
const v6 = port(4000, 202, '[fe80::1]', 'next')

const PORT_URLS: ListeningPort[] = [vite, api, v6, port(1, 1), port(65535, 9, 'host.local', 'x')]

const MERGES: ListeningPort[][][] = [
  [],
  [[]],
  [[vite, api], [v6]],
  [[vite], [port(5173, 999, '10.0.0.1', 'other')]],
  [[port(5173, 999, '10.0.0.1', 'other')], [vite]],
  [[v6, vite, api], [], [api, port(80, 5)]],
  [[port(3000, 1), port(3000, 2)]]
]

const SERVER_ARGS = [
  'node /x/node_modules/.bin/vite --port 5173',
  'node /x/node_modules/next/dist/server/lib/start-server.js',
  'node /x/node_modules/@storybook/cli/bin/index.js dev -p 6006',
  '/usr/local/bin/caddy run',
  'node server.js',
  'python3 -m http.server 8000',
  'vite',
  'VITE --host',
  'Node /X/Node_Modules/.Bin/Vite',
  'node /x/vitest/run.js',
  'node /x/my-vite/run.js',
  'node /x/vite-plugin/run.js',
  'node /x/@vite/cli.js',
  'node /x/vite.config.js',
  'node /x/viteapp',
  'npx next dev',
  'node nextjs',
  'node /x/.next/server.js',
  'bunx astro dev',
  'deno run -A npm:astro',
  'npm exec remix-serve',
  'webpack-dev-server --port 8080',
  'node webpack serve',
  'parcel index.html',
  'node expo start',
  'wrangler dev',
  'jupyter-lab --no-browser',
  '/usr/bin/python3 /usr/local/bin/jupyter lab',
  'ruby bin/rails server',
  'python manage.py runserver # django',
  'python -m django runserver',
  'flask run',
  'uvicorn app:app',
  'gunicorn -w 4 app:app',
  'hugo server',
  'jekyll serve',
  'storybook dev',
  'node x storybook\tdev',
  ...knownServerArgs(),
  'node',
  'bun run dev',
  'deno task dev',
  'python',
  'python3',
  'python3.12 -m http.server',
  '/opt/homebrew/bin/python3.12 app.py',
  'python2 -m SimpleHTTPServer',
  'pythonw app.py',
  'python-dev app.py',
  'ruby -run -e httpd',
  'java -jar app.jar',
  'php -S localhost:8000',
  'sh -c serve',
  'bash run.sh',
  'zsh -c x',
  'fish -c x',
  '/usr/sbin/httpd -D FOREGROUND',
  'Postgres -D /usr/local/var/postgres',
  '/Applications/Some App.app/Contents/MacOS/Some App',
  'averyveryverylongbinarynamethatgoeson --flag',
  'ÄÖÜ-server',
  'İstanbul-server',
  'ΣΊΣΥΦΟΣ',
  '服务器 --port 1',
  '🚀🚀🚀🚀🚀🚀🚀🚀🚀 x',
  '',
  ' ',
  '  node vite',
  '\tleading-tab',
  '/',
  'a/',
  '/usr/bin/',
  'x y',
  'trailing/vite'
]

function knownServerArgs(): string[] {
  return ['storybook', 'vite', 'next', 'nuxt', 'astro', 'remix', 'webpack', 'parcel', 'expo', 'wrangler', 'jupyter', 'rails', 'django', 'flask', 'uvicorn', 'gunicorn', 'hugo', 'jekyll'].flatMap((name) => [
    `node /x/${name}/bin.js`,
    `${name}@1.0.0`,
    `@scope/${name}`,
    `node ${name}-cli`,
    `node x${name}`,
    `node ${name}x`
  ])
}

const AGENT_BINARY_NAMES = [...new Set(Object.values(AGENT_SPECS).flatMap((spec) => [spec.binary, ...(spec.tui ? [spec.tui.binary] : [])]))]

const AGENT_ARGS = [
  ...AGENT_BINARY_NAMES.flatMap((name) => [name, `/usr/local/bin/${name} --flag`, `  ${name}\t-x`, `${name}x`, `x${name}`, `node /x/${name}`, name.toUpperCase()]),
  '/Users/m/.local/share/claude/versions/2.1.310',
  '/Users/m/.local/share/claude/versions/2.1.310 --resume abc',
  'claude/versions/2.1',
  'claude/2.1',
  'claude/2',
  '/x/claude/versions/2.1.',
  '/x/claude/versions/2..1',
  '/x/claude/versions/v2.1',
  '/x/claude/versions/２.1',
  '/x/claude-code/versions/2.1.3',
  '/x/Claude/versions/2.1.3',
  '/x/versions/2.1.3',
  '2.1.3',
  'claude --resume',
  'claude',
  'codex',
  'node /x/node_modules/.bin/vite --port 5173',
  'node server.js',
  '/usr/local/bin/caddy run',
  '',
  '   ',
  '/',
  '/usr/local/bin/',
  'claude --resume',
  '　codex'
]

const SL_PORTS = [vite, api, v6, port(8080, 200, 'localhost', 'second of pid 200')]
const SESSION_PIDS: unknown[] = [201, 200, 202, 999, 0, -1, -201, 1.5, 200.0, NaN, Infinity, '201', null, undefined, true, 2 ** 53]

const CHANGES: Array<[ListeningPort[], ListeningPort[]]> = [
  [[], []],
  [[vite], [vite]],
  [[vite, api], [api, vite]],
  [[vite], []],
  [[], [vite]],
  [[vite], [{ ...vite, label: 'other' }]],
  [[vite], [{ ...vite, pid: 201 }]],
  [[vite], [{ ...vite, host: '127.0.0.1' }]],
  [[vite], [{ ...vite, port: 5174 }]],
  [[vite, vite], [vite, api]],
  [[vite, api], [vite, vite]],
  [[port(1, 2, 'a', 'b:c')], [port(1, 2, 'a:b', 'c')]],
  [[vite, api, v6], [v6, api, vite]]
]

/** NaN and the infinities as their names, which JSON cannot hold. */
function json(value: unknown): string {
  return JSON.stringify(value, (_key, v: unknown) => (typeof v === 'number' && !Number.isFinite(v) ? String(v) : v), 2) + '\n'
}

function compute(): unknown {
  return {
    agentBinaries: AGENT_BINARY_NAMES,
    parsePs: PS_OUTPUTS.map((input) => ({ input, out: parsePs(input) })),
    processTree: TREES.map(([processes, root]) => ({ processes, root, out: processTree(processes, root) })),
    parseLsofListen: LSOF_OUTPUTS.map((input) => ({ input, out: parseLsofListen(input) })),
    portUrl: PORT_URLS.map((p) => ({ port: p, out: portUrl(p) })),
    mergePorts: MERGES.map((lists) => ({ lists, out: mergePorts(lists) })),
    serverLabel: SERVER_ARGS.map((args) => ({ args, out: serverLabel(args) })),
    isAgentCli: AGENT_ARGS.map((args) => ({ args, out: isAgentCli(args) })),
    // A pid JSON cannot hold (undefined) is written as the string "undefined"; strings, null and booleans as they are.
    sessionListener: SESSION_PIDS.map((pid) => ({ ports: SL_PORTS, pid: pid === undefined ? 'undefined' : pid, kind: typeof pid, out: sessionListener(SL_PORTS, pid) })),
    portsChanged: CHANGES.map(([a, b]) => ({ a, b, out: portsChanged(a, b) }))
  }
}

describe('browser port vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/browser-ports.json is what the TS computes', () => {
    const now = json(compute())
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
