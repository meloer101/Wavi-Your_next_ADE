// Form atoms for the settings window — Figma components Select (12:126), Slider (12:137) and
// Toggle (12:136); Segment (9:54) is the shared ui/Segmented.
import { Fragment, useCallback, useEffect, useId, useMemo, useRef, useState, type CSSProperties, type KeyboardEvent, type ReactNode } from 'react'
import { Check, ChevronDown } from '../ui/icons'
import { defineMessages } from '@shared/i18n'
import { useMessages } from '../ui/i18n'
import styles from './controls.module.css'

const M = defineMessages({
  zh: {
    preview: '预览',
    searchOrType: '搜索或输入名称',
    noMatches: '没有匹配项',
    useTyped: (typed: string) => `使用 “${typed}”`
  },
  en: {
    preview: 'Preview',
    searchOrType: 'Search or type a name',
    noMatches: 'No matches',
    useTyped: (typed: string) => `Use “${typed}”`
  }
})

const COMMIT_DELAY_MS = 50

/** Shows a draft while a continuous control is being dragged and commits it ~50 ms after the last change. */
function useDraft<T>(value: T, onCommit: (value: T) => void): { shown: T; push: (next: T) => void } {
  const [draft, setDraft] = useState<T | null>(null)
  const timer = useRef<number | undefined>(undefined)
  const latest = useRef(onCommit)
  useEffect(() => {
    latest.current = onCommit
  })
  useEffect(() => () => window.clearTimeout(timer.current), [])
  const push = useCallback((next: T) => {
    setDraft(next)
    window.clearTimeout(timer.current)
    timer.current = window.setTimeout(() => {
      latest.current(next)
      setDraft(null)
    }, COMMIT_DELAY_MS)
  }, [])
  return { shown: draft ?? value, push }
}

/* ---------- layout ---------- */

export function Section({ title, children }: { title: string; children: ReactNode }) {
  return (
    <section className={styles.section} aria-label={title}>
      <h2 className={styles.sectionTitle}>{title}</h2>
      {children}
    </section>
  )
}

export function Row({ label, children, id }: { label: string; children: ReactNode; id?: string }) {
  return (
    <div className={styles.row} role="group" aria-label={label} data-row={id}>
      <span className={styles.rowLabel}>{label}</span>
      <div className={styles.rowControl}>{children}</div>
    </div>
  )
}

/** A quiet filled button, 28 high. */
export function Button({ children, disabled = false, onClick }: { children: ReactNode; disabled?: boolean; onClick: () => void }) {
  return (
    <button type="button" className={styles.button} disabled={disabled} onClick={onClick}>
      {children}
    </button>
  )
}

/** 外观 (Figma 123D): the form with the page's live preview beside it. */
export function PreviewPage({ title, children, preview, caption }: { title: string; children: ReactNode; preview: ReactNode; caption: string }) {
  const m = useMessages(M)
  return (
    <div className={styles.page}>
      <div className={styles.form}>
        <h1 className={styles.title}>{title}</h1>
        {children}
      </div>
      <div className={styles.previewColumn}>
        <h2 className={styles.previewTitle}>{m.preview}</h2>
        {preview}
        <p className={styles.caption} data-testid="preview-caption">
          {caption}
        </p>
      </div>
    </div>
  )
}

/* ---------- Toggle ---------- */

export function Toggle({ checked, onChange, label, disabled = false }: { checked: boolean; onChange: (checked: boolean) => void; label: string; disabled?: boolean }) {
  return (
    <button type="button" role="switch" aria-checked={checked} aria-label={label} className={styles.toggle} disabled={disabled} onClick={() => onChange(!checked)}>
      <span className={styles.toggleKnob} />
    </button>
  )
}

/* ---------- Slider ---------- */

export function Slider({
  value,
  min,
  max,
  step,
  onCommit,
  format,
  label
}: {
  value: number
  min: number
  max: number
  step: number
  onCommit: (value: number) => void
  format: (value: number) => string
  label: string
}) {
  const { shown, push } = useDraft(value, onCommit)
  const pct = ((shown - min) / (max - min)) * 100
  return (
    <div className={styles.slider}>
      <input
        type="range"
        className={styles.range}
        min={min}
        max={max}
        step={step}
        value={shown}
        aria-label={label}
        aria-valuetext={format(shown)}
        style={{ '--pct': `${pct}%` } as CSSProperties}
        onChange={(event) => push(Number(event.currentTarget.value))}
      />
      <output className={styles.sliderValue}>{format(shown)}</output>
    </div>
  )
}

/* ---------- Select (listbox popover) ---------- */

export interface SelectOption {
  value: string
  label: string
  /** Renders the label in this style (font menus show each family in its own face). */
  labelStyle?: CSSProperties
  /** Right-aligned secondary text, e.g. a font sample. */
  sample?: string
  sampleStyle?: CSSProperties
  /** Options with a group get a heading where the group changes; callers pass them already in group order. */
  group?: string
}

export function Select({
  value,
  options,
  onChange,
  label,
  allowCustom = false,
  placeholder: placeholderProp,
  emptyText: emptyTextProp,
  displayLabel
}: {
  value: string
  options: readonly SelectOption[]
  onChange: (value: string) => void
  label: string
  /** Adds a search field; Enter on text that matches no option selects the typed text itself. */
  allowCustom?: boolean
  placeholder?: string
  emptyText?: string
  /** Style/label for the closed button when `value` is not an option. */
  displayLabel?: SelectOption
}) {
  const m = useMessages(M)
  const placeholder = placeholderProp ?? m.searchOrType
  const emptyText = emptyTextProp ?? m.noMatches
  const [open, setOpen] = useState(false)
  const [query, setQuery] = useState('')
  const [active, setActive] = useState(0)
  const root = useRef<HTMLDivElement>(null)
  const button = useRef<HTMLButtonElement>(null)
  const search = useRef<HTMLInputElement>(null)
  const list = useRef<HTMLDivElement>(null)
  const listId = useId()

  const current = options.find((option) => option.value === value) ?? displayLabel ?? { value, label: value }
  const filtered = useMemo(() => {
    const needle = query.trim().toLowerCase()
    return needle === '' ? options : options.filter((option) => option.label.toLowerCase().includes(needle))
  }, [options, query])

  const close = useCallback((refocus: boolean) => {
    setOpen(false)
    if (refocus) button.current?.focus()
  }, [])

  useEffect(() => {
    if (!open) return
    const onPointerDown = (event: PointerEvent): void => {
      if (root.current && !root.current.contains(event.target as Node)) setOpen(false)
    }
    document.addEventListener('pointerdown', onPointerDown)
    return () => document.removeEventListener('pointerdown', onPointerDown)
  }, [open])

  // On open: focus the field (or list) and scroll the selected option into view.
  useEffect(() => {
    if (!open) return
    ;(search.current ?? list.current)?.focus({ preventScroll: true })
    list.current?.querySelector('[aria-selected="true"]')?.scrollIntoView({ block: 'center' })
  }, [open])

  useEffect(() => {
    if (!open) return
    list.current?.querySelector(`[data-index="${active}"]`)?.scrollIntoView({ block: 'nearest' })
  }, [active, open])

  const openMenu = (): void => {
    setQuery('')
    const index = options.findIndex((option) => option.value === value)
    setActive(Math.max(0, index))
    setOpen(true)
  }

  const choose = (next: string): void => {
    onChange(next)
    close(true)
  }

  const onMenuKeyDown = (event: KeyboardEvent): void => {
    // Keys of an input method composing in the search field are its own (Enter confirms, Esc cancels).
    if (event.nativeEvent.isComposing) return
    if (event.key === 'Escape') {
      event.preventDefault()
      event.stopPropagation()
      close(true)
    } else if (event.key === 'ArrowDown') {
      event.preventDefault()
      setActive((index) => Math.min(filtered.length - 1, index + 1))
    } else if (event.key === 'ArrowUp') {
      event.preventDefault()
      setActive((index) => Math.max(0, index - 1))
    } else if (event.key === 'Home' && !allowCustom) {
      event.preventDefault()
      setActive(0)
    } else if (event.key === 'End' && !allowCustom) {
      event.preventDefault()
      setActive(filtered.length - 1)
    } else if (event.key === 'Enter') {
      event.preventDefault()
      const typed = query.trim()
      const exact = filtered.find((option) => option.label.toLowerCase() === typed.toLowerCase())
      const picked = exact ?? filtered[active]
      if (picked) choose(picked.value)
      else if (typed !== '' && allowCustom) choose(typed)
    } else if (event.key === 'Tab') {
      setOpen(false)
    }
  }

  const typed = query.trim()
  const canUseTyped = allowCustom && typed !== '' && !options.some((option) => option.label.toLowerCase() === typed.toLowerCase())

  return (
    <div className={styles.selectRoot} ref={root}>
      <button
        ref={button}
        type="button"
        className={styles.select}
        role="combobox"
        aria-label={label}
        aria-haspopup="listbox"
        aria-expanded={open}
        aria-controls={open ? listId : undefined}
        onClick={() => (open ? close(false) : openMenu())}
        onKeyDown={(event) => {
          if (!open && (event.key === 'ArrowDown' || event.key === 'ArrowUp')) {
            event.preventDefault()
            openMenu()
          }
        }}
      >
        <span className={styles.selectValue} style={current.labelStyle}>
          {current.label}
        </span>
        <ChevronDown size={16} strokeWidth={1.75} aria-hidden />
      </button>
      {open && (
        <div className={styles.menu} onKeyDown={onMenuKeyDown}>
          {allowCustom && (
            <input
              ref={search}
              className={styles.menuSearch}
              type="text"
              value={query}
              placeholder={placeholder}
              spellCheck={false}
              autoComplete="off"
              aria-label={placeholder}
              aria-controls={listId}
              aria-activedescendant={filtered[active] ? `${listId}-${active}` : undefined}
              onChange={(event) => {
                setQuery(event.currentTarget.value)
                setActive(0)
              }}
            />
          )}
          <div ref={list} id={listId} role="listbox" aria-label={label} tabIndex={-1} className={styles.menuList}>
            {filtered.map((option, index) => (
              <Fragment key={option.value}>
                {option.group && option.group !== filtered[index - 1]?.group && (
                  <div className={styles.optionGroup} role="presentation">
                    {option.group}
                  </div>
                )}
                <div
                  id={`${listId}-${index}`}
                  role="option"
                  aria-selected={option.value === value}
                  data-index={index}
                  data-active={index === active}
                  className={styles.option}
                  onPointerMove={() => setActive(index)}
                  onClick={() => choose(option.value)}
                >
                  <span className={styles.optionCheck}>{option.value === value && <Check size={16} strokeWidth={1.75} aria-hidden />}</span>
                  <span className={styles.optionLabel} style={option.labelStyle}>
                    {option.label}
                  </span>
                  {option.sample && (
                    <span className={styles.optionSample} style={option.sampleStyle}>
                      {option.sample}
                    </span>
                  )}
                </div>
              </Fragment>
            ))}
            {filtered.length === 0 && !canUseTyped && <div className={styles.menuEmpty}>{emptyText}</div>}
          </div>
          {canUseTyped && (
            <button type="button" className={styles.menuCustom} onClick={() => choose(typed)}>
              {m.useTyped(typed)}
            </button>
          )}
        </div>
      )}
    </div>
  )
}
