// A small panel hung under the chip that opened it (Figma 17 TodoPopover 261:9986 / UsagePopover 269:10201):
// right-aligned to the chip, kept inside the window, closed by Esc, a click elsewhere, a resize or the window losing
// focus. `data-covers-page` takes the built-in browser's native page away while it is open (it draws above all DOM).
// It is rendered into the window's body: a header sits in its pane's stacking context and the right panel may be
// mid-slide (transform / filter), either of which would put a fixed popover under a card or in the wrong place.
import { useEffect, useLayoutEffect, useRef, useState, type ReactNode, type RefObject } from 'react'
import { createPortal } from 'react-dom'
import { useWindowScope } from '../state/window-scope'
import { originToward } from '../ui/menu-model'
import styles from './SessionMeta.module.css'

const EDGE = 8
const GAP = 4
/** Under a toolbar chip (Figma 142C). */
const GAP_BELOW = 6
/** Under the chip with an arrow (Figma 139J): the arrow's height, and how far it stays from the popover's corners. */
const ARROW = 8
const ARROW_INSET = 16

export function Popover({
  anchor,
  label,
  onClose,
  children,
  testId,
  placement = 'below',
  className
}: {
  anchor: RefObject<HTMLElement | null>
  label: string
  onClose(): void
  children: ReactNode
  testId?: string
  /**
   * `above`: over the anchor, left edges aligned — for an anchor near the window's foot (the sidebar's 更新, Figma 36G).
   * `above-end`: over the anchor, right edges aligned (the GUI composer's context ring, Figma 52G).
   * `below-center`: under the anchor, centred on it, an arrow pointing at it (the header's meters chip, Figma 139J).
   */
  placement?: 'below' | 'above' | 'above-end' | 'below-center'
  className?: string
}) {
  const ref = useRef<HTMLDivElement>(null)
  // The window the chip is in (F20 · 多窗口).
  const { win } = useWindowScope()
  const [position, setPosition] = useState<{ left: number; top: number; origin: string; arrow?: number } | null>(null)

  useLayoutEffect(() => {
    const panel = ref.current
    const box = anchor.current?.getBoundingClientRect()
    if (!panel || !box) return
    const width = panel.offsetWidth
    const above = placement === 'above' || placement === 'above-end'
    const center = (box.left + box.right) / 2
    const wanted = placement === 'above' ? box.left : placement === 'below-center' ? center - width / 2 : box.right - width
    const left = Math.max(EDGE, Math.min(wanted, win.innerWidth - EDGE - width))
    const top = above ? Math.max(EDGE, box.top - GAP - panel.offsetHeight) : box.bottom + (placement === 'below-center' ? ARROW : GAP_BELOW)
    const arrow = placement === 'below-center' ? Math.max(left + ARROW_INSET, Math.min(center, left + width - ARROW_INSET)) : undefined
    setPosition({ left, top, origin: originToward(box, { left, top }, { width, height: panel.offsetHeight }), ...(arrow !== undefined ? { arrow } : {}) })
  }, [anchor, win, placement])

  useEffect(() => {
    const onPointerDown = (event: PointerEvent) => {
      const target = event.target as Node | null
      // The chip toggles itself; anything else outside closes.
      if (target && (ref.current?.contains(target) || anchor.current?.contains(target))) return
      onClose()
    }
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key !== 'Escape') return
      event.preventDefault()
      event.stopPropagation()
      onClose()
    }
    win.document.addEventListener('pointerdown', onPointerDown, true)
    win.addEventListener('keydown', onKeyDown, true)
    win.addEventListener('resize', onClose)
    win.addEventListener('blur', onClose)
    return () => {
      win.document.removeEventListener('pointerdown', onPointerDown, true)
      win.removeEventListener('keydown', onKeyDown, true)
      win.removeEventListener('resize', onClose)
      win.removeEventListener('blur', onClose)
    }
  }, [anchor, onClose, win])

  return createPortal(
    <>
      {position?.arrow !== undefined && <span className={styles.arrow} style={{ left: position.arrow, top: position.top - ARROW }} aria-hidden />}
      <div
        ref={ref}
        className={className ? `${styles.popover} ${className}` : styles.popover}
        role="dialog"
        aria-label={label}
        data-covers-page
        data-testid={testId}
        style={position ? { left: position.left, top: position.top, transformOrigin: position.origin } : { visibility: 'hidden' }}
      >
        {children}
      </div>
    </>,
    win.document.body
  )
}
