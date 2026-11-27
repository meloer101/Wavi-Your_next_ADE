// Git · 变更's PR parts (PRD F16, Figma 29R): the ship zone's headline row — what the checks say, and that they fail on
// the base too (29J), with 让 Claude 处理 for comments nobody answered (29I), 让 Claude 修复 when the checks fail and
// PR #N at the end — and the PR's facts for the zone's facts line. What went wrong last, or — without a usable gh — how
// to get one, stands in; a muted notice (a receipt such as 已创建 PR #3) only while there is no PR to show.
import { Check, CircleDashed, CircleHelp, GitPullRequest, X } from '../../ui/icons'
import { prStateLabel, prThreadsPrompt, type PrThread } from '@shared/pull-requests'
import { CHAIN_TEXT } from '@shared/ship-chain'
import type { Session, SessionId, Worktree } from '@shared/types'
import { defineMessages, pick } from '@shared/i18n'
import { useMessages } from '../../ui/i18n'
import { fixWithAgent, openPullRequest } from '../../pull-requests/actions'
import { actionableThreads } from '../../pull-requests/auto-fix'
import { baseBrokenChecks, prHeadline } from '../../pull-requests/auto-fix-model'
import { prQueryFailed, setPrNotice, usePr, usePrStatus, usePullRequests } from '../../pull-requests/store'
import { ensureAgentUp } from '../../lifecycle/agent-up'
import { insertIntoTerminal } from '../../session-io'
import { useWorkspace, showSessionKeepingPanel } from '../../state/workspace'
import { agentLabel } from '../merge/model'
import ci from './CiRows.module.css'
import styles from './GitView.module.css'

/** Read at use, so the hint follows the interface language. */
const ghHintText = (gh: 'missing' | 'signed-out'): string => (gh === 'missing' ? CHAIN_TEXT.ghMissing : CHAIN_TEXT.ghSignedOut)

const M = defineMessages({
  zh: {
    commentsTitle: (count: number, agent: string) => `把这 ${count} 条评论放进 ${agent} 的输入行，看过后按回车发送`,
    handle: (agent: string) => `让 ${agent} 处理`,
    fixTitle: (agent: string) => `把失败的检查和日志末尾放进 ${agent} 的输入行，看过后按回车发送`,
    readingLogs: '正在读取日志…',
    fix: (agent: string) => `让 ${agent} 修复`,
    openPr: (number: number) => `打开 PR #${number}`,
    openIn: (url: string) => `在内置浏览器打开 ${url}`,
    handOffFailed: (agent: string, error: string) => `没能交给 ${agent}：${error}`
  },
  en: {
    commentsTitle: (count: number, agent: string) =>
      `Put ${count === 1 ? 'this comment' : `these ${count} comments`} into ${agent}'s input line; press Return to send once you've checked it`,
    handle: (agent: string) => `Let ${agent} handle`,
    fixTitle: (agent: string) => `Put the failing checks and the end of their logs into ${agent}'s input line; press Return to send once you've checked it`,
    readingLogs: 'Reading logs…',
    fix: (agent: string) => `Let ${agent} fix`,
    openPr: (number: number) => `Open PR #${number}`,
    openIn: (url: string) => `Open ${url} in the built-in browser`,
    handOffFailed: (agent: string, error: string) => `Couldn't hand off to ${agent}: ${error}`
  }
})

/** The PR's headline and facts (Figma 29R), shared by the headline row and the zone's facts line. */
export function usePrLines(worktree: Worktree) {
  const pr = usePr(worktree.path)
  const error = usePrStatus(worktree.path)?.error ?? null
  const automation = usePullRequests((s) => s.automation[worktree.path])
  if (!pr) return null
  const live = pr.state === 'open' || pr.state === 'draft'
  const threads = live ? actionableThreads(pr) : []
  // The poll failed (合入链路 v2, Figma 73I3): the last state read may be stale, so the line says so and why.
  if (error) return { pr, live, threads: [], headline: prQueryFailed(), facts: [error.message], failed: true }
  const broken = automation?.number === pr.number ? baseBrokenChecks(automation) : []
  return { pr, live, threads, failed: false, ...prHeadline(pr, prStateLabel(pr.state), threads.length, { name: worktree.baseBranch ?? 'main', checks: broken }) }
}

const MARK = { size: 16, strokeWidth: 1.75, 'aria-hidden': true } as const

/**
 * The ship zone's first row for a PR (Figma 29R): a mark for what the checks say, the headline in strong text, the
 * agent actions it calls for and `PR #N` at the end (opens it in the built-in browser). Notices and the gh hint stand
 * in while there is no PR to show.
 */
export function PrStatusLine({
  worktree,
  onBase,
  target,
  openIn,
  ghHint = true
}: {
  worktree: Worktree
  onBase: boolean
  target: Session | null
  openIn: SessionId | null
  /** Say how to get gh while there is no PR (false: the chain's state line already says it). */
  ghHint?: boolean
}) {
  const m = useMessages(M)
  const gh = usePullRequests((s) => s.gh)
  const busy = usePullRequests((s) => s.busy[worktree.path])
  const notice = usePullRequests((s) => s.notice[worktree.path])
  const lines = usePrLines(worktree)
  const error = usePrStatus(worktree.path)?.error ?? null
  const automation = usePullRequests((s) => s.automation[worktree.path])
  const noticeRow = notice && (
    <p className={styles.reviewStatus} data-tone={notice.tone} role="status" data-testid={lines ? 'pr-notice' : 'pr-status'}>
      <span className={styles.reviewStatusText} title={notice.text}>
        {notice.text}
      </span>
    </p>
  )
  if (notice && !lines) return noticeRow
  // No PR known yet and the poll fails: only this line says so (Figma 73I3; the sidebar tag needs a PR).
  if (!lines && error && !onBase) {
    return (
      <p className={ci.headline} role="status" data-testid="pr-status" title={error.message}>
        <span className={ci.mark} data-failed="">
          <CircleHelp {...MARK} />
        </span>
        <span className={ci.headlineText}>
          {prQueryFailed()}
          <span className={ci.headlineRest}>{error.message}</span>
        </span>
      </p>
    )
  }
  if (!lines) {
    if (onBase || !ghHint || (gh !== 'missing' && gh !== 'signed-out')) return null
    return (
      <p className={styles.reviewStatus} data-tone="muted" role="status" data-testid="pr-status">
        <span className={styles.reviewStatusText} title={ghHintText(gh)}>
          {ghHintText(gh)}
        </span>
      </p>
    )
  }
  const { pr, live, threads, headline, failed } = lines
  const checks = live && !failed ? pr.checks.state : 'none'
  const Mark = failed ? CircleHelp : checks === 'failing' ? X : checks === 'passing' ? Check : checks === 'pending' ? CircleDashed : GitPullRequest
  return (
    <>
    <p className={ci.headline} role="status" data-testid="pr-status">
      <span className={ci.mark} data-checks={checks} data-failed={failed ? '' : undefined}>
        <Mark {...MARK} />
      </span>
      <span className={ci.headlineText} title={headline}>
        {headline}
      </span>
      <span className={ci.spacer} />
      {threads.length > 0 && target && (
        <button
          type="button"
          className={ci.action}
          title={m.commentsTitle(threads.length, agentLabel(target.kind))}
          onClick={() => void handleComments(worktree.path, target, pr.number, threads)}
        >
          {m.handle(agentLabel(target.kind))}
        </button>
      )}
      {/* While 自动修复 waits on the decision surface, 在这里修 there is this action. */}
      {checks === 'failing' && target && !(automation?.number === pr.number && automation.run?.kind === 'stopped') && (
        <button
          type="button"
          className={ci.action}
          disabled={busy === 'fixing'}
          title={m.fixTitle(agentLabel(target.kind))}
          onClick={() => void fixWithAgent(worktree.path, target)}
        >
          {busy === 'fixing' ? m.readingLogs : m.fix(agentLabel(target.kind))}
        </button>
      )}
      <button type="button" className={ci.link} aria-label={m.openPr(pr.number)} title={m.openIn(pr.url)} onClick={() => openPullRequest(openIn, pr.url)}>
        PR #{pr.number}
      </button>
    </p>
    {/* What went wrong last stays under the headline, so PR #N is still one click away. */}
    {notice?.tone === 'error' && noticeRow}
    </>
  )
}

/** 让 Claude 处理: puts the unresolved comments 自动修复 may act on into the agent's input line; Enter stays with the user.
 *  The agent pushes its fix to the PR's branch and replies on the threads itself (PRD F16 v1.192). */
async function handleComments(worktreePath: string, target: Session, number: number, threads: PrThread[]): Promise<void> {
  try {
    showSessionKeepingPanel(target.id)
    await ensureAgentUp(target.id)
    await insertIntoTerminal(target.id, prThreadsPrompt(number, threads, { kind: 'push', agent: agentLabel(target.kind) }))
    useWorkspace.getState().requestTerminalFocus()
  } catch (error) {
    setPrNotice(worktreePath, { tone: 'error', text: pick(M).handOffFailed(agentLabel(target.kind), error instanceof Error ? error.message : String(error)) })
  }
}
