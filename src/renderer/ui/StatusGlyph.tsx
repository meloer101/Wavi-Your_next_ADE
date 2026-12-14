import type { SessionStatus } from '@shared/types'
import { STATUS_LABEL } from '@shared/session-status'
import { useLang } from './i18n'
import { CheckCircleFill, Circle, ExclamationCircleFill, Minus, Progress, XCircleFill, type IconComponent } from './icons'
import styles from './StatusGlyph.module.css'

/** Figma 「macos设计体系」 Status Glyph: each state has its own shape, not just its own colour. */
const GLYPH: Record<SessionStatus, IconComponent> = {
  running: Progress,
  needs_you: ExclamationCircleFill,
  done_unread: CheckCircleFill,
  error: XCircleFill,
  idle: Circle,
  exited: Minus
}

export function StatusGlyph({ status }: { status: SessionStatus }) {
  // Its label follows the interface language, also inside memo'd rows.
  useLang()
  const Glyph = GLYPH[status]
  return <Glyph size={16} className={styles.glyph} data-status={status} role="img" aria-label={STATUS_LABEL[status]} />
}
