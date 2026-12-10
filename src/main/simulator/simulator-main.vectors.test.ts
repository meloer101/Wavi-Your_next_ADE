// Inputs and outputs of the simulator main side's pure parts (validate.ts's value checks, helper.ts's endpoint line and
// CLI path, stream.ts's [tag][JSON] frames and config message, remembered.ts) for the native app's Swift port to replay
// (PRD §6.21). This test recomputes them, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/simulator/simulator-main.vectors.test.ts` writes it after a deliberate
// change. Replayed by mac/WaviPackage/Tests/WaviKitTests/SimulatorTests.swift. Payloads of the wrong JSON type (a
// string coordinate, a missing edge) have no Swift counterpart: the Swift input is typed.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { parseHelperLine, serveSimCliPath } from './helper'
import { sanitizeLastUdid } from './remembered'
import { encodeHid, parseConfigMessage } from './stream'
import { parseScroll, parseTouch, parseUsage } from './validate'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/simulator-main.json')

const UDID = 'D08CB4F0-C5A9-47B3-B65E-B395108FF267'
const OTHER = 'B9FA2F0C-A518-4490-8C4A-7EDE21937603'

/** A number as JSON can hold it: NaN and the infinities as their names. */
const num = (v: number) => (Number.isFinite(v) ? v : String(v))
const accepts = (parse: () => unknown) => {
  try {
    parse()
    return true
  } catch {
    return false
  }
}

const TOUCHES: Array<[number, number, number]> = [
  [0, 1, 3],
  [0.5, 0.5, 0],
  [1.01, 0.5, 0],
  [-0.01, 0.5, 0],
  [Number.NaN, 0.5, 0],
  [0.5, Infinity, 0],
  [0.5, 0.5, 4],
  [0.5, 0.5, 5],
  [0.5, 0.5, -1],
  [0.5, 0.5, 9]
]

const SCROLLS: Array<[number, number, number, number]> = [
  [0, -0.25, 0.5, 0.5],
  [0, 40, 0.5, 0.5],
  [4, -4, 0, 1],
  [4.000001, 0, 0.5, 0.5],
  [Infinity, 0, 0.5, 0.5],
  [Number.NaN, 0, 0.5, 0.5],
  [0, 0, 2, 0.5],
  [0, 0, 0.5, -0.5]
]

const USAGES = [0x04, 0xe7, 0, 0xe8, 1, -4]

function line(fields: Record<string, unknown>): string {
  return JSON.stringify({
    url: 'http://127.0.0.1:3917',
    streamUrl: `http://127.0.0.1:3917/helper/${UDID}/stream.mjpeg`,
    wsUrl: `ws://127.0.0.1:3917/helper/${UDID}/ws`,
    port: 3917,
    device: UDID,
    ...fields
  })
}
const good = line({})

// [name, line, udid]
const LINES: Array<[string, string, string]> = [
  ['the helper line', good, UDID],
  ['another host', good.replaceAll('127.0.0.1', '10.0.0.2'), UDID],
  ['another device', good, OTHER],
  ['not JSON', 'serve-sim starting…', UDID],
  ['the port field differs', line({ port: 3918 }), UDID],
  ['the port field is a string', line({ port: '3917' }), UDID],
  ['the port field is not an integer', line({ port: 3917.5 }), UDID],
  ['https stream', line({ streamUrl: `https://127.0.0.1:3917/helper/${UDID}/stream.mjpeg` }), UDID],
  ['wss socket', line({ wsUrl: `wss://127.0.0.1:3917/helper/${UDID}/ws` }), UDID],
  ['the socket on http', line({ wsUrl: `http://127.0.0.1:3917/helper/${UDID}/ws` }), UDID],
  ['the stream on another port', line({ streamUrl: `http://127.0.0.1:4000/helper/${UDID}/stream.mjpeg` }), UDID],
  ['no wsUrl', line({ wsUrl: undefined }), UDID],
  ['a JSON array', JSON.stringify([good]), UDID],
  ['null', 'null', UDID],
  ['localhost', good.replaceAll('127.0.0.1', 'localhost'), UDID],
  ['the default port 80', line({ port: 80, streamUrl: `http://127.0.0.1:80/helper/${UDID}/s`, wsUrl: `ws://127.0.0.1:80/helper/${UDID}/ws` }), UDID],
  ['the udid only in the query', line({ streamUrl: `http://127.0.0.1:3917/stream.mjpeg?d=${UDID}` }), UDID],
  ['upper-case scheme', line({ streamUrl: `HTTP://127.0.0.1:3917/helper/${UDID}/stream.mjpeg` }), UDID],
  ['the line with surrounding text', `x ${good}`, UDID],
  ['a lower-case udid in the URLs', good.replaceAll(UDID, UDID.toLowerCase()), UDID]
]

const CONFIGS: Array<[string, number[]]> = [
  ['landscape left', [0x82, ...new TextEncoder().encode('{"width":1206,"height":2622,"orientation":"landscape_left"}')]],
  ['an unknown orientation reads as portrait', [0x82, ...new TextEncoder().encode('{"width":1,"height":2,"orientation":"sideways"}')]],
  ['no orientation', [0x82, ...new TextEncoder().encode('{"width":1,"height":2}')]],
  ['another tag', [0x03, 0x7b, 0x7d]],
  ['no size', [0x82, ...new TextEncoder().encode('{"orientation":"portrait"}')]],
  ['a size that is a string', [0x82, ...new TextEncoder().encode('{"width":"1","height":2}')]],
  ['only the tag', [0x82]],
  ['not JSON', [0x82, 0x7b]],
  ['null', [0x82, ...new TextEncoder().encode('null')]],
  ['an array', [0x82, ...new TextEncoder().encode('[1,2]')]],
  ['a byte order mark first', [0x82, 0xef, 0xbb, 0xbf, ...new TextEncoder().encode('{"width":1,"height":2,"orientation":"portrait_upside_down"}')]]
]

const PAYLOADS: Array<[number, object]> = [
  [0x03, { type: 'begin', x: 0.5, y: 0.25 }],
  [0x03, { type: 'move', x: 0.1 + 0.2, y: 1, edge: 3 }],
  [0x0b, { dx: -0.000001, dy: 1e-7, x: 0, y: 1 }],
  [0x06, { type: 'down', usage: 4 }],
  [0x04, { button: 'home' }],
  [0x07, { orientation: 'landscape_right' }]
]

const CLI_PATHS: Array<[string, string | null]> = [
  ['/repo', null],
  ['/Applications/Wavi.app/Contents/Resources/app.asar', null],
  ['/Applications/Wavi.app/Contents/Resources/app', '/repo'],
  ['/a/app.asarx/app.asar', null],
  ['/a/app.asar/b/app.asar', null],
  ['relative/../dir', null],
  ['/repo/', '/checkout/./x/..']
]

const REMEMBERED = [`{"lastUdid":"${UDID}"}`, '{"lastUdid":"../x"}', 'null', '[]', '{}', `{"lastUdid":"${UDID.toLowerCase()}","other":1}`, `"${UDID}"`]

function compute() {
  return {
    touches: TOUCHES.map(([x, y, edge]) => ({ x: num(x), y: num(y), edge, ok: accepts(() => parseTouch({ phase: 'move', x, y, edge })) })),
    scrolls: SCROLLS.map(([dx, dy, x, y]) => ({ dx: num(dx), dy: num(dy), x, y, ok: accepts(() => parseScroll({ dx, dy, x, y })) })),
    usages: USAGES.map((usage) => ({ usage, ok: accepts(() => parseUsage(usage)) })),
    helperLines: LINES.map(([name, text, udid]) => ({ name, line: text, udid, out: parseHelperLine(text, udid) })),
    configs: CONFIGS.map(([name, bytes]) => ({ name, bytes, out: parseConfigMessage(new Uint8Array(bytes)) })),
    hid: PAYLOADS.map(([tag, payload]) => ({ tag, payload: JSON.stringify(payload), out: [...encodeHid(tag, payload)] })),
    cliPaths: CLI_PATHS.map(([appPath, checkout]) => ({ appPath, checkout, out: serveSimCliPath(appPath, checkout) })),
    remembered: REMEMBERED.map((json) => ({ json, out: sanitizeLastUdid(JSON.parse(json)) }))
  }
}

describe('simulator main vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/simulator-main.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
