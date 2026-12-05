// When 设置 · 指令 writes (PRD F27): 500 ms after the last keystroke, at once when the editor goes away, and whether
// content another writer put on disk may replace what the editor shows.

export const SAVE_DELAY_MS = 500

export interface Autosave {
  /** The editor's text changed. */
  edit(text: string): void
  /** Writes what is waiting now (row change, pane change, settings closed). */
  flush(): void
  /**
   * Whether an edit is not on disk yet: waiting, being written, or refused by the disk. Content from outside is then
   * ignored, as the waiting write wins.
   */
  pending(): boolean
}

export function createAutosave(options: {
  write(text: string): Promise<boolean>
  /** After every write: whether it failed. A failed text is written again with the next edit or flush. */
  onResult(failed: boolean): void
}): Autosave {
  let draft: { text: string } | null = null
  let timer: ReturnType<typeof setTimeout> | null = null

  const flush = (): void => {
    if (timer !== null) clearTimeout(timer)
    timer = null
    const sending = draft
    if (!sending) return
    void options
      .write(sending.text)
      .catch(() => false)
      .then((ok) => {
        // Only the latest edit's own write settles it: an earlier one may be followed by others still on their way.
        if (ok && draft === sending) draft = null
        options.onResult(!ok)
      })
  }

  return {
    edit(text) {
      draft = { text }
      if (timer !== null) clearTimeout(timer)
      timer = setTimeout(flush, SAVE_DELAY_MS)
    },
    flush,
    pending: () => draft !== null
  }
}
