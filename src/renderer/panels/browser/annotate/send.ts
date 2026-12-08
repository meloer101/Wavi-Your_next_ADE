// 标注: 「发给 <agent>」. The numbered screenshot is composited here, written by main, and the text (with its path) goes
// into the session's input line exactly like the console errors do: never submitted, the user reads it and presses Enter.
import type { SessionId } from '@shared/types'
import { insertIntoTerminal } from '../../../session-io'
import { burnAnnotations } from './burn'
import { formatAnnotations, type Annotation } from './model'

export async function sendAnnotations(input: { sessionId: SessionId; url: string; snapshot: string; cssWidth: number; items: readonly Annotation[] }): Promise<void> {
  const png = await burnAnnotations(input.snapshot, input.cssWidth, input.items)
  const path = await window.tr.browser.annotateSave(input.sessionId, png)
  await insertIntoTerminal(input.sessionId, formatAnnotations({ url: input.url, path, items: input.items }))
}
