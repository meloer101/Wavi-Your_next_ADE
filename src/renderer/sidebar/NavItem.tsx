import type { ButtonHTMLAttributes, ReactNode, Ref } from 'react'
import styles from './NavItem.module.css'

/**
 * Figma 141C sidebar item: 32px row, an 18pt symbol in a 22 box, label, ⌘ hint on the right while hovered (Figma 97B;
 * none for 更新). `badge` replaces the hint: the number 总览, 额度 and 定时任务 end in.
 */
export function NavItem({
  icon,
  label,
  shortcut,
  selected = false,
  badge,
  ...rest
}: { icon: ReactNode; label: string; shortcut?: string; selected?: boolean; badge?: ReactNode } & ButtonHTMLAttributes<HTMLButtonElement> & { ref?: Ref<HTMLButtonElement> }) {
  return (
    <button type="button" className={styles.item} aria-keyshortcuts={shortcut} aria-current={selected ? 'page' : undefined} data-selected={selected} {...rest}>
      <span className={styles.icon}>{icon}</span>
      <span className={styles.label}>{label}</span>
      {badge ? <span className={styles.badge}>{badge}</span> : shortcut && <kbd data-shortcut-hint="edge" className={styles.kbd}>{shortcut}</kbd>}
    </button>
  )
}
