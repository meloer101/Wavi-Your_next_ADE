// Git · 变更 (PRD F17 13B2 / F5 / F13 v1.78 / F16 v1.78, Figma 29R): the review block, then the worktree's files grouped
// 未提交 (working tree) and 已提交 (vs the base branch), each expandable to a unified diff. Every row has a fixed height, so
// long diffs render only the visible window; an open file's row and its diff are one block inset 6 from the card, and
// once its row scrolls away it is pinned to the top of the list, where one click folds it. Diff lines take inline
// review comments (F5): ＋ on a line opens an editor under it; saved comments stay there until the footer puts them into
// the agent's input line together. Below: the ship zone (a block of its own fill, no dividers, every row 28 high): the
// base's CI, the PR headline with PR #N, one facts line (this turn's checks, risk markers, the PR's facts, what its
// switches do), the switches, then either the decision surface of a stopped 自动修复 (29G / 29J) or the footer —
// 审阅全部改动 on the left while no review shows, the merge chain's moves on the right and ⋯ with all of them
// (合入链路 v2, Figma 73B–73G; the chain's state line above). An exit opens the Ship block; ⇧⌘M runs the primary when
// it is an exit (merge/store.ts), or opens the PR merge sheet when the primary is 合并 PR #N…. 未提交 rows carry a
// checkbox (73F1): the exits and 提交… commit only the ticked files. Every row ends with its 已看 mark (73A, viewed.ts);
// the header's 未看 filter (GitView) lists only what is left to read.
import { Check, ChevronDown, ChevronRight, Circle, CircleCheck, CircleDot, MessageSquare, Minus } from '../../ui/icons'
import { useEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import type { DiffRow } from '@shared/git-graph/diff'
import type { GitFileChange } from '@shared/git-graph/log'
import type { PrTarget } from '@shared/pull-requests'
import type { ShipPreflight } from '@shared/ship'
import type { Worktree } from '@shared/types'
import type { DiffLayout } from '@shared/workspace-file'
import { commentPicked } from '@shared/review-comments'
import { defineMessages } from '@shared/i18n'
import { useLang, useMessages } from '../../ui/i18n'
import { loadSavedReview } from '../../review/background'
import { ReviewBlock, useReviewShown } from '../../review/ReviewBlock'
import { ReviewButton } from '../../review/ReviewButton'
import { headlessAgent } from '@shared/agents'
import { ReviewMarker } from '../../review/ReviewMarker'
import { markKey, useReviewMarks } from '../../review/marks'
import { chainPlace, chainPlanOf, runChainCommand } from '../../pull-requests/chain-actions'
import { loadPreflight, useChainStore } from '../../pull-requests/chain-store'
import { zoneFiles, zoneHeadline, zonePrFacts, zoneShortcut, zoneShortcutShown } from '../../pull-requests/chain-zone'
import { livePr } from '../../pull-requests/exit-model'
import { useShipPaths, useShips } from '../../pull-requests/ship-runner'
import { ShipBlock } from '../../pull-requests/ShipBlock'
import { useRadarMark } from '../../conflict-radar/store'
import { useActiveSession, useWorkspace } from '../../state/workspace'
import { useSettings } from '../../settings/useSettings'
import { useTurnCheckView } from '../../turn-checks/TurnChecksTag'
import { registerPrimaryExit } from '../merge/store'
import { useReviewComments, type CommentDraft } from '../../state/review-comments'
import { IssueReport } from '../../issue-watch/IssueReport'
import { IssueApproval } from '../../issue-watch/IssueApproval'
import { approveIssue } from '../../issue-watch/approve'
import { useRecordForSession } from '../../issue-watch/store'
import { agentLabel } from '../merge/model'
import { changedFilesLabel, changeItems, endsOpenFile, preflightKey, runUnticked, tickable, tickState, itemHeight, rowAnchor, stickyFileIndex, type ChangeGroup, type ChangeItem, type DraftPlace, type SplitRow, type ViewMark } from './changes-model'
import { CommentAddButton, CommentEditor, CommentRow } from './CommentRows'
import { FactsLine, useRisks } from './FactsRows'
import { BaseCiRows } from './BaseCiRow'
import { PrStatusLine, usePrLines } from './PullRequest'
import { FixStopFooter, PrAutomationRow, useAgentOf, usePrAutomationWords, useStoppedFix } from './PrRows'
import { agentName } from '../../pull-requests/auto-fix'
import { usePrStatus, usePullRequests } from '../../pull-requests/store'
import { commentTarget, discardComments, sendComments } from './comments'
import { ChainAbort, ChainButtons, ChainHeadlineRow } from './ChainRows'
import { setAllTicked, toggleFile, toggleTicked, toggleViewedRow, type RootGit } from './store'
import { useViewed } from './viewed'
import { offsetsOf, useViewport, visibleRange } from './virtual'
import styles from './GitView.module.css'

const M = defineMessages({
  zh: {
    status: { M: '已修改', A: '新增', D: '已删除', R: '重命名', U: '冲突' } as Record<GitFileChange['status'], string>,
    reading: '正在读取改动…',
    readError: (error: string) => `无法读取改动：${error}`,
    notRepo: '不是 git 仓库',
    noAgent: '这个 worktree 没有 agent 会话',
    pickComments: '勾选要发送的审阅意见',
    sendTitle: (agent: string) => `放进 ${agent} 的输入行，看过后按回车发送`,
    sendFailed: '没能发送',
    sendTo: (agent: string, picked: number) => `发给 ${agent} · ${picked}`,
    discard: '放弃',
    untickAll: '不提交未提交的文件',
    tickAll: '提交全部未提交的文件',
    commitFile: (path: string) => `提交 ${path}`,
    openInEditor: '用默认编辑器打开',
    fold: (path: string) => `收起 ${path}`,
    approve: '批准',
    untracked: '（未跟踪）',
    renamedFrom: (path: string) => ` · 原 ${path}`,
    comments: (n: number) => `${n} 条评论`,
    viewMark: { unviewed: '未看', viewed: '已看', stale: '看过后又改了' } as Record<ViewMark, string>,
    nested: '嵌套仓库',
    tooLarge: '文件太大',
    binary: '二进制'
  },
  en: {
    status: { M: 'Modified', A: 'Added', D: 'Deleted', R: 'Renamed', U: 'Conflict' },
    reading: 'Reading changes…',
    readError: (error: string) => `Can't read changes: ${error}`,
    notRepo: 'Not a git repository',
    noAgent: 'This worktree has no agent session',
    pickComments: 'Tick the review comments to send',
    sendTitle: (agent: string) => `Put into ${agent}'s input line; press Return to send once you've checked it`,
    sendFailed: "Couldn't send",
    sendTo: (agent: string, picked: number) => `Send to ${agent} · ${picked}`,
    discard: 'Discard',
    untickAll: "Don't commit the uncommitted files",
    tickAll: 'Commit all uncommitted files',
    commitFile: (path: string) => `Commit ${path}`,
    openInEditor: 'Open in default editor',
    fold: (path: string) => `Collapse ${path}`,
    approve: 'Approve',
    untracked: ' (untracked)',
    renamedFrom: (path: string) => ` · was ${path}`,
    comments: (n: number) => `${n} ${n === 1 ? 'comment' : 'comments'}`,
    viewMark: { unviewed: 'Not viewed', viewed: 'Viewed', stale: 'Changed since viewed' },
    nested: 'Nested repo',
    tooLarge: 'File too large',
    binary: 'Binary'
  }
})
/** Items rendered beyond each edge of the viewport. */
const OVERSCAN = 20

/** The exits' preflight (Figma 29A): asked on mount and again whenever `key` (the git state and the PR's) changes or the
 *  chain is bumped (继续 / 中止); kept per worktree (chain-store.ts) so ⌘K reads the same. */
function usePreflight(target: PrTarget | null, key: string): ShipPreflight | null {
  const root = target?.root
  const worktree = target?.worktree
  const generation = useChainStore((s) => (worktree ? (s.generation[worktree] ?? 0) : 0))
  const preflight = useChainStore((s) => (worktree ? (s.preflights[worktree] ?? null) : null))
  useEffect(() => {
    if (root && worktree) void loadPreflight({ root, worktree })
  }, [root, worktree, key, generation])
  return root && worktree ? preflight : null
}

export function ChangesView({ root, git, worktree, layout }: { root: string; git: RootGit; worktree: Worktree; layout: DiffLayout }) {
  const m = useMessages(M)
  // The items' words are picked when they are built: build them again in the other language.
  const lang = useLang()
  const changes = git.changes
  const active = useActiveSession()
  const projectRoot = useWorkspace((s) => s.projects.find((p) => p.id === worktree.projectId)?.rootPath ?? null)
  const reviewer = active && active.session.worktreeId === worktree.id ? active.session.id : null
  const issueReport = useRecordForSession(reviewer ?? undefined)
  const scroller = useRef<HTMLDivElement>(null)
  const comments = useReviewComments((s) => s.byRoot[root])
  const draft = useReviewComments((s) => (s.draft?.root === root ? s.draft : null))
  const place: DraftPlace | null = useMemo(
    () => (draft ? { id: draft.id, group: draft.group, path: draft.path, side: draft.side, endLine: draft.endLine } : null),
    [draft?.id, draft?.group, draft?.path, draft?.side, draft?.endLine] // eslint-disable-line react-hooks/exhaustive-deps
  )
  const prStatus = usePrStatus(worktree.path)
  const prLive = livePr(prStatus)
  const marks = useViewed((s) => s.byWorktree[root])
  const unviewedOnly = git.unviewedOnly
  // An open Ship run commits what was ticked when it started: its selection is shown, and the checkboxes are locked
  // (a run that commits nothing — 同步, 拉取, 推送 — leaves the user's own ticks on show).
  const runPaths = useShipPaths(worktree.path)
  const unticked = useMemo(
    () => (!runPaths || !changes ? git.unticked : runUnticked(changes.uncommitted, runPaths)),
    [runPaths, changes, git.unticked]
  )
  const items = useMemo(
    () =>
      changes
        ? changeItems(changes, git.expanded, git.diffs, comments ?? [], place, layout, unticked, { marks: marks ?? {}, unviewedOnly })
        : [],
    [changes, git.expanded, git.diffs, comments, place, layout, unticked, marks, unviewedOnly, lang] // eslint-disable-line react-hooks/exhaustive-deps
  )
  const sessions = useWorkspace((s) => s.sessions)
  const worktrees = useWorkspace((s) => s.worktrees)
  const activeId = useWorkspace((s) => s.activeSessionId)
  const target = commentTarget(worktree, sessions, worktrees, activeId)
  const [sendError, setSendError] = useState<string | null>(null)
  const offsets = useMemo(() => offsetsOf(items.map(itemHeight)), [items])
  const viewport = useViewport(scroller, Boolean(changes))
  const { settings } = useSettings()
  const turnChecks = useTurnCheckView(target?.id)
  const shipping = useShips((s) => s.byWorktree[worktree.path] !== undefined)
  const shipState = useShips((s) => s.byWorktree[worktree.path] ?? null)
  const reviewShown = useReviewShown(root)
  const stopped = useStoppedFix(worktree.path, prLive?.number ?? null)
  const fixAgent = agentName(useAgentOf(worktree.path))
  const prLines = usePrLines(worktree)
  const prWords = usePrAutomationWords(worktree.path, prStatus)
  // Opening 变更 asks about the branch's PR now rather than at the next poll (main throttles it).
  useEffect(() => window.tr.pr.refresh(worktree.path), [worktree.path])
  useEffect(() => loadSavedReview(root), [root])

  // The preflight and the risk markers follow the change list and the PR.
  const prTarget: PrTarget | null = projectRoot ? { root: projectRoot, worktree: worktree.path } : null
  const local = prStatus?.local
  // The chain reads gh from its store (re-render when it changes); the preflight's GitHub facts (protection, merge
  // methods) need gh, so it is asked again once gh is known.
  const gh = usePullRequests((s) => s.gh)
  // A run that ends (同步, 拉取, 提交…) changes what the preflight reads even when the counts stay.
  const gitKey = preflightKey({
    gh,
    changes,
    pr: prLive ? { number: prLive.number, state: prLive.state, localHead: local?.head ?? null, headOid: prLive.details?.headOid ?? null } : null,
    head: git.graph?.meta.head ?? null,
    shipping
  })
  const changeKey = changes ? [...changes.committed, ...changes.uncommitted].map((c) => `${c.path}:${c.added}:${c.removed}`).join('|') : ''
  const preflight = usePreflight(prTarget, gitKey)
  const risks = useRisks(prTarget, changeKey)
  useRadarMark(projectRoot, worktree.path)

  if (changes === undefined) return <p className={styles.empty}>{m.reading}</p>
  if (changes === null) return <p className={styles.empty}>{git.changesError ? m.readError(git.changesError) : m.notRepo}</p>

  // The footer's 发给 / 放弃 are for the user's own comments; review findings are sent from the review block.
  const mine = comments?.filter((c) => c.origin !== 'review') ?? []
  const count = mine.length
  const picked = mine.filter(commentPicked).length
  const sessionId = active?.session.id ?? null
  const chainAt = chainPlace(worktree.path)
  const chainPlan = chainAt ? chainPlanOf(chainAt, { preflight, changes, prStatus, unticked: git.unticked }) : null
  const chain = chainPlan?.chain ?? null
  const onBase = chainPlan?.plan.onBase ?? false
  const idle = !shipping && !stopped
  // Ticking is for files that can be committed now: not while an operation or a stuck state holds every action.
  const ticks = chain !== null && chain.stage !== 'operation' && chain.stage !== 'stuck' ? unticked : null
  const [first, last] = visibleRange(offsets, viewport.top, viewport.height, OVERSCAN)
  const rendered = []
  for (let i = first; i < last; i++) {
    rendered.push(
      <Item key={itemKey(items[i]!, i)} root={root} git={git} item={items[i]!} top={offsets[i]!} draft={draft} end={endsOpenFile(items, i)} ticks={ticks} locked={shipping} />
    )
  }
  // The open file whose row scrolled away is pinned to the top: one click folds it and lands on its row (Figma 29L).
  const sticky = stickyFileIndex(items, offsets, viewport.top)
  const stickyItem = sticky === null ? null : items[sticky]
  let blockEnd = sticky ?? 0
  while (sticky !== null && blockEnd < items.length - 1 && !endsOpenFile(items, blockEnd)) blockEnd++
  // Near the end of its block the pinned row slides up with it instead of covering the next row.
  const stickyShift = sticky === null ? 0 : Math.min(0, offsets[blockEnd + 1]! - viewport.top - itemHeight(items[sticky]!))
  const fold = (index: number, key: string): void => {
    toggleFile(root, key)
    if (scroller.current) scroller.current.scrollTop = offsets[index]!
  }

  // 待批准: 批准 is the exit zone's primary (Figma 102B3); once the merge is recorded the chain's own moves return.
  const awaitingApproval = issueReport?.state === 'awaiting' && issueReport.approval === undefined && reviewer !== null
  const reviewSession = target?.id ?? reviewer
  const baseName = preflight?.ok ? preflight.base : (changes.base ?? 'main')
  const headline = chain && idle ? zoneHeadline(chain) : null
  const files = chain && headline ? zoneFiles(chain, preflight, null) : []
  const nothing = chain === null || chain.stage === 'empty'
  const runnable = chain?.actions.some((a) => a.blocker === null) ?? false

  // ⇧⌘M (zoneShortcut): the chain's primary when it can run, 合并 PR #N… through the chain (its reason while it cannot
  // open, never the local merge sheet past the PR), nothing for another blocked primary; the merge sheet for a worktree
  // with no primary or a stuck one.
  const shortcut = zoneShortcut(chain, idle)
  // The three steps replace the chain's headline and footer once 批准 started (Figma 102B3 / 102B4).
  const approvalFlow = issueReport !== undefined && (shipping || issueReport.approval !== undefined || issueReport.state === 'merged')
  const archiveIssue = (): void => void runChainCommand(worktree.path, 'archive', sessionId)
  const approveShortcut = awaitingApproval && reviewer !== null ? (): void => void approveIssue(issueReport, worktree.path, reviewer) : null
  const shortcutExit =
    approveShortcut ?? (shortcut === null ? null : shortcut === 'nothing' ? () => undefined : () => void runChainCommand(worktree.path, shortcut, sessionId))
  const approve = approveShortcut ? { label: m.approve, onClick: approveShortcut } : null

  // 审阅全部改动 would repeat the block's 重审; the agent's own command (让 agent 审阅) is another action. Once the branch's
  // work is in the base (merged, or only waiting for 推送 of the base) it has nothing of its own to read.
  const reviewOffered =
    reviewer !== null &&
    headlessAgent(active?.session.kind) !== null &&
    chain?.stage !== 'merged' &&
    chain?.stage !== 'unpushed' &&
    (!reviewShown || settings.review.mode === 'agent-command')
  const exits = chain && (
    <ChainButtons
      chain={chain}
      worktreePath={worktree.path}
      openIn={sessionId}
      shortcut={approve ? true : zoneShortcutShown(chain)}
      idle={idle}
      approve={approve}
    />
  )
  // With no button to show, the footer goes and ⋯ ends the PR's switch row (Figma R1-A / R1-B).
  const menuOnSwitches =
    prLive !== null && idle && !approvalFlow && !approve && chain !== null && chain.next === null && chain.second === null && count === 0 && !reviewOffered

  return (
    <>
      <PrimaryExitShortcut worktreePath={worktree.path} run={shortcutExit} />
      {/* 自动领取's report (PRD F26): the topmost block, above the review's. */}
      <IssueReport sessionId={reviewer} />
      {reviewSession && <ReviewBlock sessionId={reviewSession} root={root} />}
      <div ref={scroller} className={styles.files} role="list" aria-label={changedFilesLabel()} data-layout={layout}>
        {stickyItem?.kind === 'file' && (
          <div className={styles.stickyFile} data-testid="sticky-file" role="presentation" style={{ transform: `translateY(${stickyShift}px)` }}>
            <FileRow item={stickyItem} pinned onToggle={() => fold(sticky!, stickyItem.key)} />
            <ViewMarkButton mark={stickyItem.mark} path={stickyItem.change.path} onToggle={() => toggleViewedRow(root, stickyItem.key)} />
          </div>
        )}
        <div className={styles.filesCanvas} style={{ height: offsets[items.length] }}>
          {rendered}
        </div>
      </div>
      <div className={styles.shipZone}>
        <BaseCiRows worktree={worktree} openIn={sessionId} />
        <PrStatusLine worktree={worktree} onBase={onBase} target={target} openIn={sessionId} ghHint={headline === null} />
        {headline && !approvalFlow && <ChainHeadlineRow headline={headline} files={files} />}
        {/* While shipping, the change's own facts give way to the Ship block; the PR's stay. */}
        <FactsLine
          risks={shipping ? [] : risks}
          checks={shipping ? null : turnChecks}
          more={[...zonePrFacts(prLines?.facts ?? [], chain, headline), ...(prWords?.text ? [prWords.text] : [])]}
          note={prWords?.note ?? null}
        />
        {prStatus && <PrAutomationRow worktreePath={worktree.path} status={prStatus} trailing={menuOnSwitches ? exits : null} />}
        {shipping ? (
          issueReport && shipState?.error === null ? (
            <IssueApproval record={issueReport} run={shipState} onArchive={archiveIssue} />
          ) : (
            <ShipBlock worktree={worktree.path} base={baseName} />
          )
        ) : stopped ? (
          <FixStopFooter scope={stopped.scope} worktreePath={worktree.path} run={stopped.run} agent={fixAgent} note={stopped.note} attempts={stopped.attempts} />
        ) : approvalFlow || menuOnSwitches ? null : (
          (count > 0 || !nothing || runnable) && (
            <div className={styles.footer}>
              {count > 0 ? (
                <>
                  <button
                    type="button"
                    className={styles.ghostButton}
                    disabled={!target || picked === 0}
                    title={
                      !target
                        ? m.noAgent
                        : picked === 0
                          ? m.pickComments
                          : m.sendTitle(agentLabel(target.kind))
                    }
                    onClick={() => {
                      if (!target) return
                      setSendError(null)
                      sendComments(root, target).catch((error: unknown) => setSendError(error instanceof Error ? error.message : String(error)))
                    }}
                  >
                    <MessageSquare size={16} strokeWidth={1.75} aria-hidden />
                    {sendError ? m.sendFailed : m.sendTo(target ? agentLabel(target.kind) : 'agent', picked)}
                  </button>
                  <button type="button" className={styles.ghostButton} onClick={() => void discardComments(root)}>
                    {m.discard}
                  </button>
                </>
              ) : chain?.second?.id === 'abort' ? (
                <ChainAbort chain={chain} worktreePath={worktree.path} idle={idle} />
              ) : (
                reviewOffered && <ReviewButton sessionId={reviewer} className={styles.ghostButton} />
              )}
              <span className={styles.spacer} />
              {exits}
            </div>
          )
        )}
        {/* 批准's three steps stay in the exit zone after the runs finished, with 归档 below them (Figma 102B4). */}
        {!shipping && approvalFlow && issueReport && <IssueApproval record={issueReport} run={shipState} onArchive={archiveIssue} />}
      </div>
    </>
  )
}

/** Registers what ⇧⌘M does while this view is open on the worktree: the primary exit button (merge/store.ts). */
function PrimaryExitShortcut({ worktreePath, run }: { worktreePath: string; run: (() => void) | null }) {
  useEffect(() => (run ? registerPrimaryExit(worktreePath, run) : undefined), [worktreePath, run])
  return null
}

function itemKey(item: ChangeItem, index: number): string {
  if (item.kind === 'group') return `group:${item.title}`
  if (item.kind === 'file') return `file:${item.key}`
  // Stable across items added above, so the editor keeps its focus.
  if (item.kind === 'editor') return 'editor'
  if (item.kind === 'split') return `split:${item.key}:${index}`
  if (item.kind === 'comment') return `comment:${item.comment.id}`
  return `${item.kind}:${item.key}:${index}`
}

function Item({
  root,
  git,
  item,
  top,
  draft,
  end,
  ticks,
  locked
}: {
  root: string
  git: RootGit
  item: ChangeItem
  top: number
  draft: CommentDraft | null
  end: boolean
  /** The unticked 未提交 paths while rows can be ticked; null: no checkboxes. */
  ticks: ReadonlySet<string> | null
  /** A Ship run is open: the checkboxes show its selection and cannot change it. */
  locked: boolean
}) {
  const m = useMessages(M)
  const style = { top }
  const edge = end || undefined
  switch (item.kind) {
    case 'group': {
      const state = item.group && ticks ? tickState(git.changes?.uncommitted ?? [], ticks) : null
      return (
        <div className={styles.groupHeader} style={style} role="presentation">
          {state && (
            <button
              type="button"
              role="checkbox"
              className={styles.tick}
              aria-checked={state === 'all' ? true : state === 'none' ? false : 'mixed'}
              aria-label={state === 'all' ? m.untickAll : m.tickAll}
              disabled={locked}
              onClick={() => setAllTicked(root, state !== 'all')}
            >
              {state === 'all' ? <Check size={10} strokeWidth={2.5} aria-hidden /> : state === 'mixed' ? <Minus size={10} strokeWidth={2.5} aria-hidden /> : null}
            </button>
          )}
          <span className={styles.groupTitle}>{item.title}</span>
          <span className={styles.groupMeta}>{item.meta}</span>
        </div>
      )
    }
    case 'file': {
      const ticked = ticks && item.group === 'uncommitted' && tickable(item.change) ? !ticks.has(item.change.path) : null
      return (
        <div role="listitem" className={styles.fileItem} style={style} data-path={item.change.path} data-group={item.group} data-end={edge}>
          {ticked !== null && (
            <button
              type="button"
              role="checkbox"
              className={styles.tick}
              aria-checked={ticked}
              aria-label={m.commitFile(item.change.path)}
              disabled={locked}
              onClick={() => toggleTicked(root, item.change.path)}
            >
              {ticked && <Check size={10} strokeWidth={2.5} aria-hidden />}
            </button>
          )}
          <FileRow item={item} onToggle={() => toggleFile(root, item.key)} />
          <ViewMarkButton mark={item.mark} path={item.change.path} onToggle={() => toggleViewedRow(root, item.key)} />
        </div>
      )
    }
    case 'diff': {
      const view = git.diffs[item.key]
      const rows = () => (view?.kind === 'ready' ? view.rows : [])
      const anchor = rowAnchor(item.row)
      // The lines the comment being written covers.
      const marked =
        draft !== null &&
        anchor !== null &&
        draft.group === item.group &&
        draft.path === item.path &&
        draft.side === anchor.side &&
        anchor.line >= draft.line &&
        anchor.line <= draft.endLine
      return <DiffLine row={item.row} top={top} owner={item.key} root={root} group={item.group} path={item.path} rows={rows} marked={marked} end={end} />
    }
    case 'split': {
      const view = git.diffs[item.key]
      const rows = () => (view?.kind === 'ready' ? view.rows : [])
      const inDraft = (row: DiffRow | null, side: 'old' | 'new') => {
        const anchor = row ? rowAnchor(row) : null
        return (
          draft !== null &&
          anchor !== null &&
          anchor.side === side &&
          draft.group === item.group &&
          draft.path === item.path &&
          draft.side === side &&
          anchor.line >= draft.line &&
          anchor.line <= draft.endLine
        )
      }
      const marked = item.row.kind === 'pair' && (inDraft(item.row.old, 'old') || inDraft(item.row.new, 'new'))
      return <SplitLine row={item.row} top={top} owner={item.key} root={root} group={item.group} path={item.path} rows={rows} marked={marked} end={end} />
    }
    case 'comment':
      return <CommentRow root={root} comment={item.comment} top={top} split={item.split === true} end={end} />
    case 'editor':
      return <CommentEditor top={top} split={item.split === true} end={end} />
    case 'note':
      return (
        <p className={styles.diffNote} style={style} data-owner={item.key} data-end={edge}>
          {item.text}
          {item.open && (
            <button type="button" className={styles.noteAction} onClick={() => void window.tr.worktree.open(root, item.open!)}>
              {m.openInEditor}
            </button>
          )}
        </p>
      )
  }
}

/** A file's row (Figma FileRow 12:79 / 12:85): chevron, path, comment count, +/−. Also drawn pinned (sticky). */
function FileRow({ item, onToggle, pinned = false }: { item: Extract<ChangeItem, { kind: 'file' }>; onToggle: () => void; pinned?: boolean }) {
  const m = useMessages(M)
  const { change, open } = item
  const Chevron = open ? ChevronDown : ChevronRight
  return (
    <button
      type="button"
      className={styles.fileRow}
      aria-expanded={open}
      aria-label={pinned ? m.fold(change.path) : undefined}
      title={`${m.status[change.status]}${change.untracked ? m.untracked : ''}${change.oldPath ? m.renamedFrom(change.oldPath) : ''}`}
      onClick={onToggle}
    >
      <Chevron size={16} strokeWidth={1.75} className={styles.fileChevron} />
      <span className={styles.filePath}>{change.path}</span>
      {item.comments > 0 && (
        <span className={styles.fileComments} aria-label={m.comments(item.comments)}>
          <MessageSquare size={12} strokeWidth={1.75} aria-hidden />
          {item.comments}
        </span>
      )}
      <FileCounts change={change} />
    </button>
  )
}

const VIEW_MARK_ICON: Record<ViewMark, typeof Circle> = { unviewed: Circle, viewed: CircleCheck, stale: CircleDot }

/** The 已看 mark at the end of a file row (Figma 73A): ○ 未看, ✓ 已看, ◉ 看过后又改了 — told apart by shape. A click marks
 *  the row viewed at its current diff (an open file folds) or, when viewed, unmarks it. */
function ViewMarkButton({ mark, path, onToggle }: { mark: ViewMark; path: string; onToggle: () => void }) {
  const label = useMessages(M).viewMark[mark]
  const Icon = VIEW_MARK_ICON[mark]
  return (
    <button type="button" className={styles.viewMark} aria-label={label} title={`${label} · ${path}`} data-mark={mark} onClick={onToggle}>
      <Icon size={16} strokeWidth={1.75} aria-hidden />
    </button>
  )
}

function FileCounts({ change }: { change: GitFileChange }) {
  const m = useMessages(M)
  if (change.nested) return <span className={styles.binary}>{m.nested}</span>
  if (change.tooLarge) return <span className={styles.binary}>{m.tooLarge}</span>
  if (change.added === null) return <span className={styles.binary}>{m.binary}</span>
  return (
    <>
      <span className={styles.added}>+{change.added}</span>
      <span className={styles.removed}>−{change.removed ?? 0}</span>
    </>
  )
}

const MARKER: Record<DiffRow['kind'], string> = { hunk: '', context: '', add: '+', del: '−' }

/** Figma DiffLine (12:91): old · new gutters, marker, code; ＋ to comment shows on hover (F5). */
function DiffLine({
  row,
  top,
  owner,
  root,
  group,
  path,
  rows,
  marked,
  end
}: {
  row: DiffRow
  top: number
  owner: string
  root: string
  group: ChangeGroup
  path: string
  rows: () => readonly DiffRow[]
  marked: boolean
  end: boolean
}) {
  const marks = useReviewMarks(root, path, group)
  const anchor = rowAnchor(row)
  const found = anchor ? marks.get(markKey(anchor.side, anchor.line)) : undefined
  return (
    <div
      className={styles.diffLine}
      style={{ top }}
      data-kind={row.kind}
      data-owner={owner}
      data-line={row.new ?? row.old ?? undefined}
      data-marked={marked || undefined}
      data-end={end || undefined}
    >
      <CommentAddButton root={root} group={group} path={path} row={row} rows={rows} />
      <span className={styles.gutter}>{row.old ?? ''}</span>
      <span className={styles.gutter}>{row.new ?? ''}</span>
      <span className={styles.marker}>{MARKER[row.kind]}</span>
      <span className={styles.code}>{row.text}</span>
      {found && found.length > 0 && (
        <span className={styles.reviewMark}>
          <ReviewMarker marks={found} />
        </span>
      )}
    </div>
  )
}

/**
 * Figma DiffSplitRow (262:10029): base on the left, new on the right, a hairline between; a side without a line is a
 * quiet filler, and a hunk header spans both. ＋ to comment is on the new side only (F5).
 */
function SplitLine({
  row,
  top,
  owner,
  root,
  group,
  path,
  rows,
  marked,
  end
}: {
  row: SplitRow
  top: number
  owner: string
  root: string
  group: ChangeGroup
  path: string
  rows: () => readonly DiffRow[]
  marked: boolean
  end: boolean
}) {
  if (row.kind === 'hunk') {
    return (
      <div className={styles.diffLine} style={{ top }} data-kind="hunk" data-split data-owner={owner} data-end={end || undefined}>
        <span className={styles.splitHunk}>{row.row.text}</span>
      </div>
    )
  }
  const line = row.new?.new ?? row.old?.old ?? undefined
  return (
    <div className={styles.splitLine} style={{ top }} data-owner={owner} data-line={line} data-marked={marked || undefined} data-end={end || undefined}>
      <SplitSide row={row.old} side="old" root={root} group={group} path={path} />
      <span className={styles.splitDivider} aria-hidden />
      <SplitSide row={row.new} side="new" root={root} group={group} path={path}>
        {row.new && <CommentAddButton root={root} group={group} path={path} row={row.new} rows={rows} />}
      </SplitSide>
    </div>
  )
}

function SplitSide({ row, side, root, group, path, children }: { row: DiffRow | null; side: 'old' | 'new'; root: string; group: ChangeGroup; path: string; children?: ReactNode }) {
  const marks = useReviewMarks(root, path, group)
  if (!row) return <span className={styles.splitSide} data-kind="empty" data-side={side} />
  const kind = row.kind === 'context' ? 'context' : side === 'old' ? 'del' : 'add'
  const number = side === 'old' ? row.old : row.new
  const found = number === null ? undefined : marks.get(markKey(side, number))
  return (
    <span className={styles.splitSide} data-kind={kind} data-side={side} data-line={(side === 'old' ? row.old : row.new) ?? undefined}>
      {children}
      <span className={styles.gutter}>{side === 'old' ? row.old : row.new}</span>
      <span className={styles.marker}>{kind === 'del' ? '−' : kind === 'add' ? '+' : ''}</span>
      <span className={styles.code}>{row.text}</span>
      {kind !== 'context' && found && found.length > 0 && (
        <span className={styles.reviewMark}>
          <ReviewMarker marks={found} />
        </span>
      )}
    </span>
  )
}
