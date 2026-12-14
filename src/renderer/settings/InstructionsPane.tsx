// Settings · 指令 (PRD F27, Figma 128A / 128B, drawn as 139E): the user-level instruction file of each installed agent, edited in
// place. No save button: the text is written 500 ms after the last keystroke and when the editor goes away.
import { useEffect, useRef, useState, type KeyboardEvent } from 'react'
import { agentName, type CliAgent } from '@shared/agents'
import { defineMessages } from '@shared/i18n'
import type { InstructionFileRow } from '@shared/instruction-files'
import { AgentIcon } from '../ui/AgentIcon'
import { useMessages } from '../ui/i18n'
import { StatusGlyph } from '../ui/StatusGlyph'
import { Page } from './controls'
import { createAutosave, type Autosave } from './instructions-model'
import styles from './InstructionsPane.module.css'

const M = defineMessages({
  zh: { title: '指令', missing: '未创建', saveFailed: '保存失败', readFailed: '读取失败', nameSeparator: '、' },
  en: { title: 'Instructions', missing: 'Not created', saveFailed: 'Save failed', readFailed: 'Could not read', nameSeparator: ', ' }
})

export function InstructionsPane() {
  const [rows, setRows] = useState<InstructionFileRow[]>([])
  const [selected, setSelected] = useState<string | null>(null)
  const tabs = useRef(new Map<string, HTMLButtonElement>())
  const m = useMessages(M)

  useEffect(() => {
    let live = true
    void window.tr.instructions
      .list()
      .then((next) => live && setRows(next))
      .catch((error: unknown) => console.error('[instructions] list failed', error))
    return () => {
      live = false
    }
  }, [])

  const row = rows.find((candidate) => candidate.path === selected) ?? rows[0]
  const agent = row?.agents[0]
  const setExists = (path: string, exists: boolean): void =>
    setRows((current) => current.map((candidate) => (candidate.path === path ? { ...candidate, exists } : candidate)))

  const onKeyDown = (event: KeyboardEvent): void => {
    const delta = event.key === 'ArrowDown' ? 1 : event.key === 'ArrowUp' ? -1 : 0
    if (delta === 0 || !row) return
    event.preventDefault()
    const next = rows[(rows.indexOf(row) + delta + rows.length) % rows.length]
    if (!next) return
    setSelected(next.path)
    tabs.current.get(next.path)?.focus()
  }

  return (
    <Page title={m.title} className={styles.page}>
      <div className={styles.body}>
        <div className={styles.list} role="tablist" aria-orientation="vertical" aria-label={m.title} onKeyDown={onKeyDown}>
          {rows.map((item) => (
            <button
              key={item.path}
              ref={(node) => {
                if (node) tabs.current.set(item.path, node)
                else tabs.current.delete(item.path)
              }}
              type="button"
              role="tab"
              aria-selected={item === row}
              tabIndex={item === row ? 0 : -1}
              className={styles.row}
              data-agent={item.agents[0]}
              onClick={() => setSelected(item.path)}
            >
              <span className={styles.marks}>
                {item.agents.map((id) => (
                  <AgentIcon key={id} kind={id} size={16} />
                ))}
              </span>
              <span className={styles.name}>{item.agents.map(agentName).join(m.nameSeparator)}</span>
              {!item.exists && <span className={styles.missing}>{m.missing}</span>}
            </button>
          ))}
        </div>
        {row && agent && (
          // A new editor per file: its pending write and its undo history never reach another file.
          <Editor key={row.path} agent={agent} listedPath={row.path} onExists={(exists) => setExists(row.path, exists)} />
        )}
      </div>
    </Page>
  )
}

function Editor({ agent, listedPath, onExists }: { agent: CliAgent; listedPath: string; onExists(exists: boolean): void }) {
  /** The file read, which may be another than the list named (a Codex override created since). */
  const [path, setPath] = useState(listedPath)
  /** Null until the file is read, and for good when it cannot be: then nothing is typed over it. */
  const [text, setText] = useState<string | null>(null)
  const [error, setError] = useState<'saveFailed' | 'readFailed' | null>(null)
  const autosave = useRef<Autosave | null>(null)
  const reportExists = useRef(onExists)
  useEffect(() => {
    reportExists.current = onExists
  })
  const m = useMessages(M)

  useEffect(() => {
    let live = true
    const saving = createAutosave({
      agent,
      write: async (next) => {
        const result = await window.tr.instructions.write(agent, next)
        if (result.ok) reportExists.current(result.exists)
        return result.ok
      },
      onResult: (failed) => setError(failed ? 'saveFailed' : null)
    })
    autosave.current = saving
    const unsubscribe = window.tr.instructions.onChanged((change) => {
      if (change.agent !== agent) return
      reportExists.current(change.exists)
      if (saving.pending()) return
      setText(change.text)
      setError(null)
    })
    // Watched before the read, so no change falls between them.
    window.tr.instructions.watch(agent)
    void window.tr.instructions
      .read(agent)
      .then((content) => {
        if (!live) return
        setPath(content.path)
        reportExists.current(content.exists)
        // Read after any write sent on leaving has answered, so a refused text is here by now.
        const kept = saving.restore()
        setText(kept ?? content.text)
        if (kept !== null) setError('saveFailed')
      })
      .catch(() => {
        if (live) setError('readFailed')
      })
    // Closing the window or quitting unmounts nothing.
    window.addEventListener('beforeunload', saving.flush)
    return () => {
      live = false
      window.removeEventListener('beforeunload', saving.flush)
      saving.leave()
      unsubscribe()
      window.tr.instructions.unwatch()
    }
  }, [agent])

  return (
    <div className={styles.editor}>
      <div className={styles.pathRow}>
        <span className={styles.path}>{path}</span>
        {error && (
          <span className={styles.error} role="alert">
            <span className={styles.errorGlyph} aria-hidden>
              <StatusGlyph status="error" />
            </span>
            {m[error]}
          </span>
        )}
      </div>
      <textarea
        className={styles.text}
        aria-label={path}
        value={text ?? ''}
        readOnly={text === null}
        spellCheck={false}
        onChange={(event) => {
          setText(event.currentTarget.value)
          autosave.current?.edit(event.currentTarget.value)
        }}
      />
    </div>
  )
}
