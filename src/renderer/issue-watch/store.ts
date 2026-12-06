// 自动领取 GitHub issue in the window (PRD F26): main's settings, scan reasons and issue records, kept current from
// `issueWatch.onChanged`, and the lookups the report block, 看板 · GitHub's rows and the settings section need.
import { create } from 'zustand'
import type { IssueRecord, IssueWatchState } from '@shared/issue-watch'
import type { SessionId } from '@shared/types'
import { recordForSession } from './model'

interface State {
  state: IssueWatchState | null
}

export const useIssueWatch = create<State>()(() => ({ state: null }))

let listening = false

/** Loads main's records once and follows changes from then on (the runner, the report block, the settings row). */
export function followIssueWatch(): void {
  if (listening) return
  listening = true
  window.tr.issueWatch.onChanged((state) => useIssueWatch.setState({ state }))
  void window.tr.issueWatch.get().then((state) => useIssueWatch.setState({ state }))
}

/** The record a session works on, for the session header and the report block. */
export const useRecordForSession = (sessionId: SessionId | undefined): IssueRecord | undefined =>
  useIssueWatch((s) => recordForSession(s.state?.issues ?? [], sessionId))
