import { describe, expect, it } from 'vitest'
import { AGENT_SPECS, CLI_AGENTS } from '@shared/agents'
import { agentOfCoAuthor, buildPills, cardTime, commitAge, laneColor, laneX, pillCardKey, rowPaths, textLeft } from './graph-model'

describe('geometry', () => {
  it('matches the Figma 13B grid', () => {
    expect([0, 1, 5].map(laneX)).toEqual([18, 35, 103])
    // Six columns: the text column starts at 118.
    expect(textLeft(6)).toBe(118)
    expect(textLeft(0)).toBe(33)
  })

  it('colours the trunk neutral and cycles lane/1…5', () => {
    expect([0, 1, 5, 6, 10].map(laneColor)).toEqual([
      'var(--lane-main)',
      'var(--lane-1)',
      'var(--lane-5)',
      'var(--lane-1)',
      'var(--lane-5)'
    ])
  })

  it('draws straight lines, a fork turning into the node and a merge turning down', () => {
    const paths = rowPaths({
      col: 0,
      color: 0,
      through: [{ from: 2, to: 2, color: 3 }],
      incoming: [
        { col: 0, color: 0 },
        { col: 1, color: 1 }
      ],
      outgoing: [
        { col: 0, color: 0 },
        { col: 3, color: 4 }
      ],
      width: 4
    })
    expect(paths).toEqual([
      { d: 'M52 0V26', color: 3 },
      { d: 'M18 0V13', color: 0 },
      // From column 1 down, radius-8 turn left into the node at mid-row.
      { d: 'M35 0V5A8 8 0 0 1 27 13H18', color: 1 },
      { d: 'M18 13V26', color: 0 },
      // Out to the right, radius-8 turn down column 3.
      { d: 'M18 13H61A8 8 0 0 1 69 21V26', color: 4 }
    ])
  })

  it('turns the other way for lines on the left of the node, and eases a sliding lane across the row', () => {
    const paths = rowPaths({
      col: 2,
      color: 2,
      through: [{ from: 4, to: 3, color: 5 }],
      incoming: [{ col: 0, color: 0 }],
      outgoing: [{ col: 1, color: 2 }],
      width: 5
    })
    expect(paths).toEqual([
      { d: 'M86 0C86 13 69 13 69 26', color: 5 },
      { d: 'M18 0V5A8 8 0 0 0 26 13H52', color: 0 },
      { d: 'M52 13H43A8 8 0 0 0 35 21V26', color: 2 }
    ])
  })
})

describe('buildPills', () => {
  const refs = [
    { name: 'v1.0', kind: 'tag' as const, hash: 'a' },
    { name: 'origin/main', kind: 'remote' as const, hash: 'a' },
    { name: 'main', kind: 'local' as const, hash: 'a' },
    { name: 'jacob/nav', kind: 'local' as const, hash: 'b' },
    { name: 'idle-branch', kind: 'local' as const, hash: 'c' }
  ]
  const worktrees = [
    { path: '/repo', head: 'a', branch: 'main' },
    { path: '/wt/nav', head: 'b', branch: 'jacob/nav' },
    { path: '/wt/detached', head: 'c', branch: null },
    { path: '/wt/no-session', head: 'c', branch: 'idle-branch' }
  ]
  const sessions = new Map([
    ['/wt/nav', { sessionId: 's1', status: 'running' as const }],
    ['/wt/detached', { sessionId: 's2', status: 'needs_you' as const }]
  ])

  it('orders worktree · local · remote · tag and folds a worktree branch into its pill', () => {
    const pills = buildPills(refs, worktrees, sessions)
    expect(pills.get('a')).toEqual([
      { kind: 'local', name: 'main' },
      { kind: 'remote', name: 'origin/main' },
      { kind: 'tag', name: 'v1.0' }
    ])
    expect(pills.get('b')).toEqual([{ kind: 'worktree', name: 'jacob/nav', path: '/wt/nav', sessionId: 's1', status: 'running' }])
    // A detached worktree is named after its folder; a worktree without a session keeps its plain branch pill.
    expect(pills.get('c')).toEqual([
      { kind: 'worktree', name: 'detached', path: '/wt/detached', sessionId: 's2', status: 'needs_you' },
      { kind: 'local', name: 'idle-branch' }
    ])
  })
})

describe('commitAge', () => {
  const now = Date.UTC(2026, 9, 17)
  const ago = (ms: number) => commitAge(now, (now - ms) / 1000)
  it('reads like the sidebar times, extended to 昨天, weeks, months and years', () => {
    expect(ago(20_000)).toBe('刚刚')
    expect(ago(4 * 60_000)).toBe('4 分钟')
    expect(ago(3 * 3600_000)).toBe('3 小时')
    expect(ago(86400_000)).toBe('昨天')
    expect(ago(2 * 86400_000)).toBe('2 天')
    expect(ago(20 * 86400_000)).toBe('2 周')
    expect(ago(90 * 86400_000)).toBe('3 个月')
    expect(ago(800 * 86400_000)).toBe('2 年')
    expect(commitAge(now, now / 1000 + 60)).toBe('刚刚')
  })
})

describe('pillCardKey', () => {
  const worktrees = [
    { path: '/r', head: 'a', branch: 'main' },
    { path: '/r-wt', head: 'b', branch: 'feature' }
  ]
  it('opens the worktree card for a worktree pill and for a branch checked out in a worktree', () => {
    expect(pillCardKey({ kind: 'worktree', name: 'feature', path: '/r-wt' }, worktrees)).toBe('worktree:/r-wt')
    expect(pillCardKey({ kind: 'local', name: 'main' }, worktrees)).toBe('worktree:/r')
  })
  it('opens the branch card for any other local branch and none for remotes and tags', () => {
    expect(pillCardKey({ kind: 'local', name: 'old' }, worktrees)).toBe('branch:old')
    expect(pillCardKey({ kind: 'remote', name: 'origin/main' }, worktrees)).toBeNull()
    expect(pillCardKey({ kind: 'tag', name: 'v1' }, worktrees)).toBeNull()
  })
})

describe('agentOfCoAuthor', () => {
  it('knows an agent by its name and a bare, noreply, bot or vendor address', () => {
    expect(agentOfCoAuthor('Claude Opus 5.5', 'noreply@anthropic.com')).toBe('claude')
    expect(agentOfCoAuthor('Claude', '')).toBe('claude')
    expect(agentOfCoAuthor('Codex', '')).toBe('codex')
    expect(agentOfCoAuthor('Codex', 'x@y.z')).toBeNull()
    expect(agentOfCoAuthor('Cursor Agent', 'cursoragent@cursor.com')).toBe('cursor')
    expect(agentOfCoAuthor('Copilot', 'copilot@github.com')).toBe('copilot')
    expect(agentOfCoAuthor('Gemini CLI', 'gemini[bot]@example.com')).toBe('gemini')
    // The vendor's domain with a noreply address alone is enough.
    expect(agentOfCoAuthor('AI', 'noreply@openai.com')).toBe('codex')
  })
  it('knows every agent by its own label', () => {
    for (const id of CLI_AGENTS) expect(agentOfCoAuthor(AGENT_SPECS[id].label, '')).toBe(id)
  })
  it('leaves people without a mark, whatever they are called or where they work', () => {
    expect(agentOfCoAuthor('Jane', 'jane@anthropic.com')).toBeNull()
    expect(agentOfCoAuthor('Claude Martin', 'claude@gmail.com')).toBeNull()
    expect(agentOfCoAuthor('Jacoy Yu', 'jacoy@example.com')).toBeNull()
    expect(agentOfCoAuthor('Some Bot', 'bot@example.com')).toBeNull()
  })
  it('does not match a short id that is a later word of a name', () => {
    expect(agentOfCoAuthor('Mary Pi', '')).toBeNull()
    expect(agentOfCoAuthor('Lee Amp Jones', '')).toBeNull()
    expect(agentOfCoAuthor('Anna Kiro', '')).toBeNull()
  })
})

describe('cardTime', () => {
  const now = new Date(2026, 11, 8, 15, 0).getTime()
  it('drops the year in the current one and keeps it otherwise', () => {
    expect(cardTime(new Date(2026, 11, 8, 13, 2).getTime() / 1000, now)).toBe('12-08 13:02')
    expect(cardTime(new Date(2025, 0, 3, 9, 5).getTime() / 1000, now)).toBe('2025-01-03 09:05')
  })
})
