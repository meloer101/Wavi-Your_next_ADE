// What the fake agent (e2e/fake-hook-claude.ts) was typed, for the specs that check a hand-off in its input line.
import type { FakeAgentFolder } from './fake-hook-claude'

/** What the fake agent was typed, without the bracketed-paste markers the send protocol wraps text in. */
export const typedBy = (agent: FakeAgentFolder): string => {
  const esc = String.fromCharCode(27)
  return agent.typed().split(`${esc}[200~`).join('').split(`${esc}[201~`).join('')
}
