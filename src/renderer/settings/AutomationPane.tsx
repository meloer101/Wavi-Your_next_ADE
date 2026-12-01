// 设置 · 自动化 · PR (PRD F16 v1.63; AI 写 v1.68) and 派活 (PRD F21); 额度提醒 moved to 设置 · 额度.
// Copy and layout follow Figma 16C (457:21367): section titles, then label · control rows, no explanatory lines.
import { useState } from 'react'
import type { DispatchSettings, PowerSettings, PrSettings, ScheduleSettings } from '@shared/settings'
import { SHORTCUTS } from '@shared/shortcuts'
import { defineMessages } from '@shared/i18n'
import { useMessages } from '../ui/i18n'
import { formatAccelerator } from '../ui/menu-model'
import { openSchedules } from '../schedules/store'
import { IssueSettings } from '../issue-watch/IssueSettings'
import { Segmented } from '../ui/Segmented'
import { Button, Row, Section, Toggle } from './controls'
import styles from './AutomationPane.module.css'

const M = defineMessages({
  zh: {
    title: '自动化',
    openSchedules: '打开定时任务…',
    evidence: 'PR 正文附上检查结果',
    writer: '写提交和 PR 的工具',
    autoWriter: '自动',
    claudeWriterModel: 'Claude 写作模型',
    codexWriterModel: 'Codex 写作模型',
    writeOnOpen: '打开 PR 面板时自动写',
    dispatch: '派活',
    dispatchTools: '允许 agent 开新会话',
    autoApprove: '开新会话时不再确认',
    leader: 'leader 会话',
    schedules: '定时任务',
    pauseAll: '全部暂停',
    whileClosed: 'Wavi 关着时也运行',
    openAtLogin: '登录时在后台打开 Wavi',
    agentSchedules: '让 agent 建定时任务',
    allSchedules: '所有定时任务',
    power: '电源',
    keepAwake: '运行时阻止 Mac 睡眠',
    followCli: '跟随 CLI'
  },
  en: {
    title: 'Automation',
    openSchedules: 'Open scheduled tasks…',
    evidence: 'Add check results to the PR body',
    writer: 'Writes commits and PRs',
    autoWriter: 'Auto',
    claudeWriterModel: 'Claude writing model',
    codexWriterModel: 'Codex writing model',
    writeOnOpen: 'Write when the PR panel opens',
    dispatch: 'Dispatch',
    dispatchTools: 'Let agents open new sessions',
    autoApprove: 'Open new sessions without asking',
    leader: 'Leader session',
    schedules: 'Scheduled tasks',
    pauseAll: 'Pause all',
    whileClosed: 'Run while Wavi is closed',
    openAtLogin: 'Open Wavi in the background at login',
    agentSchedules: 'Let agents create scheduled tasks',
    allSchedules: 'All scheduled tasks',
    power: 'Power',
    keepAwake: 'Keep Mac awake while Wavi runs',
    followCli: 'CLI default'
  }
})

const MODEL = /^[A-Za-z0-9._:@/-]{0,64}$/

export function AutomationPane({
  pr,
  updatePr,
  dispatch,
  updateDispatch,
  schedules,
  updateSchedules,
  power,
  updatePower
}: {
  pr: PrSettings
  updatePr: (patch: Partial<PrSettings>) => void
  dispatch: DispatchSettings
  updateDispatch: (patch: Partial<DispatchSettings>) => void
  schedules: ScheduleSettings
  updateSchedules: (patch: Partial<ScheduleSettings>) => void
  power: PowerSettings
  updatePower: (patch: Partial<PowerSettings>) => void
}) {
  const m = useMessages(M)
  return (
    <div className={styles.page}>
      <div className={styles.form}>
        <h1 className={styles.title}>{m.title}</h1>
        <Section title="PR">
          <Row label={m.evidence}>
            <Toggle label={m.evidence} checked={pr.evidence} onChange={(evidence) => updatePr({ evidence })} />
          </Row>
          <Row label={m.writer}>
            <Segmented
              label={m.writer}
              value={pr.writer}
              options={[
                { value: 'auto', label: m.autoWriter },
                { value: 'claude', label: 'Claude' },
                { value: 'codex', label: 'Codex' }
              ]}
              onChange={(writer) => updatePr({ writer })}
            />
          </Row>
          <Row label={m.claudeWriterModel}>
            <ModelField label={m.claudeWriterModel} value={pr.writerClaudeModel} onCommit={(writerClaudeModel) => updatePr({ writerClaudeModel })} />
          </Row>
          <Row label={m.codexWriterModel}>
            <ModelField label={m.codexWriterModel} value={pr.writerCodexModel} onCommit={(writerCodexModel) => updatePr({ writerCodexModel })} />
          </Row>
          <Row label={m.writeOnOpen}>
            <Toggle label={m.writeOnOpen} checked={pr.writeOnOpen} onChange={(writeOnOpen) => updatePr({ writeOnOpen })} />
          </Row>
        </Section>
        <Section title={m.dispatch}>
          <Row label={m.dispatchTools}>
            <Toggle label={m.dispatchTools} checked={dispatch.tools} onChange={(tools) => updateDispatch({ tools })} />
          </Row>
          <Row label={m.autoApprove}>
            <Toggle
              label={m.autoApprove}
              checked={dispatch.autoApprove}
              disabled={!dispatch.tools}
              onChange={(autoApprove) => updateDispatch({ autoApprove })}
            />
          </Row>
          {/* PRD F21 v1.198, Figma 81D: offers 作为 leader in 新建会话 and 新建 leader… in a project's ⋯ menu. */}
          <Row label={m.leader}>
            <Toggle label={m.leader} checked={dispatch.leader} onChange={(leader) => updateDispatch({ leader })} />
          </Row>
        </Section>
        <Section title={m.schedules}>
          <Row label={m.pauseAll}>
            <Toggle label={m.pauseAll} checked={schedules.paused} onChange={(paused) => updateSchedules({ paused })} />
          </Row>
          <Row label={m.whileClosed}>
            <Toggle label={m.whileClosed} checked={schedules.whileClosed} onChange={(whileClosed) => updateSchedules({ whileClosed })} />
          </Row>
          <Row label={m.openAtLogin}>
            <Toggle label={m.openAtLogin} checked={schedules.openAtLogin} onChange={(openAtLogin) => updateSchedules({ openAtLogin })} />
          </Row>
          <Row label={m.agentSchedules}>
            <Toggle label={m.agentSchedules} checked={schedules.agents} onChange={(agents) => updateSchedules({ agents })} />
          </Row>
          <Row label={m.allSchedules}>
            {/* Over the settings: closing it comes back here. */}
            <Button onClick={() => openSchedules()}>
              {m.openSchedules} <span data-shortcut-hint className={styles.shortcut}>{formatAccelerator(SHORTCUTS['open-schedules'])}</span>
            </Button>
          </Row>
        </Section>
        {/* 自动领取 GitHub issue (PRD F26): its own section after 定时任务. */}
        <IssueSettings />
        <Section title={m.power}>
          <Row label={m.keepAwake}>
            <Toggle label={m.keepAwake} checked={power.keepAwake} onChange={(keepAwake) => updatePower({ keepAwake })} />
          </Row>
        </Section>
      </div>
    </div>
  )
}

function ModelField({ label, value, onCommit }: { label: string; value: string; onCommit: (model: string) => void }) {
  const [draft, setDraft] = useState<string | null>(null)
  const m = useMessages(M)
  const shown = draft ?? value
  const valid = MODEL.test(shown.trim())
  return (
    <input
      className={styles.model}
      aria-label={label}
      aria-invalid={!valid || undefined}
      autoComplete="off"
      spellCheck={false}
      placeholder={m.followCli}
      value={shown}
      onChange={(event) => setDraft(event.currentTarget.value)}
      onBlur={() => {
        const next = shown.trim()
        if (valid && next !== value) onCommit(next)
        setDraft(null)
      }}
      onKeyDown={(event) => {
        // Enter / Esc while an input method composes confirm / cancel the composition.
        if (event.nativeEvent.isComposing) return
        if (event.key === 'Enter') event.currentTarget.blur()
        else if (event.key === 'Escape') {
          setDraft(null)
          event.currentTarget.blur()
        }
      }}
    />
  )
}
