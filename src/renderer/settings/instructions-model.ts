import type { CliAgent } from '@shared/agents'

// When 设置 · 指令 writes (PRD F27): 500 ms after the last keystroke, at once when the editor goes away, and whether
// content another writer put on disk may replace what the editor shows.

export const SAVE_DELAY_MS = 500

/** Text the disk refused as its editor went away, for the next editor of that agent. */
const unsaved = new Map<CliAgent, string>()

export interface Autosave {
  /** The editor's text changed. */
  edit(text: string): void
  /** Writes what is waiting now (the app is quitting). */
  flush(): void
  /** The editor goes away (row change, pane change, settings closed): writes what is waiting, and keeps it if refused. */
  leave(): void
  /** Takes up the text an earlier editor could not write, as an edit still to be written; null when there is none. */
  restore(): string | null
  /**
   * Whether an edit is not on disk yet: waiting, being written, or refused by the disk. Content from outside is then
   * ignored, as the waiting write wins.
   */
  pending(): boolean
}

export function createAutosave(options: {
  agent: CliAgent
  write(text: string): Promise<boolean>
  /** After every write: whether it failed. A failed text is written again with the next edit or flush. */
  onResult(failed: boolean): void
}): Autosave {
  let draft: { text: string } | null = null
  let timer: ReturnType<typeof setTimeout> | null = null

  const send = (leaving: boolean): void => {
    if (timer !== null) clearTimeout(timer)
    timer = null
    const sending = draft
    if (!sending) return
    void options
      .write(sending.text)
      .catch(() => false)
      .then((ok) => {
        // Only the latest edit's own write settles it: an earlier one may be followed by others still on their way.
        if (ok && draft === sending) {
          draft = null
          unsaved.delete(options.agent)
        }
        if (!ok && leaving) unsaved.set(options.agent, sending.text)
        options.onResult(!ok)
      })
  }

  return {
    edit(text) {
      draft = { text }
      if (timer !== null) clearTimeout(timer)
      timer = setTimeout(() => send(false), SAVE_DELAY_MS)
    },
    flush: () => send(false),
    leave: () => send(true),
    restore() {
      const kept = unsaved.get(options.agent)
      if (kept === undefined) return null
      draft = { text: kept }
      return kept
    },
    pending: () => draft !== null
  }
}
