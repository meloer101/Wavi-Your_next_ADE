// The terminal's own right-click menu away from links (Figma 26B): 复制 · 全选.
import { defineMessages, pick } from '@shared/i18n'
import type { SessionId } from '@shared/types'
import { popupMenu, type MenuEntry } from '../ui/menu'
import { getSurface } from './registry'

const M = defineMessages({
  zh: { copy: '复制', selectAll: '全选' },
  en: { copy: 'Copy', selectAll: 'Select all' }
})

export async function openTerminalMenu(sessionId: SessionId, at: { x: number; y: number }): Promise<void> {
  const surface = getSurface(sessionId)
  if (!surface) return
  const selection = surface.getSelection()
  const m = pick(M)
  const entries: MenuEntry[] = [
    { type: 'item', id: 'copy', label: m.copy, accelerator: 'CmdOrCtrl+C', enabled: selection !== '' },
    { type: 'item', id: 'select-all', label: m.selectAll, accelerator: 'CmdOrCtrl+A' }
  ]
  const choice = await popupMenu(entries, at)
  if (choice === 'copy') void navigator.clipboard.writeText(selection).catch(() => {})
  else if (choice === 'select-all') surface.selectAll()
}
