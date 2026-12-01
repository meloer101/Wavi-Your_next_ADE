// How a message Wavi submits by itself starts, so a hooked turn is not taken for the user's (main/hooks/bridge.ts).
// The hand-off prompts that carried it went with 自动修复 (PRD v1.260).
import { defineMessages, onLangChange, pick } from './i18n'

const M = defineMessages({
  zh: { promptMark: '（Wavi' },
  en: { promptMark: '(Wavi' }
})

/**
 * Every message Wavi itself submits into a session starts with this, so what counts the user's turns (the turn's
 * checks) can tell it from the user's own prompt. In the interface language (a live binding,
 * replaced when the language changes); isWaviPrompt knows both.
 */
export let WAVI_PROMPT_MARK = pick(M).promptMark
onLangChange(() => {
  WAVI_PROMPT_MARK = pick(M).promptMark
})

/** Both languages: a session may hold prompts Wavi wrote before the language changed. */
export const isWaviPrompt = (prompt: string): boolean => {
  const text = prompt.trimStart()
  return text.startsWith(M.zh.promptMark) || text.startsWith(M.en.promptMark)
}
