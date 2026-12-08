// Each worktree's pages get their own session partition, so two worktrees serving the same localhost origin never
// share cookies, storage or service workers. No Electron imports, so it is unit-tested.
import { createHash } from 'node:crypto'

export const PARTITION_PREFIX = 'persist:tr-browser:'

/** The worktree's id: the hash in its partition name and in its `wavi-file:` addresses. */
export function worktreeKey(worktree: string): string {
  return createHash('sha256').update(worktree).digest('hex').slice(0, 16)
}

export function partitionFor(worktree: string): string {
  return `${PARTITION_PREFIX}${worktreeKey(worktree)}`
}

/** Every site that is not this machine or the LAN shares this one partition, so signing in once is enough. */
export const WEB_PARTITION = `${PARTITION_PREFIX}web`
