// 主理人 · 模型 · effort (PRD F9 v1.275 新建框 and 派发, Figma 127A / 127B): two buttons drawn like the GUI composer's —
// the agent's mark with its model, which opens chat's agent · model menu (gui/Composer.tsx `AgentModels`, Figma 65B)
// with the installed CLI agents, 暂不派发 and 没装; and the effort, only for a CLI with an effort flag. Names are never
// cut off. The models are asked without starting a conversation (kept in the workspace's `guiPicks`). The row, its
// project picker and its send button belong to the caller.
import { useEffect, useRef, useState, type ReactNode } from 'react'
import { createPortal } from 'react-dom'
import { AGENT_SPECS, agentName } from '@shared/agents'
import type { DispatchAgent } from '@shared/dispatch'
import { effortLabel } from '@shared/gui-chat'
import { defineMessages } from '@shared/i18n'
import type { LeaderOptions } from '../dispatch/task-deliver'
import chat from '../gui/Chat.module.css'
import { AgentModels, useMenuDismiss, walkMenu } from '../gui/Composer'
import { SheetMenu } from '../new-session/SheetMenu'
import { useWorkspace } from '../state/workspace'
import { AgentIcon } from '../ui/AgentIcon'
import { useMessages } from '../ui/i18n'
import { Check, ChevronDown, Gauge } from '../ui/icons'
import { usableLeader, type LeaderChoice } from './model'
import { effortsOf, leaderAgents, modelColumn, modelsFor, usedPick } from './picks'
import { useTaskBoard } from './store'
import styles from './LeaderPickers.module.css'

const M = defineMessages({
  zh: { leader: '主理人', effort: '推理强度', none: '暂不派发', default: '默认', defaultModel: '默认模型', defaultEffort: '默认推理强度', off: '关' },
  en: { leader: 'Leader', effort: 'Effort', none: 'Do not dispatch', default: 'Default', defaultModel: 'Default model', defaultEffort: 'Default effort', off: 'Off' }
})

const ICON = { size: 16, 'aria-hidden': true } as const

/** Who leads and how: `agent` null = 暂不派发. */
export interface LeaderSelection {
  agent: DispatchAgent | null
  options: LeaderOptions
}

type Found = Readonly<Record<string, boolean>>

const detect = (): Promise<Found | null> =>
  window.tr.app
    .detectAgents()
    .then((next) => next as unknown as Found)
    .catch(() => null)

/**
 * The remembered choice as it applies here now. `allowNone` false (派发): 暂不派发 reads as the first installed agent.
 */
export function useLeaderPickers(allowNone: boolean) {
  const [found, setFound] = useState<Found | null>(null)
  const choice = useTaskBoard((s) => s.leaderChoice)
  const picks = useTaskBoard((s) => s.leaderPicks)
  const guiPicks = useWorkspace((s) => s.guiPicks)

  useEffect(() => {
    let cancelled = false
    void detect().then((next) => !cancelled && next && setFound(next))
    return () => {
      cancelled = true
    }
  }, [])

  const wanted = (seen: Found | null, current: LeaderChoice): LeaderChoice => {
    const usable = usableLeader(current, seen)
    return usable === 'none' && !allowNone ? (leaderAgents(seen).installed[0] ?? 'none') : usable
  }
  const agent = wanted(found, choice)
  const probed = agent === 'none' ? undefined : guiPicks[agent]?.models
  const models = agent === 'none' ? [] : modelsFor(agent, probed)
  const efforts = agent === 'none' ? [] : effortsOf(agent)

  // The agent's models, asked without starting a conversation (the button names the picked one); only an installed CLI
  // with a model flag is asked.
  const ask = agent !== 'none' && found?.[agent] === true && !probed?.length && AGENT_SPECS[agent].modelFlag !== null ? agent : null
  useEffect(() => {
    if (ask === null) return
    let cancelled = false
    void window.tr.gui
      .models(ask)
      .then((result) => {
        if (cancelled || !result.ok || useWorkspace.getState().guiPicks[ask]?.modelsFrom === 'live') return
        useWorkspace.getState().rememberGuiPicks(ask, { models: result.catalog.models, modelsFrom: 'probe' })
      })
      .catch(() => {})
    return () => {
      cancelled = true
    }
  }, [ask])

  const optionsOf = (of: DispatchAgent): LeaderOptions => {
    const state = useTaskBoard.getState().leaderPicks
    const model = usedPick(state.models[of], modelsFor(of, useWorkspace.getState().guiPicks[of]?.models).map((x) => x.value))
    const effort = usedPick(state.efforts[of], effortsOf(of))
    return { ...(model ? { model } : {}), ...(effort ? { effort } : {}) }
  }

  /** What to start, looking for the installed CLIs again when the first look is not back yet. */
  const resolve = async (): Promise<LeaderSelection> => {
    const seen = found ?? (await detect())
    const chosen = seen === null ? 'none' : wanted(seen, useTaskBoard.getState().leaderChoice)
    return chosen === 'none' ? { agent: null, options: {} } : { agent: chosen, options: optionsOf(chosen) }
  }

  return {
    allowNone,
    found,
    agent,
    models,
    efforts,
    model: agent === 'none' ? undefined : usedPick(picks.models[agent], models.map((x) => x.value)),
    effort: agent === 'none' ? undefined : usedPick(picks.efforts[agent], efforts),
    resolve
  }
}

export type LeaderPickersState = ReturnType<typeof useLeaderPickers>

type Kind = 'leader' | 'effort'

export function LeaderPickers({ state, onClosed }: { state: LeaderPickersState; onClosed(): void }) {
  const m = useMessages(M)
  const [menu, setMenu] = useState<{ kind: Kind; anchor: HTMLElement } | null>(null)
  const { agent, models, efforts, model, effort } = state
  const toggle = (kind: Kind, anchor: HTMLElement): void => setMenu(menu?.kind === kind ? null : { kind, anchor })
  const effortText = (value: string): string => (value === 'off' ? m.off : effortLabel(value))
  const modelText = agent === 'none' ? m.none : model === undefined ? m.defaultModel : (models.find((x) => x.value === model)?.label ?? model)
  const close = (): void => {
    setMenu(null)
    onClosed()
  }

  return (
    <>
      <Picker label={agent === 'none' ? m.leader : `${m.leader}: ${agentName(agent)}`} popup="dialog" open={menu?.kind === 'leader'} testId="task-leader" onClick={(el) => toggle('leader', el)}>
        {agent !== 'none' && <AgentIcon kind={agent} className={styles.mark} />}
        <span className={styles.text}>{modelText}</span>
      </Picker>
      {efforts.length > 0 && (
        <Picker label={m.effort} popup="listbox" open={menu?.kind === 'effort'} testId="task-effort" onClick={(el) => toggle('effort', el)}>
          <Gauge size={14} aria-hidden />
          <span className={styles.text}>{effort === undefined ? m.defaultEffort : effortText(effort)}</span>
        </Picker>
      )}
      <MenuHost>
        {menu?.kind === 'leader' && <LeaderMenu anchor={menu.anchor} state={state} onClose={close} />}
        {menu?.kind === 'effort' && agent !== 'none' && (
          <SheetMenu
            fit
            anchor={menu.anchor}
            label={m.effort}
            sections={() => [
              { items: [{ value: '', label: m.default, icon: effort === undefined ? <Check {...ICON} /> : null }, ...efforts.map((value) => ({ value, label: effortText(value), icon: effort === value ? <Check {...ICON} /> : null }))] }
            ]}
            selected={effort ?? ''}
            onPick={(value) => {
              useTaskBoard.getState().setLeaderPick('efforts', agent, value === '' ? null : value)
              close()
            }}
            onClose={(refocus) => {
              setMenu(null)
              if (refocus) onClosed()
            }}
          />
        )}
      </MenuHost>
    </>
  )
}

const GAP = 4
const EDGE = 16
/** The chat menu's height and the width of its two columns (Chat.module.css `.pickerColumn`). */
const MENU_HEIGHT = 360
const MENU_WIDTH = 220 + 2 + 180

function menuPlace(button: DOMRect): { left: number; top?: number; bottom?: number; room: number } {
  const below = window.innerHeight - button.bottom - GAP - EDGE
  const above = button.top - GAP - EDGE
  const up = below < MENU_HEIGHT && above > below
  const left = Math.max(EDGE, Math.min(button.left, window.innerWidth - EDGE - MENU_WIDTH))
  const room = Math.min(MENU_HEIGHT, up ? above : below)
  return up ? { left, bottom: window.innerHeight - button.top + GAP, room } : { left, top: button.bottom + GAP, room }
}

/**
 * Chat's agent · model menu (Figma 127B) under its button, over it when the room below is the smaller one; never
 * taller than that room (it scrolls). A pick is an agent with one of its models, or 暂不派发.
 */
function LeaderMenu({ anchor, state, onClose }: { anchor: HTMLElement; state: LeaderPickersState; onClose(): void }) {
  const m = useMessages(M)
  const ref = useRef<HTMLDivElement>(null)
  // Placed once, as it opens.
  const [place] = useState(() => menuPlace(anchor.getBoundingClientRect()))
  const { agent, found, model, allowNone } = state
  const { installed, missing } = leaderAgents(found)
  const dismiss = (): void => {
    anchor.focus()
    onClose()
  }
  useMenuDismiss(ref, anchor, dismiss)

  useEffect(() => {
    ref.current?.querySelector<HTMLElement>('[aria-checked="true"], [role="menuitemradio"], [role="menuitem"]')?.focus({ preventScroll: true })
  }, [])

  const store = useTaskBoard.getState()
  return createPortal(
    <div
      ref={ref}
      className={`${chat.pickerPair} ${styles.menu}`}
      data-up={place?.bottom !== undefined || undefined}
      role="dialog"
      aria-label={m.leader}
      data-testid="task-leader-menu"
      // 派发's popover and the board leave a press in here alone.
      data-new-session-menu
      style={{ left: place.left, top: place.top, bottom: place.bottom, ['--menu-room' as string]: `${place.room}px` }}
      onKeyDown={walkMenu}
    >
      <AgentModels
        menu={{ installed, missing }}
        agent={agent === 'none' ? null : agent}
        asks={(id) => AGENT_SPECS[id].modelFlag !== null}
        column={(id, listed) => modelColumn(id, listed, { agent, model }, m.default)}
        {...(allowNone
          ? {
              none: {
                label: m.none,
                checked: agent === 'none',
                onPick: () => {
                  store.setLeaderChoice('none')
                  onClose()
                }
              }
            }
          : {})}
        onAgent={(next, picked) => {
          store.setLeaderChoice(next)
          store.setLeaderPick('models', next, picked ? picked : null)
          onClose()
        }}
      />
    </div>,
    document.body
  )
}

/** The menus are portalled to <body>, but React still bubbles their events up through here: keep them off the canvas. */
export function MenuHost({ children }: { children: ReactNode }) {
  return (
    <div className={styles.menuHost} onPointerDown={(e) => e.stopPropagation()} onClick={(e) => e.stopPropagation()} onWheel={(e) => e.stopPropagation()} onContextMenu={(e) => e.stopPropagation()}>
      {children}
    </div>
  )
}

/** One of the box's pickers, drawn like the GUI composer's. */
export function Picker({ label, popup, open, testId, onClick, children }: { label: string; popup: 'dialog' | 'listbox'; open: boolean; testId: string; onClick(anchor: HTMLElement): void; children: ReactNode }) {
  return (
    <button type="button" className={`${chat.picker} ${styles.picker}`} aria-label={label} aria-haspopup={popup} aria-expanded={open} data-testid={testId} onClick={(e) => onClick(e.currentTarget)}>
      {children}
      <ChevronDown size={12} aria-hidden />
    </button>
  )
}
