import type { SessionStatus } from '@shared/types'
import { STATUS_LABEL } from '@shared/session-status'
import { useLang } from './i18n'
import styles from './StatusGlyph.module.css'

/** The progress indicator's spokes: their angle and how far each has faded. */
const SPOKES = [0, 45, 90, 135, 180, 225, 270, 315].map((angle, i) => [angle, 0.3 + i * 0.1] as const)

/**
 * 14×14 status mark — Figma 138′ Status Glyph, drawn like the macOS symbols. Each state has its own shape, not just its
 * own colour: the eight spokes of a progress indicator, a filled ! (needs you), a filled check, a warning triangle, a ring,
 * a dash.
 */
export function StatusGlyph({ status }: { status: SessionStatus }) {
  // Its label follows the interface language, also inside memo'd rows.
  useLang()
  return (
    <svg className={styles.glyph} width="14" height="14" viewBox="0 0 14 14" fill="none" role="img" aria-label={STATUS_LABEL[status]}>
      {status === 'running' && (
        <g className={styles.spin} stroke="var(--status-working)" strokeWidth="1.5" strokeLinecap="round">
          {SPOKES.map(([angle, opacity]) => (
            <path key={angle} d="M7 1.25v2.5" transform={`rotate(${angle} 7 7)`} opacity={opacity} />
          ))}
        </g>
      )}
      {status === 'needs_you' && (
        <>
          <circle cx="7" cy="7" r="6.5" fill="var(--status-attention)" />
          <path d="M7 3.7v3.9" stroke="var(--mark-white)" strokeWidth="1.6" strokeLinecap="round" />
          <circle cx="7" cy="10.1" r="0.9" fill="var(--mark-white)" />
        </>
      )}
      {status === 'done_unread' && (
        <>
          <circle cx="7" cy="7" r="6.5" fill="var(--status-done)" />
          <path d="M4.2 7.2 6.2 9.2 9.9 5" stroke="var(--mark-white)" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round" />
        </>
      )}
      {status === 'error' && (
        <g stroke="var(--status-error)" strokeWidth="1.4" strokeLinecap="round" strokeLinejoin="round">
          <path d="M7 2.1 12.3 11.4H1.7Z" />
          <path d="M7 5.6V8" />
          <circle cx="7" cy="9.75" r="0.7" fill="var(--status-error)" stroke="none" />
        </g>
      )}
      {status === 'idle' && <circle cx="7" cy="7" r="5.75" stroke="var(--status-idle)" strokeWidth="1.25" />}
      {status === 'exited' && <path d="M4.25 7h5.5" stroke="var(--text-disabled)" strokeWidth="1.5" strokeLinecap="round" />}
    </svg>
  )
}
