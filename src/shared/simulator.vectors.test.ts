// Inputs and outputs of simulator.ts's pure parts (simctl parsing, the MJPEG parser, the orientation geometry) for the
// native app's Swift port to replay (PRD §6.21: the TS implementation is the behaviour reference until N5). This test
// recomputes them, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/simulator.vectors.test.ts`
// writes it after a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/SimulatorTests.swift.
// hidUsageForCode (DOM KeyboardEvent.code → HID usage) is not ported: AppKit has no `code`.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import {
  displayGeometry,
  findDevice,
  fitRect,
  initialDevice,
  iosRuntimeName,
  isUdid,
  MAX_FRAME_BYTES,
  MjpegParser,
  normalizedPoint,
  parseSimctlDevices,
  rawBottomEdge,
  rawDelta,
  rawPoint,
  ROTATE_RIGHT,
  SIM_ORIENTATIONS,
  type SimOrientation
} from './simulator'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/simulator.json')

const A = 'D08CB4F0-C5A9-47B3-B65E-B395108FF267'
const B = 'B9FA2F0C-A518-4490-8C4A-7EDE21937603'
const C = 'C9C93701-8007-4888-97D2-38E266F3F180'

const UDIDS = [A, A.toLowerCase(), 'booted', '', `${A}\n`, `${A} ; rm`, A.slice(1), `${A}0`, 'D08CB4F0_C5A9-47B3-B65E-B395108FF267', 'G08CB4F0-C5A9-47B3-B65E-B395108FF267', 'Ｄ08CB4F0-C5A9-47B3-B65E-B395108FF26']

const RUNTIME_KEYS = [
  'com.apple.CoreSimulator.SimRuntime.iOS-26-3',
  'com.apple.CoreSimulator.SimRuntime.iOS-17-0-1',
  'com.apple.CoreSimulator.SimRuntime.xrOS-26-2',
  'com.apple.CoreSimulator.SimRuntime.watchOS-26-2',
  'com.apple.CoreSimulator.SimRuntime.iOS-26',
  'com.apple.CoreSimulator.SimRuntime.iOS-26-3-1-2',
  'com.apple.CoreSimulator.SimRuntime.iOS-026-03',
  'SimRuntime.iOS-1-2',
  'SimRuntime.iOS-x-SimRuntime.iOS-3-4',
  'SimRuntime.iOS-1-2 ',
  'SimRuntime.iOS-١-٢',
  ''
]

const SIMCTL = {
  devices: {
    'com.apple.CoreSimulator.SimRuntime.iOS-18-6': [{ udid: C, name: 'iPhone 16', state: 'Shutdown', isAvailable: true }],
    'com.apple.CoreSimulator.SimRuntime.iOS-26-3': [
      { udid: A, name: 'iPhone 17 Pro', state: 'Booted', isAvailable: true },
      { udid: B, name: 'iPhone 17', state: 'Shutdown', isAvailable: true },
      { udid: 'not-a-udid', name: 'Broken', state: 'Shutdown' }
    ],
    'com.apple.CoreSimulator.SimRuntime.watchOS-26-2': [
      { udid: '11111111-2222-3333-4444-555555555555', name: 'Apple Watch', state: 'Shutdown', isAvailable: true }
    ]
  }
}

// [name, simctl's JSON text]
const LISTINGS: Array<[string, string]> = [
  ['the shared test listing', JSON.stringify(SIMCTL)],
  ['null', 'null'],
  ['devices is an array', '{"devices":[]}'],
  ['a string', '"x"'],
  ['no devices key', '{}'],
  ['devices is null', '{"devices":null}'],
  ['every state', JSON.stringify({ devices: { 'com.apple.CoreSimulator.SimRuntime.iOS-26-3': ['Booted', 'Booting', 'Shutdown', 'Creating', 7, null].map((state, i) => ({ udid: `${A.slice(0, -1)}${i}`, name: `d${i}`, state })) } })],
  ['unavailable, empty names and wrong types are skipped', JSON.stringify({
    devices: {
      'com.apple.CoreSimulator.SimRuntime.iOS-26-3': [
        { udid: A, name: 'off', state: 'Booted', isAvailable: false },
        { udid: A, name: '', state: 'Booted' },
        { udid: A, name: 5, state: 'Booted' },
        { udid: A, name: 'not false', state: 'Booted', isAvailable: 0 },
        null,
        [A],
        'x',
        { udid: B.toLowerCase(), name: 'lower', state: 'Shutdown', isAvailable: null }
      ],
      'com.apple.CoreSimulator.SimRuntime.iOS-25-0': 'not a list',
      'com.apple.CoreSimulator.SimRuntime.iOS-24-0': []
    }
  })],
  ['runtimes sorted newest first, equal versions in simctl order', JSON.stringify({
    devices: {
      'com.apple.CoreSimulator.SimRuntime.iOS-17-0': [{ udid: A, name: 'a', state: 'Shutdown' }],
      'com.apple.CoreSimulator.SimRuntime.iOS-26-3-1': [{ udid: B, name: 'b', state: 'Shutdown' }],
      'com.apple.CoreSimulator.SimRuntime.iOS-26-3': [{ udid: C, name: 'c', state: 'Shutdown' }],
      'x.SimRuntime.iOS-26-3-0': [{ udid: A, name: 'd', state: 'Booted' }],
      'com.apple.CoreSimulator.SimRuntime.iOS-26-10': [{ udid: B, name: 'e', state: 'Shutdown' }],
      'com.apple.CoreSimulator.SimRuntime.iOS-9-0': [{ udid: C, name: 'f', state: 'Shutdown' }]
    }
  })],
  ['repeated runtime keys: the last wins at the first place', `{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-18-0":[{"udid":"${A}","name":"first","state":"Booted"}],"com.apple.CoreSimulator.SimRuntime.iOS-17-0":[{"udid":"${B}","name":"b","state":"Booted"}],"com.apple.CoreSimulator.SimRuntime.iOS-18-0":[{"udid":"${C}","name":"last","state":"Booted"}]}}`]
]

// [name, listing index, last udid]
const INITIAL: Array<[string, number, string | null]> = [
  ['remembered but shut down: the first booted', 0, B],
  ['remembered and booted', 0, A],
  ['nothing remembered', 0, null],
  ['remembered one is gone', 0, C.replace('C', 'E')],
  ['empty remembered udid', 0, ''],
  ['a booting remembered device', 6, `${A.slice(0, -1)}1`],
  ['no booted device', 8, B]
]

const enc = new TextEncoder()
const hex = (bytes: Uint8Array) => Buffer.from(bytes).toString('hex')
function part(body: Uint8Array, header = 'Content-Length'): Uint8Array {
  const head = enc.encode(`--frame\r\nContent-Type: image/jpeg\r\n${header}: ${body.length}\r\n\r\n`)
  return concat(head, body, new Uint8Array([13, 10]))
}
function concat(...parts: Uint8Array[]): Uint8Array {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0))
  let at = 0
  for (const p of parts) {
    out.set(p, at)
    at += p.length
  }
  return out
}
const jpegA = new Uint8Array([0xff, 0xd8, 45, 45, 13, 10, 13, 10, 0xff, 0xd9])
const jpegB = new Uint8Array([0xff, 0xd8, 1, 2, 3, 0xff, 0xd9])
const three = concat(part(jpegA), part(jpegB), part(jpegA))

// [name, chunks]
const STREAMS: Array<[string, Uint8Array[]]> = [
  ['parts that arrive together', [concat(part(jpegA), part(jpegB))]],
  ...[1, 2, 3, 5, 7, 9].map((size): [string, Uint8Array[]] => [
    `three parts in chunks of ${size}`,
    Array.from({ length: Math.ceil(three.length / size) }, (_, i) => three.subarray(i * size, i * size + size))
  ]),
  ['a header that never ends, a part that claims too much', [
    enc.encode('--frame\r\nContent-Type: image/jpeg\r\n' + 'x'.repeat(2000)),
    enc.encode(`--frame\r\nContent-Length: ${MAX_FRAME_BYTES + 1}\r\n\r\n`),
    part(jpegA),
    part(jpegB)
  ]],
  ['a preamble and a part without a Content-Length', [concat(enc.encode('HTTP junk\r\n'), enc.encode('--frame\r\nContent-Type: image/jpeg\r\n\r\nxx\r\n'), part(jpegB))]],
  ['a lower-case header with leading zeros', [enc.encode('--frame\r\ncontent-length:   0007\r\n\r\n'), jpegB]],
  ['an upper-case header with a tab and NBSP before the digits', [concat(enc.encode('--frame\r\nCONTENT-LENGTH:\t 7\r\n\r\n'), jpegB)]],
  ['a zero length', [concat(enc.encode('--frame\r\nContent-Length: 0\r\n\r\n'), part(jpegB))]],
  ['digits that do not follow', [concat(enc.encode('--frame\r\nContent-Length: x\r\nContent-Length: 7\r\n\r\n'), jpegB)]],
  ['a header without the CRLF before it', [concat(enc.encode('--frameContent-Length: 7\r\n\r\n'), jpegB, part(jpegA))]],
  ['a huge number', [concat(enc.encode('--frame\r\nContent-Length: 99999999999999999999999\r\n\r\n'), part(jpegB))]],
  ['a lone dash between chunks', [enc.encode('junk-'), enc.encode('-frame\r\nContent-Length: 7\r\n\r\n'), jpegB]],
  ['a body split across many chunks then a part', [part(jpegA).subarray(0, 40), part(jpegA).subarray(40), part(jpegB)]],
  ['empty chunks', [new Uint8Array(0), part(jpegB), new Uint8Array(0)]],
  ['a header 1024 bytes long waits, 1025 resyncs', [
    enc.encode('--frame\r\nContent-Length: 7\r\n' + 'x'.repeat(1024 - 29)),
    concat(enc.encode('\r\n\r\n'), jpegB),
    enc.encode('--frame\r\nContent-Length: 7\r\n' + 'x'.repeat(1025 - 29)),
    concat(enc.encode('\r\n\r\n'), jpegB, part(jpegA))
  ]],
  ['non-UTF-8 bytes in a header', [concat(enc.encode('--frame\r\nX: '), new Uint8Array([0xff, 0xfe]), enc.encode('\r\nContent-Length: 7\r\n\r\n'), jpegB)]]
]

const ORIENTATIONS: Array<SimOrientation | null> = [...SIM_ORIENTATIONS, null]
const num = (v: number) => (Number.isFinite(v) ? v : String(v))

function compute() {
  return {
    isUdid: UDIDS.map((value) => ({ value, out: isUdid(value) })),
    runtimeNames: RUNTIME_KEYS.map((key) => ({ key, out: iosRuntimeName(key) })),
    listings: LISTINGS.map(([name, json]) => ({ name, json, out: parseSimctlDevices(JSON.parse(json)) })),
    initial: INITIAL.map(([name, listing, lastUdid]) => {
      const runtimes = parseSimctlDevices(JSON.parse((LISTINGS[listing] as [string, string])[1]))
      return { name, listing, lastUdid, out: initialDevice(runtimes, lastUdid)?.udid ?? null, found: findDevice(runtimes, lastUdid)?.name ?? null }
    }),
    mjpeg: STREAMS.map(([name, chunks]) => {
      const parser = new MjpegParser()
      return { name, chunks: chunks.map(hex), frames: chunks.map((c) => parser.push(c).map(hex)) }
    }),
    rotateRight: SIM_ORIENTATIONS.map((o) => ({ from: o, out: ROTATE_RIGHT[o] })),
    displayGeometry: [
      [1206, 2622],
      [2622, 1206],
      [0, 0],
      [100, 100],
      [-1, 5],
      [Number.NaN, 5]
    ].flatMap(([width, height]) =>
      SIM_ORIENTATIONS.map((orientation) => ({ width: num(width as number), height, orientation, out: displayGeometry(width as number, height as number, orientation) }))
    ),
    fitRect: [
      [{ x: 0, y: 0, width: 400, height: 1000 }, { width: 1206, height: 2622 }],
      [{ x: 10, y: 20, width: 1000, height: 500 }, { width: 100, height: 200 }],
      [{ x: 0, y: 0, width: 0, height: 10 }, { width: 1, height: 1 }],
      [{ x: 3, y: 4, width: 10, height: 10 }, { width: 0, height: 1 }],
      [{ x: 0.5, y: 0.25, width: 333, height: 777 }, { width: 1206, height: 2622 }]
    ].map(([box, content]) => ({ box, content, out: fitRect(box as never, content as never) })),
    normalizedPoint: (
      [
        [200, 250, false],
        [99, 250, false],
        [99, 500, true],
        [300, 450, false],
        [300.0001, 450, false],
        [1000, -1000, true],
        [133, 77, false]
      ] as const
    ).flatMap(([x, y, clamp]) =>
      [
        { x: 100, y: 50, width: 200, height: 400 },
        { x: 0, y: 0, width: 0, height: 400 }
      ].map((screen) => ({ point: { x, y }, screen, clamp, out: normalizedPoint({ x, y }, screen, clamp) }))
    ),
    raw: ORIENTATIONS.flatMap((orientation) =>
      [
        [0.25, 0.75],
        [0.1, 0.2],
        [0, 1]
      ].map(([a, b]) => ({
        orientation,
        a,
        b,
        point: rawPoint(orientation, a as number, b as number),
        delta: rawDelta(orientation, a as number, b as number),
        bottomEdge: rawBottomEdge(orientation)
      }))
    )
  }
}

describe('simulator vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/simulator.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
