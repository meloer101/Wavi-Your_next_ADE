// Git view (PRD F17 Git · 图谱 / 变更, Figma 13B / 13H / 13B2): header, the 图谱 / 变更 switch, and either the commit
// graph of the whole repo or the active worktree's changes. On 变更 the switch row also shows 已看 N / M and the 未看
// filter (合入链路 v2, Figma 73A).
import { ChevronDown, Ellipsis, RotateCw } from '../../ui/icons'
import { useEffect, useMemo, useState } from 'react'
import { useShallow } from 'zustand/react/shallow'
import { compareByUrgency } from '@shared/session-status'
import { reviewFiles, viewedState } from '@shared/review-progress'
import type { GitLogScope } from '@shared/git-graph/log'
import type { Worktree } from '@shared/types'
import { SPLIT_MIN_PANEL_WIDTH, type DiffLayout } from '@shared/workspace-file'
import { defineMessages } from '@shared/i18n'
import { useMessages } from '../../ui/i18n'
import { glyphStatus } from '../../lifecycle/present'
import { useWorkspace } from '../../state/workspace'
import { IconButton } from '../../ui/IconButton'
import { popupMenu } from '../../ui/menu'
import { Segmented } from '../../ui/Segmented'
import { PaneHeader } from '../PaneHeader'
import { ChangesView } from './ChangesView'
import { GraphView } from './GraphView'
import type { SessionsByPath } from './graph-model'
import {
  checkForUpdates,
  collapseAll,
  fetchRemotes,
  gitAvailable,
  gitOf,
  listenForChanges,
  loadChanges,
  loadGraph,
  setRemotes,
  setScope,
  setTab,
  setUnviewedOnly,
  useGit
} from './store'
import { useViewed } from './viewed'
import { compareLine } from './changes-model'
import styles from './GitView.module.css'

/** How often the graph checks whether a ref moved while it is on screen (linked worktrees' refs are not watched). */
const POLL_MS = 4000

const M = defineMessages({
  zh: {
    scope: { all: '全部分支', worktrees: '仅 worktree' } as Record<GitLogScope, string>,
    noGit: '未找到 git。安装 Xcode 命令行工具（xcode-select --install）或 Homebrew 的 git 后重新打开。',
    fetching: '正在拉取…',
    fetch: '拉取（fetch）',
    more: '更多',
    refresh: '刷新',
    collapseAll: '全部收起',
    gitView: 'Git 视图',
    graph: '图谱',
    changes: (count: number | null) => `变更${count === null ? '' : ` ${count}`}`,
    hideRemotes: '隐藏远程分支',
    showRemotes: '显示远程分支',
    noRemotes: ' · 无远程',
    viewed: (done: number, total: number) => `已看 ${done} / ${total}`,
    unviewed: (count: number) => `未看 ${count}`,
    fetchFailed: (error: string) => `拉取失败：${error}`,
    narrow: (width: number) => `右侧栏宽 ${width} 以上才能并排`,
    diffLayout: 'diff 布局',
    unified: '统一',
    split: '并排'
  },
  en: {
    scope: { all: 'All branches', worktrees: 'Worktrees only' },
    noGit: 'git not found. Install the Xcode command line tools (xcode-select --install) or git from Homebrew, then reopen.',
    fetching: 'Fetching…',
    fetch: 'Fetch',
    more: 'More',
    refresh: 'Refresh',
    collapseAll: 'Collapse all',
    gitView: 'Git view',
    graph: 'Graph',
    changes: (count: number | null) => `Changes${count === null ? '' : ` ${count}`}`,
    hideRemotes: 'Hide remote branches',
    showRemotes: 'Show remote branches',
    noRemotes: ' · no remotes',
    viewed: (done: number, total: number) => `Viewed ${done} / ${total}`,
    unviewed: (count: number) => `Not viewed ${count}`,
    fetchFailed: (error: string) => `Fetch failed: ${error}`,
    narrow: (width: number) => `Side by side needs a right panel at least ${width} wide`,
    diffLayout: 'Diff layout',
    unified: 'Unified',
    split: 'Split'
  }
})

export function GitView({ worktree }: { worktree: Worktree }) {
  const m = useMessages(M)
  // Checked once per app run: without git (or with only the macOS install stub) nothing else runs.
  const [installed, setInstalled] = useState<boolean | null>(null)
  useEffect(() => {
    let live = true
    void gitAvailable().then((ok) => live && setInstalled(ok))
    return () => {
      live = false
    }
  }, [])
  if (installed === false) {
    return (
      <>
        <PaneHeader title="Git" />
        <p className={styles.empty}>{m.noGit}</p>
      </>
    )
  }
  // While the (cached, cheap) check runs, the pane already asks for the graph: main refuses without git anyway.
  return <GitPane worktree={worktree} />
}

function GitPane({ worktree }: { worktree: Worktree }) {
  const m = useMessages(M)
  const root = worktree.path
  const git = useGit((s) => s.roots[root]) ?? gitOf(root)
  const projectName = useWorkspace((s) => s.projects.find((p) => p.id === worktree.projectId)?.name ?? '')
  // Every workspace worktree of this project, with its most urgent session.
  const projectWorktrees = useWorkspace(
    useShallow((s) => s.worktrees.filter((w) => w.projectId === worktree.projectId).map((w) => w.path))
  )
  const sessionList = useWorkspace((s) => s.sessions)
  const worktreeList = useWorkspace((s) => s.worktrees)
  const knownKey = projectWorktrees.join('\0')

  useEffect(() => {
    listenForChanges()
    void loadGraph(root, { known: knownKey ? knownKey.split('\0') : [] })
    window.tr.worktree.watch(root)
    const timer = window.setInterval(() => {
      if (document.visibilityState === 'visible') void checkForUpdates(root)
    }, POLL_MS)
    return () => {
      window.clearInterval(timer)
      window.tr.worktree.unwatch(root)
    }
  }, [root, knownKey])

  // 变更 waits for the graph's first page when the graph is what is shown: the first screen comes first.
  const changesWanted = git.tab === 'changes' || git.graph !== undefined
  useEffect(() => {
    if (changesWanted) void loadChanges(root, { base: worktree.baseBranch })
  }, [root, worktree.baseBranch, changesWanted])

  const realPaths = git.graph?.meta.realPaths
  const sessions = useMemo((): SessionsByPath => {
    const byPath = new Map<string, { sessionId: string; status: ReturnType<typeof glyphStatus> }>()
    for (const w of worktreeList) {
      if (w.projectId !== worktree.projectId) continue
      const [first] = sessionList.filter((s) => s.worktreeId === w.id).sort(compareByUrgency)
      if (first) byPath.set(realPaths?.[w.path] ?? w.path, { sessionId: first.id, status: glyphStatus(first) })
    }
    return byPath
  }, [worktreeList, sessionList, worktree.projectId, realPaths])

  // 并排 needs room: below SPLIT_MIN_PANEL_WIDTH it is off and the diff falls back to one column; the choice is kept.
  const preferred = useWorkspace((s) => s.diffLayout)
  const setDiffLayout = useWorkspace((s) => s.setDiffLayout)
  const roomy = useWorkspace((s) => s.rightPanelWidth >= SPLIT_MIN_PANEL_WIDTH)
  const layout: DiffLayout = preferred === 'split' && roomy ? 'split' : 'unified'

  const changeCount = git.changes ? new Set([...git.changes.uncommitted, ...git.changes.committed].map((c) => c.path)).size : null
  const onGraph = git.tab === 'graph'
  // 已看 N / M and 未看 K (Figma 73A): every row of 变更, the same file in 未提交 and 已提交 counting twice.
  const marks = useViewed((s) => s.byWorktree[root])
  const viewed = useMemo(() => (git.changes ? viewedState(reviewFiles(git.changes), marks ?? {}) : null), [git.changes, marks])

  return (
    <>
      <PaneHeader title="Git" context={onGraph ? projectName : (git.changes?.branch ?? worktree.branch)}>
        {onGraph && (
          <IconButton
            label={git.fetching ? m.fetching : m.fetch}
            disabled={git.fetching}
            onClick={() => void fetchRemotes(root)}
          >
            <RotateCw size={16} strokeWidth={1.75} className={git.fetching ? styles.spinning : undefined} />
          </IconButton>
        )}
        <IconButton
          label={m.more}
          aria-haspopup="menu"
          onClick={(e) => {
            void popupMenu(
              [
                { type: 'item', id: 'refresh', label: m.refresh },
                ...(onGraph ? [] : [{ type: 'item' as const, id: 'collapse', label: m.collapseAll, enabled: git.expanded.size > 0 }])
              ],
              e.currentTarget
            ).then((choice) => {
              if (choice === 'collapse') return collapseAll(root)
              if (choice !== 'refresh') return
              void loadGraph(root)
              void loadChanges(root)
            })
          }}
        >
          <Ellipsis size={16} strokeWidth={1.75} />
        </IconButton>
      </PaneHeader>
      <div className={styles.viewRow}>
        <Segmented
          label={m.gitView}
          variant="plain"
          semantics="tab"
          value={onGraph ? 'graph' : 'changes'}
          options={[
            { value: 'graph', label: m.graph },
            { value: 'changes', label: m.changes(changeCount) }
          ]}
          onChange={(tab) => setTab(root, tab)}
        />
        <span className={styles.spacer} />
        {onGraph ? (
          <button
            type="button"
            className={styles.filter}
            aria-haspopup="menu"
            onClick={(e) => {
              void popupMenu(
                [
                  ...(['all', 'worktrees'] as const).map((scope) => ({ type: 'item' as const, id: scope, label: m.scope[scope] })),
                  { type: 'item', id: 'remotes', label: git.remotes ? m.hideRemotes : m.showRemotes, enabled: git.scope === 'all' }
                ],
                e.currentTarget
              ).then((choice) => {
                if (choice === 'all' || choice === 'worktrees') setScope(root, choice)
                else if (choice === 'remotes') setRemotes(root, !git.remotes)
              })
            }}
          >
            {m.scope[git.scope]}
            {git.scope === 'all' && !git.remotes ? m.noRemotes : ''}
            <ChevronDown size={16} strokeWidth={1.75} />
          </button>
        ) : (
          <>
            {viewed && viewed.total > 0 && (
              <>
                <span className={styles.viewedCount} data-testid="viewed-count">
                  {m.viewed(viewed.done, viewed.total)}
                </span>
                <button
                  type="button"
                  className={styles.viewedFilter}
                  aria-pressed={git.unviewedOnly}
                  data-testid="viewed-filter"
                  onClick={() => setUnviewedOnly(root, !git.unviewedOnly)}
                >
                  {m.unviewed(viewed.total - viewed.done)}
                </button>
              </>
            )}
            {git.changes?.base && (
              <span className={styles.aheadBehind}>{compareLine(git.changes.base, git.changes.ahead, git.changes.behind)}</span>
            )}
            <LayoutSwitch layout={layout} roomy={roomy} onChange={setDiffLayout} />
          </>
        )}
      </div>
      {git.fetchError && onGraph && (
        <p className={styles.notice} title={git.fetchError}>
          {m.fetchFailed(git.fetchError.split('\n')[0] ?? '')}
        </p>
      )}
      {onGraph ? <GraphView root={root} git={git} sessions={sessions} /> : <ChangesView root={root} git={git} worktree={worktree} layout={layout} />}
    </>
  )
}

/**
 * 统一 / 并排 (PRD F5, Figma 17F / 17H). In a narrow panel 并排 is disabled and hovering the switch says why; picking it
 * earlier is remembered, so widening the panel brings it back.
 */
function LayoutSwitch({ layout, roomy, onChange }: { layout: DiffLayout; roomy: boolean; onChange(layout: DiffLayout): void }) {
  const m = useMessages(M)
  const [hint, setHint] = useState(false)
  return (
    <span
      className={styles.layoutSwitch}
      onPointerEnter={() => !roomy && setHint(true)}
      onPointerLeave={() => setHint(false)}
      aria-describedby={roomy ? undefined : 'diff-layout-hint'}
    >
      <Segmented
        label={m.diffLayout}
        variant="outline"
        value={layout}
        options={[
          { value: 'unified', label: m.unified },
          { value: 'split', label: m.split, disabled: !roomy }
        ]}
        onChange={onChange}
      />
      {!roomy && (
        <span id="diff-layout-hint" role="tooltip" className={styles.layoutHint} data-shown={hint} data-testid="diff-layout-hint">
          {m.narrow(SPLIT_MIN_PANEL_WIDTH)}
        </span>
      )}
    </span>
  )
}
