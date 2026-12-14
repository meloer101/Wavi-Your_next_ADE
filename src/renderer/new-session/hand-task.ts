// A new session's first message (the 新建会话 sheet's 任务): on the CLI's command line or the GUI's launch where the
// agent has one, else typed in once the agent is ready (as dispatch does). For 看板 · GitHub's 交给 agent (PRD F9
// v1.184, Figma 77E; the phone's new-session with a task, PRD F22 v1.229 ④) the session also takes the item's title and
// link: one function for the desktop's sheet and the phone, so the session they build is the same.
import { promptOnCommandLine } from '@shared/agent-launch'
import type { AgentKind, GitHubLink, SessionId, SessionUi } from '@shared/types'
import { setLaunch } from '../dispatch/store'
import { submitPrompt, whenAgentReady } from '../session-io'
import { useWorkspace } from '../state/workspace'
import { startEagerly, whenWorktreeReady } from './creation'

/** What the task says about the session: the item's title and the link it records (Session.github). */
export interface HandedTask {
  title: string
  link: GitHubLink
}

/** `text`: sent as it is written; the phone's picked model rides on the launch, as the sheet's does. The session starts
 *  now even if nothing shows it, so the message does not wait for a visit. */
export function sendFirstMessage(id: SessionId, kind: AgentKind, ui: SessionUi, text: string, model?: string): void {
  if (kind === 'shell') return
  startEagerly(id)
  if (ui === 'gui' || promptOnCommandLine(kind)) {
    // Some CLIs take the message as a bare argument: one that begins with `-` (a list) would read as an option.
    const message = ui === 'cli' && text.startsWith('-') ? ` ${text}` : text
    setLaunch(id, { initialPrompt: message, byUser: true, ...(model ? { model } : {}) })
    return
  }
  // The wait for the agent starts after the worktree: fetching and setting one up can outlast it.
  void whenWorktreeReady(id)
    .then(async (made) => {
      if (!made) return
      await whenAgentReady(id)
      await submitPrompt(id, text)
    })
    .catch((error: unknown) => console.error('[new-session] the task did not reach the agent:', error))
}

/** `text`: null = the form left the first message empty. */
export function handTask(id: SessionId, task: HandedTask, kind: AgentKind, ui: SessionUi, text: string | null, model?: string): void {
  useWorkspace.getState().patchSession(id, { title: task.title, titleSource: 'prompt', github: task.link })
  if (text !== null) sendFirstMessage(id, kind, ui, text, model)
}
