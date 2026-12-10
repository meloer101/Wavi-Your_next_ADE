// Inputs and outputs of the built-in browser's rules (PRD F17 · 浏览器, v1.298, v1.300) for the native app's Swift port
// to replay (PRD §6.21: the TS implementation is the behaviour reference until N5): src/shared/browser.ts's address and
// page parts, partition.ts's worktree id, file-scheme.ts's pure parts, remembered.ts's sanitizeRemembered, the
// view-model's port tags and the terminal's openableUrl. This test recomputes them, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/browser/browser-rules.vectors.test.ts` writes it after a deliberate
// change. Replayed by mac/WaviPackage/Tests/WaviKitTests/BrowserRulesTests.swift. Text is recorded in both languages.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import {
  decidePopup,
  fileUrl,
  isAllowedUrl,
  isFileUrl,
  isHtmlFile,
  isLoopbackHost,
  localPortOf,
  pageScope,
  parseAddress,
  splitUrl,
  type ListeningPort
} from '@shared/browser'
import { withLang, type Lang } from '@shared/i18n'
import { emptyHint, isOpenPort, portText } from '../../renderer/panels/browser/view-model'
import { openableUrl } from '../../renderer/terminal/links'
import { fileRequestAllowed, isInside, mimeOf, parseFileAddress, parseRange } from './file-scheme'
import { worktreeKey } from './partition'
import { sanitizeRemembered } from './remembered'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/browser-rules.json')

/** URLs every URL rule reads: what agents and dev servers print, and the parser's edges this port covers. */
const URLS = [
  'http://localhost:5173',
  'http://localhost:5173/',
  'HTTP://LocalHost:5173/Path?Q=1#H',
  'https://example.com',
  'https://example.com:443/a',
  'http://example.com:80/',
  'http://example.com:080/',
  'https://example.com:8443/x/y?z#w',
  'http://127.0.0.1:3000/',
  'http://127.1/',
  'http://0x7f.0.0.1/',
  'http://2130706433/',
  'http://1.2.3.256/',
  'http://1.2.3.4.5/',
  'http://foo.1/',
  'http://[::1]:8080/',
  'https://[0:0::1]:443/',
  'http://[::ffff:127.0.0.1]/',
  'http://[2001:DB8::1]/',
  'http://[::1/',
  'http://[]/',
  'http://0.0.0.0:8000/',
  'http://app.localhost:3000/',
  'http://my-app.local:3000/',
  'http://site.test/',
  'http://192.168.1.5:3000/',
  'http://10.0.0.2/',
  'http://172.16.0.1/',
  'http://172.32.0.1/',
  'http://169.254.1.1/',
  'http://u:p@host/x',
  'http://a/b/./c/../d',
  'http://a/%2e%2E/b',
  'http://a/b/..',
  'http://a/x^y{}|`',
  'http://a/ü?ö#ä',
  'http://a/ x?q="a b\'#f g`',
  'http:\\\\h\\p',
  'http://LOCAL%68ost:080/',
  'http://a b/',
  'http://a:99999/',
  'http://a:/',
  'http://a?x',
  'http://a#',
  'http://',
  'https:///x',
  'ws://localhost:3000/hmr',
  'wavi-file://0123456789abcdef/index.html',
  'wavi-file://0123456789abcdef/sub%20dir/a.html?x=1#top',
  'wavi-file://0123456789ABCDEF/index.html',
  'wavi-file://0123456789abcdef/a%2Fb.html',
  'wavi-file://0123456789abcdef/../x',
  'wavi-file://0123456789abcdef/%2e%2e/x',
  'wavi-file://0123456789abcdef/a/%2E/b',
  'wavi-file://0123456789abcdef/%E4%B8%AD%E6%96%87.html',
  'wavi-file://0123456789abcdef/%FF.html',
  'wavi-file://0123456789abcdef/a%5Cb',
  'wavi-file://0123456789abcdef/a%00b',
  'wavi-file://0123456789abcdef',
  'wavi-file://0123456789abcdef/',
  'wavi-file:///x',
  'wavi-file://short/x',
  'file:///etc/passwd',
  'javascript:alert(1)',
  'data:text/html,hi',
  'about:blank',
  'mailto:a@b.c',
  'chrome://settings',
  'localhost:3000',
  'example.com',
  '',
  ' ',
  'not a url',
  '  https://example.com/  '
]

const ADDRESSES = [
  '5173',
  ':5173',
  ':5173/path?q',
  '0',
  '65535',
  '65536',
  '99999',
  '123456',
  'localhost:3000/x',
  'localhost',
  '127.0.0.1:8080',
  '192.168.1.5:3000',
  '10.0.0.2',
  'app.localhost:5173',
  'my-app.local',
  'site.test/x',
  'example.com',
  'example.com/path?q=1#h',
  'https://example.com',
  'http://example.com',
  'HTTPS://Example.COM/A',
  'file:///etc/passwd',
  'javascript:alert(1)',
  'chrome://settings',
  'about:blank',
  'wavi-file://0123456789abcdef/index.html',
  'hello world',
  'a\tb',
  '',
  '   ',
  '  example.com  ',
  'x'.repeat(8193),
  '[::1]:3000',
  'user@host.com',
  'host:abc',
  'a:b',
  'ftp://files.example.com'
]

const HOSTNAMES = ['localhost', 'LOCALHOST', 'app.localhost', 'localhost.evil.com', '127.0.0.1', '127.1.2.3', '127.0.0', '128.0.0.1', '::1', '[::1]', '[::2]', '0.0.0.0', 'my.local', 'site.test', '192.168.1.5', 'evil-localhost', 'a.LOCALHOST', '']

const PATHS = ['index.html', 'a.HTM', 'x/y.htm', 'a.html.txt', 'a.xhtml', '.html', 'a.css', 'A.JS', 'm.mjs', 'x.json', 'a.svg', 'a.png', 'a.jpeg', 'a.woff2', 'a.wasm', 'a.map', 'a.unknown', 'noext', '.env', '.env.local', 'dir/.env', 'a.', '..a', 'dir.d/file', 'a.b/', 'video.MP4', 'doc.pdf', 'data.csv']

const FILE_URLS: Array<[string, string]> = [
  ['0123456789abcdef', 'index.html'],
  ['0123456789abcdef', '/sub dir//a b.html'],
  ['0123456789abcdef', '中文/文件.html'],
  ['0123456789abcdef', "a#b?c%d&e'f(g)*!~.html"],
  ['0123456789abcdef', ''],
  ['0123456789abcdef', '///']
]

const INSIDE: Array<[string, string]> = [
  ['/w', '/w'],
  ['/w', '/w/a'],
  ['/w', '/wx'],
  ['/w/', '/w/a'],
  ['/w', '/'],
  ['/a/b', '/a/b/c/d'],
  ['/a/b', '/a/bc/d']
]

const RANGES: Array<[string | null, number]> = [
  [null, 100],
  ['', 100],
  ['bytes=0-9', 100],
  ['bytes=10-', 100],
  ['bytes=-10', 100],
  ['bytes=-0', 100],
  ['bytes=-200', 100],
  ['bytes=0-999', 100],
  ['bytes=100-', 100],
  ['bytes=50-40', 100],
  ['bytes=-', 100],
  ['bytes=0-0', 0],
  ['bytes=-5', 0],
  [' bytes=1-2 ', 100],
  ['bytes=1-2,4-5', 100],
  ['items=1-2', 100],
  ['bytes=a-b', 100]
]

const REQUESTS: Array<[string, string, string | undefined]> = [
  ['mainFrame', 'wavi-file://0123456789abcdef/a.html', undefined],
  ['script', 'wavi-file://0123456789abcdef/a.js', 'wavi-file://0123456789abcdef/index.html'],
  ['script', 'wavi-file://0123456789abcdef/a.js', 'wavi-file://fedcba9876543210/index.html'],
  ['script', 'wavi-file://0123456789abcdef/a.js', 'http://localhost:5173/'],
  ['xhr', 'wavi-file://0123456789abcdef/a.json', undefined],
  ['subFrame', 'wavi-file://0123456789abcdef/a.html', 'wavi-file://0123456789abcdef/index.html'],
  ['image', 'wavi-file://0123456789abcdef/../a.png', 'wavi-file://0123456789abcdef/index.html']
]

const port = (p: number, host = 'localhost', label = ''): ListeningPort => ({ port: p, pid: 1, host, label })
const PORTS: ListeningPort[] = [port(5173, 'localhost', 'vite'), port(3000), port(3000, '192.168.1.5', 'next'), port(4000, '[fe80::1]'), port(80), port(443)]
const PAGE_URLS = ['http://localhost:5173/', 'http://127.0.0.1:5173/x', 'http://localhost:3000/a?b', 'http://192.168.1.5:3000/', 'https://localhost:5173/', 'http://[fe80::1]:4000/', 'http://localhost/', 'https://localhost/', 'http://example.com:3000/', '', 'not a url']

const POPUPS = [
  { url: 'http://localhost:5173/b', pageUrl: 'http://localhost:5173/a', disposition: 'foreground-tab', lastInputAt: 0, lastExternalAt: 0, now: 5000 },
  { url: 'https://example.com/', pageUrl: 'http://localhost:5173/a', disposition: 'foreground-tab', lastInputAt: 4500, lastExternalAt: 0, now: 5000 },
  { url: 'https://example.com/', pageUrl: 'http://localhost:5173/a', disposition: 'foreground-tab', lastInputAt: 3000, lastExternalAt: 0, now: 5000 },
  { url: 'https://example.com/', pageUrl: 'http://localhost:5173/a', disposition: 'foreground-tab', lastInputAt: 4500, lastExternalAt: 4800, now: 5000 },
  { url: 'https://accounts.example.com/', pageUrl: 'https://app.example.com/', disposition: 'new-window', lastInputAt: 4500, lastExternalAt: 0, now: 5000 },
  { url: 'https://accounts.example.com/', pageUrl: 'https://app.example.com/', disposition: 'new-window', lastInputAt: 0, lastExternalAt: 0, now: 5000 },
  { url: 'http://127.0.0.1:9000/', pageUrl: 'https://example.com/', disposition: 'foreground-tab', lastInputAt: 0, lastExternalAt: 0, now: 5000 },
  { url: 'javascript:alert(1)', pageUrl: 'http://localhost/', disposition: 'new-window', lastInputAt: 4500, lastExternalAt: 0, now: 5000 },
  { url: 'wavi-file://0123456789abcdef/b.html', pageUrl: 'wavi-file://0123456789abcdef/a.html', disposition: 'foreground-tab', lastInputAt: 0, lastExternalAt: 0, now: 5000 },
  { url: 'wavi-file://0123456789abcdef/b.html', pageUrl: 'http://localhost:5173/', disposition: 'new-window', lastInputAt: 4500, lastExternalAt: 0, now: 5000 },
  { url: 'https://example.com/', pageUrl: '', disposition: 'foreground-tab', lastInputAt: 4500, lastExternalAt: 0, now: 5000 }
]

const REMEMBERED: unknown[] = [
  null,
  [],
  'x',
  { '/w/a': { url: 'http://localhost:5173/', mobile: true }, 'rel/path': { url: 'http://localhost/' }, '/w/b': { url: 'file:///etc' }, '/w/c': { url: 'https://x.dev/', mobile: 'yes' }, '/w/d': 'http://x/', '/w/e': { url: 5 }, '/w/f': { url: 'wavi-file://0123456789abcdef/a.html', mobile: false } },
  Object.fromEntries(Array.from({ length: 205 }, (_, i) => [`/w/${i}`, { url: `http://localhost:${3000 + i}/` }]))
]

const WORKTREES = ['/Users/me/code/app', '/Users/me/code/app/', '/tmp/wavi check/中文', '/']

function compute(lang: Lang): unknown {
  return withLang(lang, () => ({
    parseAddress: ADDRESSES.map((input) => ({ input, out: parseAddress(input) })),
    emptyHint: [true, false].map((hasPorts) => ({ hasPorts, out: emptyHint(hasPorts ? PORTS : []) }))
  }))
}

function computeRules(): unknown {
  return {
    urls: URLS.map((url) => ({
      url,
      allowed: isAllowedUrl(url),
      file: isFileUrl(url),
      split: splitUrl(url),
      localPort: localPortOf(url),
      scope: pageScope(url),
      openable: openableUrl(url),
      fileAddress: parseFileAddress(url)
    })),
    loopback: HOSTNAMES.map((hostname) => ({ hostname, out: isLoopbackHost(hostname) })),
    paths: PATHS.map((path) => ({ path, html: isHtmlFile(path), mime: mimeOf(path) })),
    fileUrl: FILE_URLS.map(([id, path]) => ({ id, path, out: fileUrl(id, path) })),
    inside: INSIDE.map(([root, target]) => ({ root, target, out: isInside(root, target) })),
    ranges: RANGES.map(([header, size]) => ({ header, size, out: parseRange(header, size) })),
    requests: REQUESTS.map(([resourceType, url, initiator]) => ({ resourceType, url, initiator: initiator ?? null, out: fileRequestAllowed({ resourceType, url }, initiator) })),
    ports: PORTS.map((p) => ({ port: p, text: portText(p), open: PAGE_URLS.map((pageUrl) => ({ pageUrl, out: isOpenPort(p, pageUrl) })) })),
    popups: POPUPS.map((input) => ({ input, out: decidePopup(input) })),
    remembered: REMEMBERED.map((input) => ({ input, out: [...sanitizeRemembered(input)].map(([worktree, page]) => ({ worktree, ...page })) })),
    worktreeKey: WORKTREES.map((worktree) => ({ worktree, out: worktreeKey(worktree) })),
    zh: compute('zh'),
    en: compute('en')
  }
}

describe('browser rule vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/browser-rules.json is what the TS computes', () => {
    const now = JSON.stringify(computeRules(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
