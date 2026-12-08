// Lines of the read-only preview (Figma 13F): number, text, change mark and, for a known language, colored tokens. Pure.
import type { LineMark, LineMarkRange } from '@shared/worktree-files'
import { highlightLines, type Token } from '../../gui/highlight'

/** Longer files show this many lines; the rest is one ⌘↵ away in the default editor. */
export const MAX_PREVIEW_LINES = 10_000

/** Longer previews are drawn plain: lowlight takes under 100 ms for 1 MB, the many colored spans cost more to draw. */
export const MAX_PREVIEW_HIGHLIGHT_CHARS = 200_000

export interface PreviewLine {
  number: number
  text: string
  mark: LineMark | null
  /** The line colored by its language; absent when the language is unknown or the file too long. */
  tokens?: Token[]
}

const expandTabs = (text: string): string => text.replace(/\t/g, '  ')

/** `marks` = the file's changed ranges, or 'all-added' for a file git does not track yet; `language` as highlight.ts names it. */
export function previewLines(
  text: string,
  marks: readonly LineMarkRange[] | 'all-added',
  language?: string
): { rows: PreviewLine[]; truncated: boolean } {
  const all = text.replace(/\r\n?/g, '\n').split('\n')
  // A final newline ends the last line; it does not start an empty one.
  if (all.length > 1 && all[all.length - 1] === '') all.pop()
  const truncated = all.length > MAX_PREVIEW_LINES
  const kept = truncated ? all.slice(0, MAX_PREVIEW_LINES) : all
  const markOf = (n: number): LineMark | null => {
    if (marks === 'all-added') return 'add'
    for (const range of marks) if (n >= range.from && n <= range.to) return range.kind
    return null
  }
  // The whole text at once, so a comment or string that spans lines keeps its color on each of them.
  const colored = language ? highlightLines(kept.join('\n'), language, MAX_PREVIEW_HIGHLIGHT_CHARS) : null
  const rows = kept.map((line, i): PreviewLine => {
    const row: PreviewLine = { number: i + 1, text: expandTabs(line), mark: markOf(i + 1) }
    const tokens = colored?.[i]
    if (tokens) row.tokens = tokens.map((t) => ({ ...t, text: expandTabs(t.text) }))
    return row
  })
  return { rows, truncated }
}
