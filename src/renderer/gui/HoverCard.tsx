// A card shown while the pointer rests on a link in the chat (Figma 90A / 90B): under the link, left edges aligned
// (over it when there is no room below), kept inside the window. It opens after a short rest and stays while the
// pointer moves into it, so its buttons can be reached. Rendered into the window's body (see session-meta/Popover).
// `besideClosest` puts it beside an enclosing element instead (the Worktree view's rows, Figma 133A): its right edge
// 8 px left of that element, its first line level with the anchor's middle; below the anchor when there is no room.
import { useCallback, useEffect, useLayoutEffect, useRef, useState, type ReactNode, type RefObject } from 'react'
import { createPortal } from 'react-dom'
import { useWindowScope } from '../state/window-scope'
import styles from './Chat.module.css'

const OPEN_MS = 350
const CLOSE_MS = 150
const EDGE = 8
const GAP = 4
const BESIDE_GAP = 8

/** Open / close timing shared by a link and its card: `hover` handlers go on both. */
export function useHoverCard(): { open: boolean; hover: { onPointerEnter(): void; onPointerLeave(): void }; close(): void } {
  const [open, setOpen] = useState(false)
  const timer = useRef<number | undefined>(undefined)
  const clear = (): void => window.clearTimeout(timer.current)
  useEffect(() => clear, [])
  const onPointerEnter = useCallback(() => {
    clear()
    timer.current = window.setTimeout(() => setOpen(true), OPEN_MS)
  }, [])
  const onPointerLeave = useCallback(() => {
    clear()
    timer.current = window.setTimeout(() => setOpen(false), CLOSE_MS)
  }, [])
  const close = useCallback(() => {
    clear()
    setOpen(false)
  }, [])
  return { open, hover: { onPointerEnter, onPointerLeave }, close }
}

/**
 * One card for a whole list (the Worktree view's rows): resting on a row opens its card after the delay, but while a
 * card is open, moving to another row swaps it at once. The card's own `hover` keeps it open.
 */
export function useHoverCards<K>(): {
  shown: K | null
  enter(key: K): void
  leave(): void
  hover: { onPointerEnter(): void; onPointerLeave(): void }
  close(): void
} {
  const [shown, setShown] = useState<K | null>(null)
  const timer = useRef<number | undefined>(undefined)
  const open = useRef(false)
  const clear = (): void => window.clearTimeout(timer.current)
  useEffect(() => clear, [])
  const set = useCallback((key: K | null) => {
    open.current = key !== null
    setShown(key)
  }, [])
  const enter = useCallback(
    (key: K) => {
      clear()
      if (open.current) set(key)
      else timer.current = window.setTimeout(() => set(key), OPEN_MS)
    },
    [set]
  )
  const leave = useCallback(() => {
    clear()
    timer.current = window.setTimeout(() => set(null), CLOSE_MS)
  }, [set])
  const close = useCallback(() => {
    clear()
    set(null)
  }, [set])
  return { shown, enter, leave, hover: { onPointerEnter: clear, onPointerLeave: leave }, close }
}

export function HoverCard({
  anchor,
  besideClosest,
  hover,
  onClose,
  children,
  className,
  testId
}: {
  anchor: RefObject<HTMLElement | null>
  /** CSS selector of the anchor's ancestor the card sits left of; with no room there, it goes below the anchor. */
  besideClosest?: string
  hover: { onPointerEnter(): void; onPointerLeave(): void }
  onClose(): void
  children: ReactNode
  className?: string
  testId?: string
}) {
  const ref = useRef<HTMLDivElement>(null)
  const { win } = useWindowScope()
  const [position, setPosition] = useState<{ left: number; top: number } | null>(null)

  useLayoutEffect(() => {
    const card = ref.current
    const el = anchor.current
    if (!card || !el) return
    // The anchor left the page (its row moved to another group): there is nowhere to place the card.
    if (!el.isConnected || (besideClosest && !el.closest(besideClosest))) {
      onClose()
      return
    }
    const box = el.getBoundingClientRect()
    const side = besideClosest ? el.closest(besideClosest)?.getBoundingClientRect() : undefined
    if (side && side.left - BESIDE_GAP - card.offsetWidth >= EDGE) {
      // The first line (not the whole card) is level with the row. offsetHeight: the pop-in scales the card's rect.
      const first = (card.firstElementChild as HTMLElement | null)?.offsetHeight ?? 0
      const lineMiddle = parseFloat(getComputedStyle(card).paddingTop) + first / 2
      const top = Math.max(EDGE, Math.min(box.top + box.height / 2 - lineMiddle, win.innerHeight - EDGE - card.offsetHeight))
      setPosition({ left: side.left - BESIDE_GAP - card.offsetWidth, top })
      return
    }
    const left = Math.max(EDGE, Math.min(box.left, win.innerWidth - EDGE - card.offsetWidth))
    const below = box.bottom + GAP
    const top = below + card.offsetHeight > win.innerHeight - EDGE ? Math.max(EDGE, box.top - GAP - card.offsetHeight) : below
    setPosition({ left, top })
  }, [anchor, besideClosest, onClose, win, children])

  // A scroll moves the link away from the card; Esc closes it like any popover. Beside the panel only a scroll that
  // carries the anchor counts: the terminal next to it scrolls with every line an agent prints.
  useEffect(() => {
    const onScroll = (event: Event): void => {
      if (!besideClosest || (event.target instanceof Node && event.target.contains(anchor.current))) onClose()
    }
    const onKeyDown = (event: KeyboardEvent): void => {
      if (event.key === 'Escape') onClose()
    }
    win.addEventListener('scroll', onScroll, true)
    win.addEventListener('keydown', onKeyDown)
    win.addEventListener('blur', onClose)
    return () => {
      win.removeEventListener('scroll', onScroll, true)
      win.removeEventListener('keydown', onKeyDown)
      win.removeEventListener('blur', onClose)
    }
  }, [onClose, win, anchor, besideClosest])

  return createPortal(
    <div
      ref={ref}
      className={className ? `${styles.hoverCard} ${className}` : styles.hoverCard}
      data-testid={testId}
      style={position ? { left: position.left, top: position.top } : { visibility: 'hidden', left: 0, top: 0 }}
      {...hover}
    >
      {children}
    </div>,
    win.document.body
  )
}
