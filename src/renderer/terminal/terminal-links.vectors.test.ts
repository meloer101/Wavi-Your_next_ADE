// Inputs and outputs of the terminal's file input and link detection (attachments.ts, links.ts, file-links.ts and the
// input-line text of send-protocol.ts) for the native app's Swift port to replay (PRD §6.21: the TS implementation is
// the behaviour reference until N5): the text the paperclip, a paste or a drop puts into a session for each agent,
// 插入路径到终端's text, the plain-text URLs and the path candidates found in terminal lines (CJK lines included).
// `WAVI_WRITE_VECTORS=1 npx vitest run src/renderer/terminal/terminal-links.vectors.test.ts` writes the file after a
// deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/TerminalLinksTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { claudeOrCodex, CLI_AGENTS } from '@shared/agents'
import { inputLineText, normalizeSendText } from '@shared/send-protocol'
import { attachmentInput, imageExtension, insertablePath, isDragTempPath, shellEscapePath } from './attachments'
import { cellText, findPathCandidates, pathLabel, resolvedCandidates } from './file-links'
import { openableUrl, URL_PATTERN } from './links'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/terminal-links.json')

const PATHS = [
  '/Users/m/a.png',
  '/Users/m/My Screenshots/截屏 2026-12-12 10.31.04.png',
  '/tmp/it\'s "quoted" (1).txt',
  '/tmp/a&b;c|d$e`f*g?h[i]j{k}l~m!n#o<p>q\\r',
  '/Users/m/文档/说明.md',
  '/tmp/emoji 😀.png',
  '/tmp/folder/',
  '/tmp/tab\there',
  '/tmp/new\nline',
  'relative/path.txt',
  '',
  '/tmp/a_b-c.d/e:f@g%h+i=j,k'
]

const PATH_SETS: string[][] = [
  ['/Users/m/a.png'],
  ['/Users/m/a.png', '/Users/m/My Screenshots/截屏 2026-12-12 10.31.04.png'],
  ['/Users/m/project/src', '/Users/m/b.pdf', '/Users/m/c.jpg'],
  ['relative/x', '/tmp/new\nline'],
  ['relative/x', '/ok/one.txt'],
  []
]

const INSERTS: Array<{ path: string; dir: boolean }> = [
  { path: 'src/app.ts', dir: false },
  { path: 'src/renderer', dir: true },
  { path: 'docs/说明 文件.md', dir: false },
  { path: 'a\tb\r\nc\u0007d', dir: false }
]

const LINES = [
  'VITE v6.3.1  ready in 412 ms',
  '  ➜  Local:   http://localhost:5173/',
  'see https://example.com/a.',
  'open https://x.com/a。现在可以了',
  '链接：https://example.com/路径/a 和更多',
  'https://en.wikipedia.org/wiki/Foo_(bar) and (https://a.dev/x)',
  'trailing https://a.dev/x?y=1&z=2#frag, then',
  'HTTPS://UPPER.CASE/PATH and Http://mixed.case/no',
  'two: http://a.test:8080/p?q=1 https://b.test/path/to.html!',
  'star https://a.dev/x* and bang https://a.dev/y!',
  '“https://a.dev/quoted”…',
  'https://a.dev/[1]/b] https://a.dev/c~',
  'not a url: ftp://x.dev/a file:///etc/hosts localhost:3000',
  'src/renderer/tabs.ts:19:5  \'worktreeId\' is defined but never used',
  'Edited src/renderer/tabs.ts (+42 -6)',
  'Ran npx vitest run src/renderer/tabs.test.ts',
  '⎿  src/renderer/tabs.test.ts (6 tests) 14ms',
  'edited src/app.ts and README.md',
  'src/a.ts(42,5): error TS2304',
  'src/a.ts(3)',
  'see src/a.ts#L7',
  './docs/PRD.md:10:5: warning',
  '@src/a.ts mentioned',
  '修改了src/app.ts中的函数',
  '说明/a.md 和 docs/说明.md 已更新',
  '見る：src/日本語.ts、そして',
  '/Users/m/project/src/main.ts:12 absolute',
  '../up/one.rs, ../../two.go;',
  'error: something happened',
  '... . .. ./ ../',
  'version 1.2.3 and file.tar.gz',
  'C:\\Windows\\path.txt',
  'x'.repeat(1030) + '.ts',
  Array.from({ length: 40 }, (_, i) => `f${i}.ts`).join(' '),
  '│ src/box.ts │ ● done',
  'path/with/trailing/slash/ and dir/',
  'src/a.ts:0 src/b.ts:7:0 src/c.ts:',
  '中文src/app.ts',
  'src/app.ts中文',
  '한국어src/한국.ts입니다',
  ''
]

const CELL_ROWS: Array<Array<{ chars: string; width: number }>> = [
  [
    { chars: 'a', width: 1 },
    { chars: '中', width: 2 },
    { chars: '', width: 0 },
    { chars: 'b', width: 1 }
  ],
  [
    { chars: '', width: 1 },
    { chars: '😀', width: 2 },
    { chars: '', width: 0 },
    { chars: 'x', width: 1 }
  ],
  []
]

const URL_ALL = new RegExp(URL_PATTERN.source, 'gu')

function compute() {
  return {
    escape: PATHS.map((path) => ({ path, out: shellEscapePath(path), insertable: insertablePath(path) })),
    attachments: PATH_SETS.flatMap((paths) =>
      [...CLI_AGENTS, 'shell', null].flatMap((agent) =>
        [true, false].map((bracketed) => ({ paths, agent, bracketed, out: attachmentInput(paths, claudeOrCodex(agent), bracketed) }))
      )
    ),
    inserts: INSERTS.flatMap(({ path, dir }) =>
      [true, false].map((bracketed) => {
        const body = normalizeSendText(`@${path}${dir ? '/' : ''} `)
        return { path, dir, bracketed, out: body === '' ? '' : inputLineText(body, bracketed) }
      })
    ),
    dragTemp: [
      '/var/folders/xy/T/TemporaryItems/NSIRD_screencaptureui_abc/Screenshot.png',
      '/var/folders/xy/T/TemporaryItems/NSIRD_x/',
      '/var/folders/xy/T/TemporaryItems/other/Screenshot.png',
      '/Users/m/Desktop/Screenshot.png'
    ].map((path) => ({ path, out: isDragTempPath(path) })),
    images: ['image/png', 'IMAGE/JPEG', 'image/gif', 'image/webp', 'image/tiff', 'text/plain', ''].map((mime) => ({ mime, out: imageExtension(mime) })),
    openable: [
      'http://localhost:5173',
      ' https://claude.ai/artifact/abc ',
      'https://a.dev/x?y=1#z',
      'HTTPS://UPPER.CASE/PATH',
      'file:///etc/passwd',
      'javascript:alert(1)',
      'localhost:5173',
      '',
      `https://a.dev/${'x'.repeat(9000)}`
    ].map((text) => ({ text, out: openableUrl(text) })),
    lines: LINES.map((text) => {
      const resolved = findPathCandidates(text).map((c) => (c.path.includes('src') ? c.path : null))
      return {
        text,
        urls: [...text.matchAll(URL_ALL)].map((m) => ({ start: m.index, end: m.index + m[0].length, url: m[0], open: openableUrl(m[0]) })),
        candidates: findPathCandidates(text),
        resolved,
        taken: resolvedCandidates(findPathCandidates(text), resolved).map(({ candidate, path }) => ({ start: candidate.start, end: candidate.end, path }))
      }
    }),
    labels: [
      ['src/a.ts', null, null],
      ['src/a.ts', 19, null],
      ['src/a.ts', 19, 5],
      ['src/a.ts', null, 5]
    ].map(([path, line, column]) => ({ path, line, column, out: pathLabel(path as string, line as number | null, column as number | null) })),
    cells: CELL_ROWS.map((cells) => ({ cells, out: cellText(cells) }))
  }
}

describe('terminal-links vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/terminal-links.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
