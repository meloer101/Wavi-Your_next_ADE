// Inputs and outputs of the collaboration groups (src/shared/session-group.ts) and the sidebar's lines under a session
// (sidebar/model.ts teamItems, pendingItems, memberItems, withChildrenNested, nestedTitle) for the native app's Swift
// port to replay (PRD §6.21: the TS implementation is the behaviour reference until N5), workflow runs included (Figma
// 74D: a live run, an ended one under an unread session and under a read one, a paused one with no agents yet, and the
// live one folded). `WAVI_WRITE_VECTORS=1 npx vitest run
// src/renderer/sidebar/session-group.vectors.test.ts` writes the file after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/SessionGroupsTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import type { SubagentInfo } from '@shared/agent-events'
import type { TeamState } from '@shared/agent-team'
import { setLang, type Lang } from '@shared/i18n'
import { buildGroups, dispatchAncestors, type GroupItem, type GroupSession } from '@shared/session-group'
import type { Session, SessionStatus } from '@shared/types'
import type { WorkflowRun } from '@shared/workflow-run'
import { memberItems, nestedTitle, pendingItems, sideItemsOf, teamItems, withChildrenNested, type SideItem } from './model'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/session-group.json')

interface Row {
  id: string
  title: string
  status: SessionStatus
  dispatchedBy?: string
  askingAgents?: string[]
}

const session = (r: Row): Session => ({ ...r, kind: 'claude', worktreeId: 'w' }) as unknown as Session

const TEAM: TeamState = {
  startedAt: 1_000,
  members: [
    { name: 'team-lead', agentId: '', state: 'working', spans: [] },
    { name: 'researcher', agentId: 'a1', model: 'Opus 5.5', state: 'working', action: '读 src/middleware/*.ts', spans: [] },
    { name: 'reviewer', agentId: 'a2', model: 'Opus 5.5', state: 'asking', action: '要不要保留旧的 header 认证', spans: [] },
    { name: 'tester', agentId: 'a3', model: 'Sonnet 5.5', state: 'idle', spans: [] }
  ],
  messages: []
}

const SUBAGENTS: Record<string, SubagentInfo[]> = {
  a: [
    { id: 'sub1', title: '搜索 refresh 的调用点', model: 'Haiku 4.5' },
    { id: 'sub2', title: '审查 cookie 选项', model: 'Sonnet 5.5' }
  ],
  c: [{ id: 'sub3', title: '读测试', model: 'Haiku 4.5' }],
  g: [{ id: 'sub4', title: '孙辈的子 agent' }]
}

const RUNS: Record<string, WorkflowRun[]> = {
  a: [
    {
      key: 'wf_a',
      name: 'review-auth',
      status: 'running',
      phases: [{ title: '审查' }, { title: '核实' }, { title: '汇总' }],
      agents: [
        { label: 's1', phase: 0, state: 'done' },
        { label: 's2', phase: 0, state: 'done' },
        { label: 'v1', phase: 1, state: 'running' },
        { label: 'v2', phase: 1, state: 'queued' }
      ]
    }
  ],
  b: [
    {
      key: 'wf_b',
      name: 'cleanup',
      status: 'completed',
      phases: [{ title: '清理' }],
      agents: [
        { label: 'c1', phase: 0, state: 'done' },
        { label: 'c2', phase: 0, state: 'error' }
      ]
    }
  ],
  e: [{ key: 'wf_e', name: 'old', status: 'completed', phases: [{ title: 'x' }], agents: [{ label: 'x1', phase: 0, state: 'done' }] }],
  d: [{ key: 'wf_d', name: 'paused-run', status: 'paused', phases: [{ title: 'p1' }, { title: 'p2' }], agents: [] }]
}

const ROWS: Row[] = [
  { id: 'a', title: 'Cookie 会话迁移', status: 'running', askingAgents: ['sub2'] },
  { id: 'b', title: '登录接口测试', status: 'done_unread' },
  { id: 'c', title: 'Cookie 会话迁移 · Codex', status: 'needs_you', dispatchedBy: 'a' },
  { id: 'd', title: 'Cookie 会话迁移 · Gemini', status: 'idle', dispatchedBy: 'a' },
  { id: 'g', title: 'Cookie 会话迁移 · Codex · Pi', status: 'error', dispatchedBy: 'c' },
  { id: 'e', title: '梳理 auth 中间件的调用链', status: 'running' },
  { id: 'f', title: '孤儿', status: 'exited', dispatchedBy: 'gone' },
  { id: 'x', title: '环 1', status: 'idle', dispatchedBy: 'y' },
  { id: 'y', title: '环 2', status: 'running', dispatchedBy: 'x' }
]

const PENDING = [
  { childId: 'p1', parentId: 'a', plan: { item: { title: 'Codex：补 cookie 过期的测试' } } },
  { childId: 'p2', parentId: 'a', plan: { item: { title: '第二个' } } }
] as unknown as Parameters<typeof pendingItems>[0]

const EXPANDED: Record<string, string[]> = { none: [], a: ['a'], ac: ['a', 'c'], all: ['a', 'c', 'd', 'e', 'g', 'x', 'y'] }

function compute(lang: Lang) {
  setLang(lang)
  const team = teamItems(TEAM)
  const pending = pendingItems(PENDING)
  const sessions = ROWS.map(session)
  const items: Record<string, SideItem[]> = sideItemsOf({ sessions, subagents: SUBAGENTS, runs: RUNS, teams: { e: TEAM } })
  const folded = sideItemsOf({ sessions, subagents: SUBAGENTS, runs: RUNS, teams: { e: TEAM }, folded: new Set(['wf_a']) })['a']
  for (const [id, list] of Object.entries(pending)) items[id] = [...(items[id] ?? []), ...list]
  const nested = Object.entries(EXPANDED).map(([name, open]) => ({
    expanded: name,
    out: withChildrenNested(sessions, (id) => items[id] ?? [], new Set(open)).map((row) => ({
      id: row.session.id,
      depth: row.depth,
      title: row.depth > 0 ? nestedTitle(row.session.title, row.parentTitle) : row.session.title,
      fold: row.fold ?? null,
      after: row.after ?? []
    }))
  }))
  return { team, pending, items, folded, nested }
}

function groupsOnly() {
  const sessions: GroupSession[] = ROWS.map((r) => ({ id: r.id, status: r.status, ...(r.dispatchedBy ? { dispatchedBy: r.dispatchedBy } : {}) }))
  const itemsOf: Record<string, GroupItem[]> = {
    a: [
      { id: 'sub1', status: 'running' },
      { id: 'sub2', status: 'needs_you' }
    ],
    g: [{ id: 'sub4', status: 'running' }],
    e: [{ id: 't', status: 'idle' }]
  }
  const members = memberItems({ askingAgents: ['sub2'] }, [
    ...SUBAGENTS.a!,
    { id: 'team', title: 'x', kind: 'team' },
    { id: 'teammate:a2', title: 'reviewer', kind: 'teammate', glyph: 'needs_you', attention: true },
    { id: 'pending:p', title: 'p', kind: 'pending' }
  ])
  return {
    rows: ROWS,
    groups: buildGroups(sessions),
    withItems: buildGroups(sessions, itemsOf),
    ancestors: ROWS.map((r) => ({ id: r.id, out: dispatchAncestors(sessions, r.id) })),
    members,
    titles: [
      ['Cookie 会话迁移 · Codex', 'Cookie 会话迁移'],
      ['Cookie 会话迁移 · ', 'Cookie 会话迁移'],
      ['别的', 'Cookie 会话迁移'],
      ['Cookie 会话迁移 · Codex', undefined]
    ].map(([title, parent]) => ({ title, parent: parent ?? null, out: nestedTitle(title!, parent) }))
  }
}

describe('session-group vectors', () => {
  afterEach(() => setLang('zh'))

  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/session-group.json is what the TS computes', () => {
    const data = { ...groupsOnly(), zh: compute('zh'), en: compute('en') }
    const now = JSON.stringify(data, null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
