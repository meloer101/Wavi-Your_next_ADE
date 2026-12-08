// Git view (PRD F17 Git · 图谱, Figma 13B / 13H): header, the scope filter and the commit graph of the whole repo.
import { ChevronDown, Ellipsis, RotateCw } from '../../ui/icons'
import { useEffect, useMemo, useState } from 'react'
import { useShallow } from 'zustand/react/shallow'
import { compareByUrgency } from '@shared/session-status'
import type { GitLogScope } from '@shared/git-graph/log'
import type { Worktree } from '@shared/types'
import { defineMessages } from '@shared/i18n'
import { useMessages } from '../../ui/i18n'
import { glyphStatus } from '../../lifecycle/present'
import { useWorkspace } from '../../state/workspace'
import { IconButton } from '../../ui/IconButton'
import { popupMenu } from '../../ui/menu'
import { PaneHeader } from '../PaneHeader'
import { GraphView } from './GraphView'
import type { SessionsByPath } from './graph-model'
import { checkForUpdates, fetchRemotes, gitAvailable, gitOf, listenForChanges, loadChanges, loadGraph, setRemotes, setScope, useGit } from './store'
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
    hideRemotes: '隐藏远程分支',
    showRemotes: '显示远程分支',
    noRemotes: ' · 无远程',
    fetchFailed: (error: string) => `拉取失败：${error}`
  },
  en: {
    scope: { all: 'All branches', worktrees: 'Worktrees only' },
    noGit: 'git not found. Install the Xcode command line tools (xcode-select --install) or git from Homebrew, then reopen.',
    fetching: 'Fetching…',
    fetch: 'Fetch',
    more: 'More',
    refresh: 'Refresh',
    hideRemotes: 'Hide remote branches',
    showRemotes: 'Show remote branches',
    noRemotes: ' · no remotes',
    fetchFailed: (error: string) => `Fetch failed: ${error}`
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
  const projectRoot = useWorkspace((s) => s.projects.find((p) => p.id === worktree.projectId)?.rootPath ?? worktree.path)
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

  return (
    <>
      <PaneHeader title="Git" context={projectName}>
        <IconButton
          label={git.fetching ? m.fetching : m.fetch}
          disabled={git.fetching}
          onClick={() => void fetchRemotes(root)}
        >
          <RotateCw size={16} className={git.fetching ? styles.spinning : undefined} />
        </IconButton>
        <IconButton
          label={m.more}
          aria-haspopup="menu"
          onClick={(e) => {
            void popupMenu([{ type: 'item', id: 'refresh', label: m.refresh }], e.currentTarget).then((choice) => {
              if (choice !== 'refresh') return
              void loadGraph(root)
              void loadChanges(root)
            })
          }}
        >
          <Ellipsis size={16} />
        </IconButton>
      </PaneHeader>
      <div className={styles.viewRow}>
        <span className={styles.spacer} />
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
          <ChevronDown size={16} />
        </button>
      </div>
      {git.fetchError && (
        <p className={styles.notice} title={git.fetchError}>
          {m.fetchFailed(git.fetchError.split('\n')[0] ?? '')}
        </p>
      )}
      <GraphView root={root} git={git} sessions={sessions} projectId={worktree.projectId} projectRoot={projectRoot} knownPaths={projectWorktrees} />
    </>
  )
}
