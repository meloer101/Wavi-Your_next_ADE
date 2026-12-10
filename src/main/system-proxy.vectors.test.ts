// Inputs and outputs of system-proxy.ts (`scutil --proxy` and PAC answers read, the variables a proxy gives, putting
// them into an environment, and what following the system proxy leaves in one), for the native app's Swift port to
// replay (PRD §6.21: the TS implementation is the behaviour reference until N5).
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/system-proxy.vectors.test.ts` writes the file after a deliberate
// change. Replayed by mac/WaviPackage/Tests/WaviKitTests/SystemProxyTests.swift (the pure part) and
// mac/WaviPackage/Tests/WaviCoreTests/SystemProxyFollowerTests.swift (following).
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { applyProxyEnv, followSystemProxy, hasProxyEnv, parseScutilProxy, proxyEnv, proxyOfPac, type SystemProxy } from './system-proxy'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/system-proxy.json')

const ALL_ON = `<dictionary> {
  ExceptionsList : <array> {
    0 : *.local
    1 : 169.254/16
    2 : <local>
    3 : my host
  }
  FTPPassive : 1
  HTTPEnable : 1
  HTTPPort : 7890
  HTTPProxy : 127.0.0.1
  HTTPSEnable : 1
  HTTPSPort : 7890
  HTTPSProxy : 127.0.0.1
  SOCKSEnable : 1
  SOCKSPort : 7891
  SOCKSProxy : 127.0.0.1
}
`

const PAC_ONLY = `<dictionary> {
  ExceptionsList : <array> {
    0 : *.corp
  }
  ProxyAutoConfigEnable : 1
  ProxyAutoConfigURLString : http://wpad/proxy.pac
}
`

// [name, scutil --proxy output]
const SCUTIL: Array<[string, string]> = [
  ['all on', ALL_ON],
  ['nothing', '<dictionary> {\n  FTPPassive : 1\n}\n'],
  ['empty', ''],
  ['https only', '<dictionary> {\n  HTTPSEnable : 1\n  HTTPSPort : 443\n  HTTPSProxy : proxy.corp\n}\n'],
  ['http without a port', '<dictionary> {\n  HTTPEnable : 1\n  HTTPProxy : proxy.corp\n}\n'],
  ['an empty port', '<dictionary> {\n  HTTPEnable : 1\n  HTTPPort :  \n  HTTPProxy : proxy.corp\n}\n'],
  ['switched off', '<dictionary> {\n  HTTPEnable : 0\n  HTTPPort : 80\n  HTTPProxy : proxy.corp\n}\n'],
  ['enabled without a host', '<dictionary> {\n  HTTPSEnable : 1\n  HTTPSPort : 80\n}\n'],
  ['a blank host', '<dictionary> {\n  HTTPSEnable : 1\n  HTTPSProxy :    \n}\n'],
  ['PAC only', PAC_ONLY],
  ['PAC with a proxy too', `${PAC_ONLY}\n  HTTPEnable : 1\n  HTTPProxy : h\n`],
  ['PAC switched off', '<dictionary> {\n  ProxyAutoConfigEnable : 0\n}\n'],
  ['carriage returns', '<dictionary> {\r\n  HTTPEnable : 1\r\n  HTTPPort : 8080\r\n  HTTPProxy : h\r\n}\r\n'],
  ['tabs and wide spaces before keys', '\tHTTPEnable : 1\n　HTTPProxy : h \n'],
  ['the first of a repeated key', 'HTTPEnable : 1\nHTTPProxy : first\nHTTPProxy : second\n'],
  ['a key inside another word', 'XHTTPEnable : 1\nHTTPProxy : h\n'],
  ['a different separator', 'HTTPEnable: 1\nHTTPProxy : h\n'],
  ['exceptions with blanks and odd lines', 'ExceptionsList : <array> {   0 : same-line\n  1 :   \n  x : y\n  12 : twelve \n  3 :  spaced  \n}\nHTTPSEnable : 1\nHTTPSProxy : h\n'],
  ['exceptions cut at the first brace', 'ExceptionsList : <array> {\n  0 : a}b\n  1 : c\n}\n'],
  ['exceptions without a closing brace', 'ExceptionsList : <array> {\n  0 : a\n'],
  ['line separators', 'HTTPEnable : 1 HTTPProxy : h HTTPPort : 1\n'],
  ['CJK host', 'HTTPSEnable : 1\nHTTPSProxy : 代理.例子\n']
]

const PAC: string[] = [
  'PROXY 10.0.0.1:8080; DIRECT',
  'DIRECT',
  '',
  'HTTPS secure:443',
  'SOCKS5 s:1080; PROXY p:1',
  'SOCKS s:1080',
  'DIRECT; PROXY p:2',
  '  PROXY   spaced:3  ;',
  'PROXY',
  'proxy lower:1; PROXY upper:2',
  'PROXY\ttab:4',
  'PROXY a:1 extra',
  ';;PROXY late:5'
]

const PROXIES: Array<Pick<SystemProxy, 'https' | 'http' | 'socks'> & { exceptions?: string[] }> = [
  {},
  { exceptions: ['*.local'] },
  { https: 'h:1' },
  { http: 'h:2' },
  { https: 'a:1', http: 'b:2' },
  { socks: 's:3' },
  { https: 'h:1', socks: 's:3', exceptions: ['*.local', '169.254/16', '<local>', 'a b', 'localhost', '*.local', '', '*.', 'x.*'] },
  { https: '', http: '' }
]

// [name, env, next, ownNoProxy]
const APPLY: Array<[string, Record<string, string>, Record<string, string>, string | undefined]> = [
  ['fills an empty env', {}, proxyEnv({ https: 'h:1' }), undefined],
  ['takes out what is gone', proxyEnv({ https: 'h:1', socks: 's:2' }), {}, undefined],
  ['keeps other variables', { PATH: '/bin', HOME: '/h', HTTPS_PROXY: 'old' }, proxyEnv({ http: 'p:1' }), undefined],
  ['merges the own bypass list', {}, proxyEnv({ https: 'h:1' }), '.corp,10.0.0.0/8'],
  ['keeps the own bypass list with no proxy', { NO_PROXY: 'x' }, {}, 'own'],
  ['an empty own bypass list', {}, proxyEnv({ https: 'h:1' }), ''],
  ['empty values are set', {}, { HTTPS_PROXY: '', all_proxy: 'a' }, undefined]
]

const HAS: Array<Record<string, string>> = [{}, { HTTPS_PROXY: 'x' }, { https_proxy: '' }, { all_proxy: 'y' }, { NO_PROXY: 'z' }, { HTTP_PROXY: '', http_proxy: 'p' }]

// [name, env at launch, scutil at launch, scutil a moment later, the PAC answer (undefined: no resolver)]
const FOLLOW: Array<[string, Record<string, string>, string | null, string | null, string | undefined]> = [
  ['a proxy at launch', {}, ALL_ON, ALL_ON, undefined],
  ['the proxy goes away', {}, ALL_ON, '<dictionary> {\n}\n', undefined],
  ['the user set a proxy', { HTTPS_PROXY: 'mine' }, ALL_ON, ALL_ON, undefined],
  ['an empty proxy variable does not count', { https_proxy: '' }, ALL_ON, ALL_ON, undefined],
  ['the user set a bypass list', { no_proxy: 'own.corp' }, ALL_ON, ALL_ON, undefined],
  ['scutil fails at launch', {}, null, ALL_ON, undefined],
  ['scutil fails later', {}, ALL_ON, null, undefined],
  ['PAC resolved', {}, PAC_ONLY, PAC_ONLY, 'PROXY pac:8080; DIRECT'],
  ['PAC resolved to direct', { HTTP_PROXY: '' }, PAC_ONLY, PAC_ONLY, 'DIRECT'],
  ['PAC without a resolver', {}, PAC_ONLY, PAC_ONLY, undefined],
  ['PAC resolver fails', {}, PAC_ONLY, PAC_ONLY, 'throw'],
  ['proxy at launch, PAC later', {}, ALL_ON, PAC_ONLY, 'SOCKS5 s:1']
]

async function follow([name, start, sync, later, pac]: (typeof FOLLOW)[number]) {
  const env: NodeJS.ProcessEnv = { ...start }
  const stop = followSystemProxy(
    env,
    {
      readSync: () => sync,
      read: () => Promise.resolve(later),
      ...(pac === undefined ? {} : { resolvePac: () => (pac === 'throw' ? Promise.reject(new Error('no')) : Promise.resolve(pac)) })
    },
    3_600_000
  )
  const afterLaunch = { ...env }
  await new Promise((resolve) => setTimeout(resolve, 0))
  stop()
  return { name, env: start, sync, later, ...(pac === undefined ? {} : { pac }), afterLaunch, afterRead: { ...env } }
}

async function compute() {
  const following = []
  for (const item of FOLLOW) following.push(await follow(item))
  return {
    scutil: SCUTIL.map(([name, text]) => ({ name, text, out: parseScutilProxy(text) })),
    pac: PAC.map((answer) => ({ answer, out: proxyOfPac(answer) })),
    env: PROXIES.map((proxy) => ({ proxy, out: proxyEnv(proxy) })),
    apply: APPLY.map(([name, env, next, own]) => {
      const out: NodeJS.ProcessEnv = { ...env }
      applyProxyEnv(out, next, own)
      return { name, env, next, ...(own === undefined ? {} : { own }), out }
    }),
    has: HAS.map((env) => ({ env, out: hasProxyEnv(env) })),
    follow: following
  }
}

describe('system proxy vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/system-proxy.json is what the TS computes', async () => {
    const now = JSON.stringify(await compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
