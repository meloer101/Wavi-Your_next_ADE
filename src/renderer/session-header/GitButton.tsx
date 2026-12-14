// The session header's git button (PRD F16 v1.257, Figma 120′): the label is the worktree's next git step and runs it;
// ⌄ opens every step in a fixed order, each with its symbol, left-aligned under the button (Figma 150A). With nothing to do the label is 提交, greyed, and the ⌄ still opens. No divider: each of the two lights up on its own. The result of a step is one
// line under the button, right-aligned with it.
import { useEffect, useRef, useState } from 'react'
import { gitStepOf, withApproval, type GitStep, type GitStepId } from '@shared/git-button'
import { defineMessages } from '@shared/i18n'
import { SHORTCUTS } from '@shared/shortcuts'
import { useGitButton } from '../git-actions/facts'
import { actOnStep } from '../git-actions/act'
import { cancelCreatePr, undoCommit, undoPr } from '../git-actions/run'
import { dismissToast, useGitRuns, type GitToast, type GitUndo } from '../git-actions/runs'
import { usePrStatus } from '../pull-requests/store'
import { popupMenu } from '../ui/menu'
import { formatAccelerator, type MenuEntry } from '../ui/menu-model'
import {
  AlertCircle,
  AlertTriangleFill,
  Archive,
  ArrowDown,
  ArrowsCircle,
  ArrowUp,
  Check,
  ChevronDown,
  FolderSearch,
  GitMerge,
  GitPullRequest,
  Play,
  X,
  type IconComponent
} from '../ui/icons'
import { useMessages } from '../ui/i18n'
import { StatusGlyph } from '../ui/StatusGlyph'
import styles from './GitButton.module.css'

const M = defineMessages({
  zh: { more: '全部 git 操作', undo: '撤销', group: 'Git' },
  en: { more: 'All git actions', undo: 'Undo', group: 'Git' }
})

/** The primary step's symbol (Figma 120′, as the native app's `GitMenu.symbol`). */
const STEP_ICON: Record<GitStepId, IconComponent> = {
  commit: Check,
  approve: Check,
  push: ArrowUp,
  'push-base': ArrowUp,
  pull: ArrowDown,
  'pull-base': ArrowDown,
  update: ArrowsCircle,
  merge: GitMerge,
  'merge-pr': GitMerge,
  pr: GitPullRequest,
  'open-pr': GitPullRequest,
  review: FolderSearch,
  archive: Archive,
  continue: Play,
  abort: X,
  resolve: AlertTriangleFill,
  'merge-remote': AlertTriangleFill
}

const countText = (step: GitStep): string => (step.count ? `${step.count.way === 'up' ? '↑' : '↓'}${step.count.n}` : '')

export function GitButton({ worktreePath, sessionId }: { worktreePath: string; sessionId: string }) {
  const m = useMessages(M)
  const plan = useGitButton(worktreePath)
  const running = useGitRuns((s) => s.running[worktreePath])
  const approving = useGitRuns((s) => s.approving[worktreePath])
  const toast = useGitRuns((s) => s.toasts[worktreePath])
  const box = useRef<HTMLDivElement>(null)
  const state = plan?.state
  // Unread yet (or not a git worktree): no button.
  if (!state) return toast ? <span className={styles.wrap}><Toast worktreePath={worktreePath} toast={toast} /></span> : null
  const primary = state.primary
  // While a step runs the button keeps that step's name; it is replaced by the next one when it ends. 批准 keeps its own
  // name over the whole of its 合并 and 推送.
  const shown = approving !== undefined ? withApproval(state, approving).primary : running ? (gitStepOf(state, running) ?? primary) : primary
  const busy = running !== undefined || approving !== undefined
  const Step = primary.alert ? AlertTriangleFill : STEP_ICON[shown.id]

  const openMenu = (): void => {
    if (!box.current) return
    // The result line sits where the menu opens.
    dismissToast(worktreePath)
    const entries: MenuEntry[] = []
    for (const [index, group] of state.menu.entries()) {
      if (index > 0) entries.push({ type: 'separator' })
      for (const step of group) {
        const count = countText(step)
        entries.push({
          type: 'item',
          id: step.id,
          label: step.label,
          icon: STEP_ICON[step.id],
          enabled: step.blocker === null,
          ...(step.blocker ? { reason: step.blocker } : {}),
          ...(step.id === 'abort' ? { danger: true } : {}),
          ...(primary.id === step.id && !step.blocker ? { accelerator: SHORTCUTS['merge-worktree'] } : count ? { detail: count } : {})
        })
      }
    }
    void popupMenu(entries, box.current).then((id) => {
      const step = id ? state.menu.flat().find((s) => s.id === id) : undefined
      if (step) void actOnStep(worktreePath, step.id, { openIn: sessionId })
    })
  }

  return (
    <span className={styles.wrap}>
      <div ref={box} className={styles.button} role="group" aria-label={m.group} data-testid="git-button">
        <button
          type="button"
          className={styles.main}
          data-testid="git-primary"
          data-running={busy || undefined}
          aria-disabled={busy || shown.blocker !== null || undefined}
          aria-describedby="git-button-hint"
          onClick={() => {
            if (!busy && !shown.blocker) void actOnStep(worktreePath, shown.id, { openIn: sessionId })
          }}
        >
          {busy ? <StatusGlyph status="running" /> : <Step size={16} className={primary.alert ? styles.alert : undefined} aria-hidden />}
          <span className={styles.label}>{shown.label}</span>
          {!busy && shown.count && <span className={styles.count}>{countText(shown)}</span>}
        </button>
        <button type="button" className={styles.chevron} aria-label={m.more} aria-haspopup="menu" disabled={busy} data-testid="git-menu" onClick={openMenu}>
          <ChevronDown size={12} aria-hidden />
        </button>
        {!busy && !toast && (
          <span className={styles.hint} id="git-button-hint" role="tooltip">
            <span>{primary.blocker ?? primary.hint}</span>
            {!primary.blocker && <span className={styles.shortcut}>{formatAccelerator(SHORTCUTS['merge-worktree'])}</span>}
          </span>
        )}
      </div>
      {toast && <Toast worktreePath={worktreePath} toast={toast} />}
    </span>
  )
}

function takeBack(worktreePath: string, undo: GitUndo): void {
  if (undo.kind === 'commit') void undoCommit(worktreePath, undo.commit)
  else if (undo.kind === 'cancel-pr') cancelCreatePr(worktreePath)
  else void undoPr(worktreePath, undo)
}

/** How long a result stays; one with 撤销 stays longer. It does not go while the pointer is on it, nor while its step
 *  still runs. */
const TOAST_MS = 4_000
const UNDO_TOAST_MS = 8_000

function Toast({ worktreePath, toast }: { worktreePath: string; toast: GitToast }) {
  const m = useMessages(M)
  const [held, setHeld] = useState(false)
  const pr = usePrStatus(worktreePath)?.pr
  // A PR merged meanwhile cannot be closed.
  const undo = toast.undo?.kind === 'close-pr' && pr?.number === toast.undo.number && pr.state === 'merged' ? undefined : toast.undo
  useEffect(() => {
    if (held || toast.pending) return
    const timer = window.setTimeout(() => dismissToast(worktreePath), toast.undo ? UNDO_TOAST_MS : TOAST_MS)
    return () => window.clearTimeout(timer)
  }, [worktreePath, toast.serial, toast.undo, toast.pending, held])
  return (
    <div
      className={styles.toast}
      role="status"
      data-testid="git-toast"
      onPointerEnter={() => setHeld(true)}
      onPointerLeave={() => setHeld(false)}
    >
      {toast.pending ? (
        <StatusGlyph status="running" />
      ) : toast.ok ? (
        <Check size={14} className={styles.ok} aria-hidden />
      ) : (
        <AlertCircle size={14} className={styles.alert} aria-hidden />
      )}
      <span className={styles.toastText}>{toast.text}</span>
      {toast.detail && (
        <span className={styles.toastDetail} title={toast.detail}>
          {toast.detail}
        </span>
      )}
      {undo && (
        <button type="button" className={styles.undo} data-testid="git-undo" onClick={() => takeBack(worktreePath, undo)}>
          {m.undo}
        </button>
      )}
    </div>
  )
}
