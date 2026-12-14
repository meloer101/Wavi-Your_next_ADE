// Form atoms for the settings window — Figma components Select (12:126) and Toggle (12:136); Segment (9:54) is the
// shared ui/Segmented.
import { Fragment, useCallback, useEffect, useId, useMemo, useRef, useState, type CSSProperties, type KeyboardEvent, type ReactNode } from 'react'
import { Check, ChevronsUpDown } from '../ui/icons'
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

/* ---------- layout ---------- */

/** The pane (Figma 139): its name in bold 13 over a 616-wide column of groups. */
export function Page({ title, children, className }: { title: string; children: ReactNode; className?: string }) {
  return (
    <div className={className ? `${styles.page} ${className}` : styles.page}>
      <h1 className={styles.title}>{title}</h1>
      {children}
    </div>
  )
}

/** A group (Figma 139): a small title over one pale box of rows; `after` sits under the box (a hint, an error). */
export function Section({ title, children, after }: { title?: string; children: ReactNode; after?: ReactNode }) {
  return (
    <section className={styles.section} aria-label={title}>
      {title && <h2 className={styles.sectionTitle}>{title}</h2>}
      <div className={styles.box}>{children}</div>
      {after}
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

/** The push button of a row (Figma 139 Push Button, Bordered Neutral): 24 high, the pop-up button's fill. */
export function Button({ children, disabled = false, onClick }: { children: ReactNode; disabled?: boolean; onClick: () => void }) {
  return (
    <button type="button" className={styles.button} disabled={disabled} onClick={onClick}>
      {children}
    </button>
  )
}

/** 外观 (Figma 141A): the live preview over the form. The form comes first for a screen reader; the preview, with
 *  its 预览 heading for that reader only, is drawn above it. */
export function PreviewPage({ title, children, preview, caption }: { title: string; children: ReactNode; preview: ReactNode; caption: string }) {
  const m = useMessages(M)
  return (
    <Page title={title}>
      <div className={styles.form}>{children}</div>
      <div className={styles.previewColumn}>
        <h2 className={styles.previewTitle}>{m.preview}</h2>
        {preview}
        <p className={styles.caption} data-testid="preview-caption">
          {caption}
        </p>
      </div>
    </Page>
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
  displayLabel,
  narrow = false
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
  /** The short button of a number (字号, 行高). */
  narrow?: boolean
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
    <div className={styles.selectRoot} ref={root} data-narrow={narrow}>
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
        <ChevronsUpDown size={11} aria-hidden />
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
          <div
            ref={list}
            id={listId}
            role="listbox"
            aria-label={label}
            aria-activedescendant={filtered[active] ? `${listId}-${active}` : undefined}
            tabIndex={-1}
            className={styles.menuList}
          >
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
                  <span className={styles.optionCheck}>{option.value === value && <Check size={16} aria-hidden />}</span>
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
