// Claude's cross-session inboxes (socket + token per session) on disk (PRD §6.14): a session outlives the app in the
// pty daemon, and its SessionStart hook does not run again, so a restarted app must still know where to put messages.
// The file holds tokens: 0600, never logged, never sent to a window. No Electron here.
import { chmodSync, mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs'
import { dirname } from 'node:path'
import { isSessionIdText } from '@shared/dispatch'
import { parseInbox, type Inbox } from './requests'

export class InboxStore {
  /** `file` is asked at each use: the profile's folder is not settled when main's modules load. */
  constructor(private readonly file: () => string) {}

  /** What was saved; empty when there is no file or it cannot be read. Entries that are not inboxes are left out. */
  load(): Map<string, Inbox> {
    const inboxes = new Map<string, Inbox>()
    let raw: unknown
    try {
      raw = JSON.parse(readFileSync(this.file(), 'utf8'))
    } catch {
      return inboxes
    }
    if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return inboxes
    for (const [sessionId, value] of Object.entries(raw)) {
      const inbox = parseInbox(value)
      if (inbox && isSessionIdText(sessionId)) inboxes.set(sessionId, inbox)
    }
    return inboxes
  }

  /** Written whole to a temporary file and renamed into place, so a crash leaves the old file or the new one. */
  save(inboxes: ReadonlyMap<string, Inbox>): void {
    try {
      const file = this.file()
      mkdirSync(dirname(file), { recursive: true, mode: 0o700 })
      const tmp = `${file}.tmp`
      writeFileSync(tmp, JSON.stringify(Object.fromEntries(inboxes)), { mode: 0o600 })
      // `mode` applies only to a file being made: a temporary file left by a crash keeps its own.
      chmodSync(tmp, 0o600)
      renameSync(tmp, file)
    } catch (error) {
      // The code only: nothing of what was being written.
      console.error('[dispatch] could not save the inboxes:', (error as NodeJS.ErrnoException).code ?? 'unknown error')
    }
  }
}
