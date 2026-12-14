// Settings content (Figma 139: the floating nav, one pane beside it), shown inside SettingsDialog over the main window.
import { useRef, type KeyboardEvent } from 'react'
import { Clock, Command, Contrast, Cpu, FileText, Gauge, GitBranch, Smartphone, X, type IconComponent } from '../ui/icons'
import { create } from 'zustand'
import { defineMessages } from '@shared/i18n'
import { UpdateStatus, usePendingUpdate } from '../sidebar/UpdateStatus'
import { IconButton } from '../ui/IconButton'
import { useMessages } from '../ui/i18n'
import { AgentsPane } from './AgentsPane'
import { AppearancePane } from './AppearancePane'
import { AutomationPane } from './AutomationPane'
import { InstructionsPane } from './InstructionsPane'
import { PhonePane } from './PhonePane'
import { ShortcutsPane } from './ShortcutsPane'
import { UsagePane } from './UsagePane'
import { useSettings } from './useSettings'
import { WorktreePane } from './WorktreePane'
import styles from './SettingsApp.module.css'

// 通用 comes back with its content; an empty "即将推出" pane is a dead end (B11). The version and 检查更新
// are at the bottom of the nav, on every pane (Figma 121A, PRD v1.259). 外观 is one page: language, terminal, chat and
// accessibility (Figma 123D, PRD v1.263). 快捷键 lists every shortcut (Figma 97E, PRD v1.210).
export type SettingsPaneId = 'appearance' | 'agents' | 'instructions' | 'usage' | 'worktree' | 'automation' | 'phone' | 'shortcuts'
type PaneId = SettingsPaneId

/** The pane on show; openSettings('usage') (the sidebar's 额度, ⇧⌘U) sets it. */
export const useSettingsPane = create<{ pane: PaneId }>()(() => ({ pane: 'appearance' }))
const setPane = (pane: PaneId) => useSettingsPane.setState({ pane })

const M = defineMessages({
  zh: {
    settings: '设置',
    close: '关闭设置（Esc）',
    nav: { appearance: '外观', agents: '智能体', instructions: '指令', usage: '额度', worktree: 'Worktree', automation: '自动化', phone: '手机', shortcuts: '快捷键' }
  },
  en: {
    settings: 'Settings',
    close: 'Close settings (Esc)',
    nav: { appearance: 'Appearance', agents: 'Agents', instructions: 'Instructions', usage: 'Usage', worktree: 'Worktree', automation: 'Automation', phone: 'Phone', shortcuts: 'Shortcuts' }
  }
})

const NAV: ReadonlyArray<{ id: PaneId; Icon: IconComponent }> = [
  { id: 'appearance', Icon: Contrast },
  { id: 'agents', Icon: Cpu },
  { id: 'instructions', Icon: FileText },
  { id: 'usage', Icon: Gauge },
  { id: 'worktree', Icon: GitBranch },
  { id: 'automation', Icon: Clock },
  { id: 'phone', Icon: Smartphone },
  { id: 'shortcuts', Icon: Command }
]

export function SettingsApp({ onClose }: { onClose(): void }) {
  const { settings, loaded, updateAppearance, updatePorts, updateArchive, updateAlerts, updatePr, updateDispatch, updateRemote, updateSchedules, updatePower } = useSettings()
  const pane = useSettingsPane((s) => s.pane)
  const update = usePendingUpdate()
  const items = useRef(new Map<PaneId, HTMLButtonElement>())
  const m = useMessages(M)

  const onNavKeyDown = (event: KeyboardEvent): void => {
    const delta = event.key === 'ArrowDown' ? 1 : event.key === 'ArrowUp' ? -1 : 0
    if (delta === 0) return
    event.preventDefault()
    const index = NAV.findIndex((item) => item.id === pane)
    const next = NAV[(index + delta + NAV.length) % NAV.length]
    if (!next) return
    setPane(next.id)
    items.current.get(next.id)?.focus()
  }

  return (
    <div className={styles.window}>
      <nav className={styles.nav} aria-label={m.settings}>
        <h1 className={styles.title}>{m.settings}</h1>
        <div className={styles.items} role="tablist" aria-orientation="vertical" onKeyDown={onNavKeyDown}>
          {NAV.map(({ id, Icon }) => (
            <button
              key={id}
              ref={(node) => {
                if (node) items.current.set(id, node)
                else items.current.delete(id)
              }}
              type="button"
              role="tab"
              id={`tab-${id}`}
              aria-selected={pane === id}
              aria-controls="settings-pane"
              tabIndex={pane === id ? 0 : -1}
              className={styles.item}
              onClick={() => setPane(id)}
            >
              <span className={styles.icon}>
                <Icon size={16} aria-hidden />
              </span>
              <span>{m.nav[id]}</span>
            </button>
          ))}
        </div>
        <div className={styles.update}>
          <UpdateStatus key={update?.version ?? 'none'} initial={update ?? undefined} />
        </div>
      </nav>
      <main className={styles.content} id="settings-pane" role="tabpanel" aria-labelledby={`tab-${pane}`} data-loaded={loaded}>
        <div className={styles.closeBar}>
          <IconButton label={m.close} onClick={onClose}>
            <X size={16} />
          </IconButton>
        </div>
        {pane === 'appearance' && loaded && <AppearancePane appearance={settings.appearance} update={updateAppearance} />}
        {pane === 'worktree' && loaded && <WorktreePane
            base={settings.ports.base}
            update={(base) => updatePorts({ base })}
            archiveAfterMerge={settings.archive.afterMerge}
            updateArchiveAfterMerge={(afterMerge) => updateArchive({ afterMerge })}
          />}
        {pane === 'automation' && loaded && (
          <AutomationPane
            pr={settings.pr}
            updatePr={updatePr}
            dispatch={settings.dispatch}
            updateDispatch={updateDispatch}
            schedules={settings.schedules}
            updateSchedules={updateSchedules}
            power={settings.power}
            updatePower={updatePower}
          />
        )}
        {pane === 'phone' && loaded && <PhonePane remote={settings.remote} update={updateRemote} />}
        {pane === 'agents' && <AgentsPane />}
        {pane === 'instructions' && <InstructionsPane />}
        {pane === 'shortcuts' && <ShortcutsPane />}
        {pane === 'usage' && <UsagePane alerts={loaded ? settings.alerts : null} updateAlerts={updateAlerts} />}
      </main>
    </div>
  )
}
