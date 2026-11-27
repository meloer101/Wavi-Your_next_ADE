// Plan usage and context as 40-tick gauges (PRD F11, Figma 118; the phone's sheet is Figma 108). A vendor block is its
// header (mark · name · plan or why there are no figures) over one stacked row per window: name and used %, the gauge,
// the reset. Shared by 设置 · 额度, the GUI composer's context popover and the CLI header's usage and context popovers;
// each host sets the width.
import type { CliAgent } from '@shared/agents'
import {
  contextHigh,
  contextMark,
  formatClock,
  formatReset,
  formatTokens,
  GAUGE_TICKS,
  isHigh,
  paceBar,
  tickGauge,
  windowKey,
  windowLabel,
  windowPace,
  type ContextUsage,
  type UsageVendor,
  type UsageWindow
} from '@shared/session-meta'
import { defineMessages } from '@shared/i18n'
import { useMessages } from '../ui/i18n'
import { AgentIcon } from '../ui/AgentIcon'
import styles from './UsageRows.module.css'

const M = defineMessages({ zh: { resetsAt: (clock: string) => `${clock} 恢复` }, en: { resetsAt: (clock: string) => `resets ${clock}` } })

/**
 * The filled ticks in the text color, the rest faint; the tick at `mark` (a percent) stands taller in place of the one
 * that would be there.
 */
function TickGauge({ percent, mark, kind }: { percent: number; mark?: number; kind: 'window' | 'context' }) {
  const ticks = tickGauge(percent, mark)
  return (
    <span className={styles.gauge} data-kind={kind} aria-hidden>
      {Array.from({ length: GAUGE_TICKS }, (_, i) => (
        <span key={i} className={styles.tick} data-filled={i < ticks.filled} data-mark={i === ticks.mark || undefined} />
      ))}
    </span>
  )
}

function UsageWindowRow({ vendor, w, now, testIdPrefix }: { vendor: UsageVendor; w: UsageWindow; now: number; testIdPrefix: string }) {
  const m = useMessages(M)
  const { exhausted, elapsed } = windowPace(w, now)
  const level = exhausted ? 'exhausted' : paceBar(w, now).ahead || isHigh(w.percent) ? 'ahead' : 'normal'
  return (
    <div className={styles.window} data-level={level} data-testid={`${testIdPrefix}-${vendor}-${windowKey(w).replace(':', '-')}`}>
      <div className={styles.head}>
        <span className={styles.label}>{windowLabel(vendor, w.minutes, w.scope)}</span>
        <span className={styles.value}>{w.percent}%</span>
      </div>
      {/* The tall tick is the share of the window's time that has passed; a used-up window has none. */}
      <TickGauge percent={w.percent} mark={exhausted || elapsed === undefined ? undefined : elapsed * 100} kind="window" />
      {w.resetsAt !== undefined && <span className={styles.reset}>{exhausted ? m.resetsAt(formatClock(w.resetsAt, now)) : formatReset(w.resetsAt, now)}</span>}
    </div>
  )
}

export function UsageVendorBlock({
  vendor,
  name,
  status,
  windows,
  now,
  testIdPrefix,
  testId
}: {
  vendor: CliAgent & UsageVendor
  name: string
  /** The plan, or why there are no figures. */
  status: string
  windows: readonly UsageWindow[]
  now: number
  testIdPrefix: string
  testId?: string
}) {
  return (
    <section className={styles.vendor} aria-label={name} data-testid={testId}>
      <div className={styles.agent}>
        <span className={styles.icon}>
          <AgentIcon kind={vendor} />
        </span>
        <span className={styles.name}>{name}</span>
        <span className={styles.status}>{status}</span>
      </div>
      {windows.map((w) => (
        <UsageWindowRow key={windowKey(w)} vendor={vendor} w={w} now={now} testIdPrefix={testIdPrefix} />
      ))}
    </section>
  )
}

/**
 * Figma 118A′: `context` and the used %, the token figures (the % alone without them), and the gauge with a tall tick
 * where the agent compacts by itself (80 % when that is unknown). Heavier where the agent warns.
 */
export function UsageContext({ context }: { context: ContextUsage }) {
  const { usedTokens, windowTokens } = context
  const counted = usedTokens !== undefined && windowTokens !== undefined
  return (
    <div className={styles.context} data-level={contextHigh(context) ? 'high' : 'normal'} data-testid="usage-context-row">
      <div className={styles.contextHead}>
        <span>context</span>
        <span>{context.percent}%</span>
      </div>
      <div className={styles.figures}>
        <span className={styles.figureUsed}>{counted ? formatTokens(usedTokens) : `${context.percent}%`}</span>
        {counted && <span className={styles.figureWindow}>/ {formatTokens(windowTokens)}</span>}
      </div>
      <TickGauge percent={context.percent} mark={contextMark(context)} kind="context" />
    </div>
  )
}
