// Inputs and outputs of the GUI chat's pure view logic (model.ts, branches.ts, image-zoom.ts) for the native app's Swift
// port to replay (PRD §6.21: the TS implementation is the behaviour reference until N5): the feed's blocks with their
// subagent subtrees, an edited message's versions, the run row and its clock, folding, the send flight, the `/` menu,
// the model menu's families, the image preview's view math and the pictures an agent's Markdown names.
// `WAVI_WRITE_VECTORS=1 npx vitest run src/renderer/gui/gui-feed.vectors.test.ts` writes the file after a deliberate
// change. Replayed by mac/WaviPackage/Tests/WaviKitTests/GuiFeedTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import type { GuiBranch, GuiCommand, GuiPrompt } from '@shared/gui-chat'
import type { ChatItem } from '@shared/transcript-chat'
import { branchedChat } from './branches'
import { canPan, clampOffset, clampScale, fitScale, ratioLabel, zoomOffset } from './image-zoom'
import {
  feedBlocks,
  flightOf,
  foldsMessage,
  FOLD_ROWS,
  markdownImagePath,
  markdownImageSources,
  modelFamilies,
  runClock,
  runRowOf,
  slashGroups,
  slashQuery,
  stepIndex
} from './model'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/gui-feed.json')

const user = (id: string, at: number, text = id): ChatItem => ({ kind: 'user', id, at, text, images: 0 })
const text = (id: string, at: number, parent?: string): ChatItem => ({ kind: 'text', id, at, text: `t ${id}`, ...(parent ? { parent } : {}) })
const tool = (id: string, at: number, name: string, state: 'running' | 'ok' | 'error' = 'ok', parent?: string): ChatItem => ({
  kind: 'tool',
  id,
  at,
  name,
  arg: `a ${id}`,
  state,
  ...(parent ? { parent } : {})
})
const think = (id: string, at: number, parent?: string): ChatItem => ({ kind: 'thinking', id, at, text: 'hm', ...(parent ? { parent } : {}) })
const system = (id: string, at: number): ChatItem => ({ kind: 'system', id, at, text: 'sys' })

const FEEDS: ChatItem[][] = [
  [],
  [user('u1', 1), tool('r1', 2, 'Read'), tool('r2', 3, 'Grep'), text('x1', 4), user('u2', 5), think('k1', 6), tool('b1', 7, 'Bash', 'running')],
  // A subagent's items under its row, its own subagent's under that one, and a child that came before its row.
  [user('u1', 1), tool('c0', 2, 'Read', 'ok', 'ag'), tool('ag', 3, 'Agent', 'running'), tool('c1', 4, 'Grep', 'ok', 'ag'), text('c2', 5, 'ag'), tool('ag2', 6, 'Task', 'ok', 'ag'), think('c3', 7, 'ag2'), text('x', 8)],
  // A parent not in the list, a parent that is itself, users and systems with a parent stay on top.
  [tool('o1', 1, 'Read', 'ok', 'gone'), tool('self', 2, 'Read', 'ok', 'self'), system('s1', 3), { kind: 'unknown', id: 'q', at: 4 }, tool('t', 5, 'Edit')]
]

const v1: ChatItem[] = [user('old1', 10, 'first try'), text('oa', 11)]
const v2: ChatItem[] = [user('old2', 20, 'second try'), tool('ob', 21, 'Read'), text('oc', 22)]
const BRANCH_ITEMS: ChatItem[] = [user('m1', 1), text('a1', 2), user('m2', 3), text('a2', 4), user('m3', 5), text('a3', 6)]
const BRANCHES: GuiBranch[] = [{ messageId: 'm2', older: [v1, v2] }, { messageId: 'm3', older: [[user('old3', 30), text('od', 31)]] }]
const VIEWING: [string, number][][] = [[], [['m2', 0]], [['m2', 1]], [['m2', 2]], [['m2', 9]], [['m2', -3]], [['m3', 0]], [['m3', 0], ['m2', 0]], [['zz', 0]]]

const permission: GuiPrompt = { kind: 'permission', id: 'p', tool: 'Bash', detail: 'ls', options: [] }
const RUN_STATES: { items: ChatItem[]; live: { kind: 'text' | 'thinking'; text: string } | null; busy: boolean; busySince?: number; prompts: GuiPrompt[] }[] = [
  { items: [user('u', 5), tool('b', 6, 'Bash', 'running')], live: null, busy: true, prompts: [] },
  { items: [user('u', 5), tool('b', 6, 'Bash', 'running')], live: null, busy: true, busySince: 3, prompts: [] },
  { items: [user('u', 5), tool('b', 6, 'Bash', 'ok')], live: null, busy: true, prompts: [] },
  { items: [user('u', 5), tool('ag', 6, 'Agent', 'running')], live: null, busy: true, prompts: [] },
  { items: [user('u', 5), tool('wf', 6, 'Workflow', 'running')], live: null, busy: true, prompts: [] },
  { items: [user('u', 5), tool('b', 6, 'Bash', 'running'), tool('c', 7, 'Read', 'running', 'b')], live: null, busy: true, prompts: [] },
  { items: [user('u', 5), tool('b', 6, 'Bash', 'running')], live: { kind: 'text', text: 'wri' }, busy: true, prompts: [] },
  { items: [user('u', 5), tool('b', 6, 'Bash', 'running')], live: { kind: 'thinking', text: 'hm' }, busy: true, prompts: [] },
  { items: [user('u', 5), tool('b', 6, 'Bash', 'running')], live: null, busy: true, prompts: [permission] },
  { items: [user('u', 5)], live: null, busy: false, prompts: [] },
  { items: [], live: null, busy: true, prompts: [] }
]

const CLOCKS = [-5, 0, 99, 100, 4321, 59_999, 60_000, 65_000, 3_599_999, 3_600_000, 3_725_000, 90_061_000]

const FOLDS: [number, number, number][] = [
  [0, 19, FOLD_ROWS],
  [400, 0, FOLD_ROWS],
  [19 * 12, 19, FOLD_ROWS],
  [19 * 13 - 1, 19, FOLD_ROWS],
  [19 * 13 - 2, 19, FOLD_ROWS],
  [19 * 20, 19, FOLD_ROWS],
  [100, 20, 2]
]

const FLIGHTS: [{ x: number; y: number }, { x: number; y: number }, number, number, boolean][] = [
  [{ x: 10, y: 800 }, { x: 600, y: 300 }, 19, 19, false],
  [{ x: 10, y: 800 }, { x: 600, y: 300 }, 19 * 6 + 1, 19, false],
  [{ x: 10, y: 800 }, { x: 600, y: 300 }, 19 * 6 + 2, 19, false],
  [{ x: 10, y: 800 }, { x: 600, y: 300 }, 19, 19, true],
  [{ x: 10, y: 800 }, { x: 600, y: 300 }, 0, 19, false],
  [{ x: 10, y: 800 }, { x: 600, y: 300 }, 19, 0, false]
]

const DRAFTS = ['', '/', '/re', '/re view', ' /re', '/re\n', 'hello', '//x', '/über']

const COMMANDS: GuiCommand[] = [
  { name: 'review', description: '审查', argumentHint: '[PR 号]' },
  { name: 'refactor-plan', description: '拆分', kind: 'skill' },
  { name: 'resume', description: '接着', kind: 'command' },
  { name: 'release-notes', description: '更新说明', argumentHint: '[版本]' }
]
const COMMAND_LISTS: GuiCommand[][] = [[], COMMANDS, COMMANDS.filter((c) => c.kind === 'skill'), COMMANDS.filter((c) => c.kind !== 'skill')]

const MODEL_LISTS: { value: string; label: string }[][] = [
  [],
  [
    { value: 'default', label: '默认' },
    { value: 'opus', label: 'Opus 4.7' },
    { value: 'claude-opus-5-5', label: 'Opus 5.5' },
    { value: 'sonnet', label: 'Sonnet 5.5' },
    { value: 'claude-opus-5', label: 'Opus 5' },
    { value: 'haiku', label: 'Haiku 5.5' }
  ],
  [
    { value: 'gpt-5.5-codex', label: 'GPT-5.5-Codex' },
    { value: 'gpt-5-codex', label: 'GPT-5-Codex' },
    { value: 'gpt-5.5', label: 'GPT-5.5' },
    { value: 'o3-mini', label: 'o3-mini' },
    { value: 'ds', label: 'DeepSeek V4 Pro' },
    { value: 'ds3', label: 'deepseek v3 pro' },
    { value: 'a', label: '  Model__ 2 -- x ' },
    { value: 'b', label: 'Opus 4.10' },
    { value: 'c', label: 'Opus 4.9' },
    { value: 'd', label: 'Opus' }
  ]
]

const STEPS: [number, number, number][] = [
  [-1, 1, 0],
  [-1, 1, 3],
  [-1, -1, 3],
  [0, -1, 3],
  [2, 1, 3],
  [1, 1, 3],
  [0, 5, 3]
]

const SIZES = [
  { image: { w: 800, h: 600 }, stage: { w: 1160, h: 760 } },
  { image: { w: 3000, h: 2000 }, stage: { w: 1160, h: 760 } },
  { image: { w: 400, h: 2400 }, stage: { w: 1160, h: 760 } },
  { image: { w: 0, h: 10 }, stage: { w: 1160, h: 760 } },
  { image: { w: 10, h: 10 }, stage: { w: 100, h: 50 } }
]

// `![alt](src)` in an agent's text: outside code, each src once, `<…>` and a title.
const MARKDOWN_IMAGES = [
  'plain text',
  '![shot](/tmp/a.png)',
  'see ![a](/tmp/a.png) and ![b](</tmp/my shot.jpg> "title") then ![a](/tmp/a.png)',
  '```\n![in code](/tmp/c.png)\n```\n![after](./d.webp)',
  '~~~md\n![x](/x.png)\n~~~',
  '![remote](https://example.com/e.png) ![data](data:image/png;base64,AAA) ![](file:///tmp/f%20g.gif)',
  '![q](img/h.PNG?raw=1#top) ![bad](%E0%A4%A.png) ![x]( /tmp/spaced.png )',
  '![no close](/tmp/i.png'
]

// Each src against a session folder and without one.
const IMAGE_SOURCES = [
  '/tmp/a.png',
  '/tmp/../tmp/./b.jpeg',
  './d.webp',
  'img/h.PNG?raw=1#top',
  'file:///tmp/f%20g.gif',
  'file://host/tmp/k.png',
  'https://example.com/e.png',
  'data:image/png;base64,AAA',
  '/tmp/doc.pdf',
  '/tmp/photo.heic',
  '%E0%A4%A.png',
  '截图/图 1.png',
  ''
]

const blocksJson = (items: ChatItem[]) =>
  feedBlocks(items).map((block) =>
    block.kind === 'item'
      ? { kind: 'item', key: block.key }
      : { kind: 'steps', key: block.key, items: block.items.map((i) => i.id), nested: [...block.nested].map(([id, list]) => [id, list.map((i) => i.id)]) }
  )

describe('gui-feed vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/gui-feed.json is what the TS computes', () => {
    const value = {
      feeds: FEEDS.map((items) => ({ items, blocks: blocksJson(items) })),
      branches: {
        items: BRANCH_ITEMS,
        branches: BRANCHES,
        cases: VIEWING.map((viewing) => {
          const out = branchedChat(BRANCH_ITEMS, BRANCHES, new Map(viewing))
          return { viewing, items: out.items.map((i) => i.id), switches: [...out.switches], readOnlyFrom: out.readOnlyFrom }
        })
      },
      runs: RUN_STATES.map((state) => {
        const row = runRowOf(state)
        return { ...state, out: row ? { tool: row.tool?.id ?? null, since: row.since } : null }
      }),
      clocks: CLOCKS.map((ms) => ({ ms, run: runClock(ms) })),
      folds: FOLDS.map(([height, line, rows]) => ({ height, line, rows, out: foldsMessage(height, line, rows) })),
      flights: FLIGHTS.map(([from, to, height, line, reduced]) => ({ from, to, height, line, reduced, out: flightOf(from, to, height, line, reduced) })),
      slash: DRAFTS.map((draft) => ({ draft, out: slashQuery(draft) })),
      groups: COMMAND_LISTS.map((commands) => ({
        commands,
        out: slashGroups(commands).map((g) => ({ skills: g.title === 'Skills', names: g.commands.map((c) => c.name), start: g.start }))
      })),
      families: MODEL_LISTS.map((values) => ({ values, out: modelFamilies(values) })),
      steps: STEPS.map(([index, delta, length]) => ({ index, delta, length, out: stepIndex(index, delta, length) })),
      markdownImages: MARKDOWN_IMAGES.map((text) => ({ text, sources: markdownImageSources(text) })),
      imagePaths: IMAGE_SOURCES.map((src) => ({ src, inFolder: markdownImagePath(src, '/Users/m/proj/'), noFolder: markdownImagePath(src, undefined) })),
      zoom: SIZES.map(({ image, stage }) => {
        const fit = fitScale(image, stage)
        return {
          image,
          stage,
          fit,
          clamped: [0.01, 0.5, 20].map(clampScale),
          offset: zoomOffset({ x: 10, y: -20 }, 1, 2, { x: 100, y: 50 }),
          limit: clampOffset({ x: 5000, y: -5000 }, image, 2, stage),
          pan: [canPan(image, fit, stage), canPan(image, 2, stage)],
          ratio: [ratioLabel(fit), ratioLabel(1.255)]
        }
      })
    }
    const now = JSON.stringify(value, null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
