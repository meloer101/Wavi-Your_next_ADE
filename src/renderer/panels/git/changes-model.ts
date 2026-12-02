// Which 未提交 files the next commit takes, and when the exits' preflight is asked again. Pure; the git button and the
// phone's exits read it.
import type { GitChanges, GitFileChange } from '@shared/git-graph/log'

/** A row that can be ticked: a nested repository is not committed from here. */
export const tickable = (change: Pick<GitFileChange, 'nested'>): boolean => !change.nested

/** The paths 提交… and the exits commit: the tickable rows that are not unticked. */
export function tickedPaths(uncommitted: readonly GitFileChange[], unticked: ReadonlySet<string>): string[] {
  return uncommitted.filter((c) => tickable(c) && !unticked.has(c.path)).map((c) => c.path)
}

/**
 * When the git button asks for the exits' preflight again: gh, the counts, the PR, the branch head (an amend or a reset that
 * keeps every count still moves it; null until the graph's first page names it), and a run opening or ending.
 */
export function preflightKey(parts: {
  gh: string | null
  changes: Pick<GitChanges, 'base' | 'ahead' | 'behind' | 'uncommitted'> | null | undefined
  pr: { number: number; state: string; localHead: string | null; headOid: string | null } | null
  head: string | null
  shipping: boolean
}): string {
  const { changes, pr } = parts
  return [parts.gh, changes?.base, changes?.ahead, changes?.behind, changes?.uncommitted.length, pr?.number, pr?.state, pr?.localHead, pr?.headOid, parts.head, parts.shipping].join(':')
}

/** Unticked paths still in the list (a committed or reverted file leaves; the same path coming back starts ticked). */
export function pruneUnticked(unticked: ReadonlySet<string>, uncommitted: readonly GitFileChange[]): ReadonlySet<string> {
  if (unticked.size === 0) return unticked
  const listed = new Set(uncommitted.map((c) => c.path))
  const kept = [...unticked].filter((p) => listed.has(p))
  return kept.length === unticked.size ? unticked : new Set(kept)
}
