// 标注 (PRD F17 v1.297, Figma 132A–132D′): the layer over the frozen screenshot of the page, and the bottom bar that
// replaces the console row while it is on. 元素: hover frames the element under the pointer (main answers through the
// debugger session), a click selects it. 框选: drag a dashed rectangle. Each annotation gets a number; a note box
// (删除 · 加入 ↵) opens after the click and again from the number. The page's own native view is hidden meanwhile
// (`data-covers-page`: the page slot takes the screenshot, usePageSlot).
import { useEffect, useLayoutEffect, useMemo, useRef, useState, type KeyboardEvent, type PointerEvent } from 'react'
import type { AnnotateElement } from '@shared/browser'
import { defineMessages } from '@shared/i18n'
import { Cursor, SquareOutline, Trash2 } from '../../../ui/icons'
import { IconButton } from '../../../ui/IconButton'
import { useMessages } from '../../../ui/i18n'
import { addAnnotation, removeAnnotation, setAnnotationNote, useBrowser } from '../store'
import { elementLabel, labelPlacement, latestWins, popoverPlacement, regionBox, type Annotation, type Box } from './model'
import styles from './Annotate.module.css'

const M = defineMessages({
  zh: {
    elementTool: '元素',
    regionTool: '框选',
    clear: '清除',
    delete: '删除',
    add: '加入',
    notePlaceholder: '说明（可不写）',
    layer: '标注',
    mark: (n: number) => `标注 ${n}`
  },
  en: {
    elementTool: 'Element',
    regionTool: 'Region',
    clear: 'Clear',
    delete: 'Delete',
    add: 'Add',
    notePlaceholder: 'Note (optional)',
    layer: 'Annotate',
    mark: (n: number) => `Annotation ${n}`
  }
})

export type Tool = 'element' | 'region'

const NO_ANNOTATIONS: Annotation[] = []
const NOTE_WIDTH = 248
const NOTE_HEIGHT = 86

interface Hover {
  element: AnnotateElement
}

export function AnnotateLayer({ worktree, tool }: { worktree: string; tool: Tool }) {
  const m = useMessages(M)
  const list = useBrowser((s) => s.annotations[worktree] ?? NO_ANNOTATIONS)
  const root = useRef<HTMLDivElement>(null)
  const [size, setSize] = useState({ width: 0, height: 0 })
  const [hover, setHover] = useState<Hover | null>(null)
  const [drag, setDrag] = useState<{ from: { x: number; y: number }; to: { x: number; y: number } } | null>(null)
  const [openId, setOpenId] = useState<number | null>(null)
  const picking = useRef(false)

  useLayoutEffect(() => {
    const element = root.current
    if (!element) return
    const measure = () => setSize({ width: element.clientWidth, height: element.clientHeight })
    measure()
    const observer = new ResizeObserver(measure)
    observer.observe(element)
    return () => observer.disconnect()
  }, [])

  // One hover question in flight; the newest point wins. The page is frozen, so the screenshot and the DOM agree.
  const ask = useMemo(
    () =>
      latestWins(
        (point: { x: number; y: number }) => window.tr.browser.annotateAt(worktree, point.x, point.y),
        (element) => setHover(element ? { element } : null)
      ),
    [worktree]
  )

  const local = (e: PointerEvent): { x: number; y: number } => {
    const rect = root.current?.getBoundingClientRect()
    return { x: e.clientX - (rect?.left ?? 0), y: e.clientY - (rect?.top ?? 0) }
  }

  const onPointerMove = (e: PointerEvent) => {
    const at = local(e)
    if (drag) setDrag({ ...drag, to: at })
    else if (tool === 'element') ask(at)
  }

  const onPointerDown = (e: PointerEvent) => {
    if (e.button !== 0) return
    setOpenId(null)
    if (tool !== 'region') return
    e.currentTarget.setPointerCapture(e.pointerId)
    const at = local(e)
    setDrag({ from: at, to: at })
  }

  const onPointerUp = (e: PointerEvent) => {
    if (!drag) return
    const box = regionBox(drag.from, local(e), size)
    setDrag(null)
    if (!box) return
    const id = addAnnotation(worktree, { kind: 'region', box, element: null })
    if (id !== null) setOpenId(id)
  }

  // A click selects the element under it: asked again, so a pointer that moved after the last hover answer is right.
  const onClick = async (e: React.MouseEvent) => {
    if (tool !== 'element' || e.button !== 0 || picking.current) return
    const rect = root.current?.getBoundingClientRect()
    const at = { x: e.clientX - (rect?.left ?? 0), y: e.clientY - (rect?.top ?? 0) }
    picking.current = true
    try {
      const element = (await window.tr.browser.annotateAt(worktree, at.x, at.y).catch(() => null)) ?? hover?.element ?? null
      if (!element) return
      const id = addAnnotation(worktree, { kind: 'element', box: element.box, element })
      if (id !== null) {
        setHover(null)
        setOpenId(id)
      }
    } finally {
      picking.current = false
    }
  }

  const open = list.find((a) => a.id === openId) ?? null
  const dragBox: Box | null = drag
    ? { x: Math.min(drag.from.x, drag.to.x), y: Math.min(drag.from.y, drag.to.y), width: Math.abs(drag.to.x - drag.from.x), height: Math.abs(drag.to.y - drag.from.y) }
    : null

  return (
    <div
      ref={root}
      className={styles.layer}
      data-covers-page=""
      data-testid="annotate-layer"
      role="group"
      aria-label={m.layer}
      onPointerMove={onPointerMove}
      onPointerLeave={() => !drag && setHover(null)}
      onPointerDown={onPointerDown}
      onPointerUp={onPointerUp}
      onClick={(e) => void onClick(e)}
    >
      {list.map((a, i) => (
        <Marked key={a.id} annotation={a} n={i + 1} label={m.mark(i + 1)} onOpen={() => setOpenId(a.id)} />
      ))}
      {hover && !drag && !open && (
        <>
          <div className={styles.frameOuter} style={boxStyle(hover.element.box)} />
          <div className={styles.frame} data-kind="element" data-testid="annotate-hover" style={boxStyle(hover.element.box)} />
          <div className={styles.label} data-testid="annotate-label" style={labelPlacement(hover.element.box)}>
            {elementLabel(hover.element)}
          </div>
        </>
      )}
      {dragBox && (
        <>
          <div className={styles.frameOuter} style={boxStyle(dragBox)} />
          <div className={styles.frame} data-kind="region" style={boxStyle(dragBox)} />
        </>
      )}
      {open && <NoteBox key={open.id} worktree={worktree} annotation={open} page={size} onClose={() => setOpenId(null)} />}
    </div>
  )
}

const boxStyle = (box: Box) => ({ left: box.x, top: box.y, width: box.width, height: box.height })

/** One annotation: its frame and its number. */
function Marked({ annotation, n, label, onOpen }: { annotation: Annotation; n: number; label: string; onOpen: () => void }) {
  const { box } = annotation
  return (
    <>
      <div className={styles.frameOuter} style={boxStyle(box)} />
      <div className={styles.frame} data-kind={annotation.kind} style={boxStyle(box)} />
      <button
        type="button"
        className={styles.dot}
        style={{ left: Math.max(0, box.x - 8), top: Math.max(0, box.y - 8) }}
        aria-label={label}
        data-testid="annotate-dot"
        onPointerDown={(e) => e.stopPropagation()}
        onClick={(e) => {
          e.stopPropagation()
          onOpen()
        }}
      >
        {n}
      </button>
    </>
  )
}

/** The note: a textarea that grows with its text, 删除 and 加入 ↵. The note may stay empty. */
function NoteBox({ worktree, annotation, page, onClose }: { worktree: string; annotation: Annotation; page: { width: number; height: number }; onClose: () => void }) {
  const m = useMessages(M)
  const area = useRef<HTMLTextAreaElement>(null)

  useLayoutEffect(() => {
    const el = area.current
    if (!el) return
    el.style.height = 'auto'
    el.style.height = `${el.scrollHeight}px`
  }, [annotation.note])

  useEffect(() => area.current?.focus(), [])

  const onKeyDown = (e: KeyboardEvent<HTMLTextAreaElement>) => {
    if (e.nativeEvent.isComposing) return
    if (e.key === 'Enter' && !e.shiftKey) {
      e.preventDefault()
      onClose()
    } else if (e.key === 'Escape') {
      // Closes the note, not 标注: the annotation stays.
      e.preventDefault()
      e.stopPropagation()
      onClose()
    }
  }

  return (
    <div
      className={styles.note}
      data-testid="annotate-note"
      style={popoverPlacement(annotation.box, page, { width: NOTE_WIDTH, height: NOTE_HEIGHT })}
      onPointerDown={(e) => e.stopPropagation()}
      onPointerUp={(e) => e.stopPropagation()}
      onClick={(e) => e.stopPropagation()}
    >
      <textarea
        ref={area}
        className={styles.textarea}
        rows={1}
        value={annotation.note}
        placeholder={m.notePlaceholder}
        aria-label={m.notePlaceholder}
        onChange={(e) => setAnnotationNote(worktree, annotation.id, e.target.value)}
        onKeyDown={onKeyDown}
      />
      <div className={styles.noteFooter}>
        <IconButton
          label={m.delete}
          onClick={() => {
            removeAnnotation(worktree, annotation.id)
            onClose()
          }}
        >
          <Trash2 size={16} />
        </IconButton>
        <span className={styles.spacer} />
        <button type="button" className={styles.add} onClick={onClose}>
          {m.add}
          <span className={styles.enter} aria-hidden>
            ↵
          </span>
        </button>
      </div>
    </div>
  )
}

/** Replaces the console row while 标注 is on: the two tools, 清除 and the one solid button, 「发给 <agent>」. */
export function AnnotateBar({
  tool,
  onTool,
  count,
  sendLabel,
  busy,
  onClear,
  onSend
}: {
  tool: Tool
  onTool: (tool: Tool) => void
  count: number
  sendLabel: string
  busy: boolean
  onClear: () => void
  onSend: () => void
}) {
  const m = useMessages(M)
  return (
    <div className={styles.bar} data-testid="annotate-bar" role="toolbar" aria-label={m.layer}>
      <button type="button" className={styles.tool} aria-pressed={tool === 'element'} onClick={() => onTool('element')}>
        <Cursor size={16} aria-hidden />
        {m.elementTool}
      </button>
      <button type="button" className={styles.tool} aria-pressed={tool === 'region'} onClick={() => onTool('region')}>
        <SquareOutline size={16} aria-hidden />
        {m.regionTool}
      </button>
      <span className={styles.spacer} />
      <button type="button" className={styles.ghost} disabled={count === 0} onClick={onClear}>
        {m.clear}
      </button>
      <button type="button" className={styles.send} disabled={count === 0 || busy} onClick={onSend}>
        {sendLabel}
      </button>
    </div>
  )
}
