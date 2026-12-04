// 「贴一张」 (N · PRD F9 v1.275, Figma 127A / 127A′ / 127C): the GUI session's composer, a 460-wide box at the middle of
// the view, or where the user right-clicked — the same editor (gui/ComposerEditor.tsx), attachments and styles. The
// first paragraph is the title (drawn Medium), the rest the body. Enter pastes it, ⇧Enter starts a new line, Esc drops
// it. Below: + (attachments), the project (only with more than one), the card's leader with its model and effort
// (./LeaderPickers.tsx) and send. A sub-card added by hand (加子任务) has only + and send: its parent's leader decides
// who does it. Files picked, pasted or dropped are the card's; main copies them when it is pasted.
import { useCallback, useEffect, useRef, useState, type CSSProperties, type KeyboardEvent as ReactKeyboardEvent } from 'react'
import type { Editor } from '@tiptap/react'
import { defineMessages } from '@shared/i18n'
import { TASK_LIMITS } from '@shared/task-board'
import type { Project, ProjectId } from '@shared/types'
import chat from '../gui/Chat.module.css'
import { Attachment } from '../gui/Composer'
import { ComposerEditor, insertNewline, type CaretContext } from '../gui/ComposerEditor'
import { ImageGalleryProvider } from '../gui/ImagePreview'
import { composerKey, draftGalleryOf, draftImageKey } from '../gui/model'
import { SheetMenu } from '../new-session/SheetMenu'
import { attachFileInput } from '../terminal/file-input'
import { useMessages } from '../ui/i18n'
import { ArrowUp, Check, File, Plus } from '../ui/icons'
import { LeaderPickers, MenuHost, Picker, useLeaderPickers, type LeaderSelection } from './LeaderPickers'
import { splitCard } from './model'
import styles from './Compose.module.css'

const M = defineMessages({
  zh: { placeholder: '任务标题', project: '项目', paste: '贴上', attachments: '附件', addAttachment: '添加附件' },
  en: { placeholder: 'Task title', project: 'Project', paste: 'Paste', attachments: 'Attachments', addAttachment: 'Add attachment' }
})

export interface ComposeResult {
  projectId: ProjectId
  title: string
  body: string
  /** Files for main to copy onto the card. */
  attachments: readonly string[]
  /** `agent` null: 暂不派发, and always for a sub-card. */
  leader: LeaderSelection
}

interface Props {
  projects: readonly Pick<Project, 'id' | 'name'>[]
  initialProject: ProjectId
  /** A sub-card of this card: no project and no leader to pick. */
  child?: boolean
  /** Its top-left corner in the board, px; centred without it. */
  at?: { x: number; y: number }
  /** Resolves true when the card was made; false keeps the box (main refused it). */
  onSubmit(result: ComposeResult): Promise<boolean>
  onCancel(): void
  /** The card was pasted: the box shrinks away (200 ms) before it is removed. */
  leaving?: boolean
}

const ICON = { size: 16, 'aria-hidden': true } as const
/** The box's pictures are a preview group of their own. */
const GALLERY = 'task-compose'

export function Compose({ projects, initialProject, child = false, at, onSubmit, onCancel, leaving = false }: Props) {
  const m = useMessages(M)
  const [text, setText] = useState('')
  const [attachments, setAttachments] = useState<readonly string[]>([])
  const [projectId, setProjectId] = useState(initialProject)
  const [busy, setBusy] = useState(false)
  const [projectMenu, setProjectMenu] = useState<HTMLElement | null>(null)
  const leader = useLeaderPickers(true)
  const editor = useRef<Editor | null>(null)
  const box = useRef<HTMLDivElement>(null)
  // At once: the editor's own `focus` command waits a frame, and could take the keyboard back from the board after the
  // card was already pasted.
  const focusInput = useCallback((): void => editor.current?.view.focus(), [])

  const add = useCallback(
    (paths: readonly string[]): void => {
      if (paths.length === 0) return
      setAttachments((now) => [...new Set([...now, ...paths])].slice(0, TASK_LIMITS.attachments))
      focusInput()
    },
    [focusInput]
  )
  // Files pasted or dropped on the box, as in a session (PRD F19).
  useEffect(() => (box.current ? attachFileInput(box.current, add) : undefined), [add])

  // Refused: the keyboard goes back to the text, once it can be written in again.
  const refused = useRef(false)
  useEffect(() => {
    if (busy || !refused.current) return
    refused.current = false
    focusInput()
  }, [busy, focusInput])

  const card = splitCard(text)
  const ready = card !== null && card.body.length <= TASK_LIMITS.body

  const submit = async (): Promise<void> => {
    if (!card || !ready || busy || leaving) return
    // The text goes read-only, which drops the keyboard: the box holds it, so Esc and typed keys stay here.
    box.current?.focus({ preventScroll: true })
    setBusy(true)
    const selection = child ? { agent: null, options: {} } : await leader.resolve()
    const made = await onSubmit({ projectId, ...card, attachments, leader: selection })
    // Pasted: the box is on its way out and stays shut (no second card from a key repeat or a double click).
    if (!made) {
      refused.current = true
      setBusy(false)
    }
  }

  const onEditorKey = (event: KeyboardEvent, caret: CaretContext): boolean => {
    const { key, shiftKey, metaKey, ctrlKey, altKey, keyCode, isComposing } = event
    // The composer's ⏎ rules; Esc (which there stops a turn) drops the box, in the handler below.
    const action = composerKey({ key, shiftKey, metaKey, ctrlKey, altKey, keyCode, isComposing }, { menuOpen: false, busy: false, inCode: caret.inCode })
    if (action === 'send') {
      void submit()
      return true
    }
    // ⏎ in a code block is the editor's (three in a row leave it).
    if (action !== 'newline' || !editor.current || (caret.inCode && !shiftKey)) return false
    insertNewline(editor.current, caret)
    return true
  }

  const onKeyDown = (event: ReactKeyboardEvent): void => {
    if (event.nativeEvent.isComposing) return
    // Typed keys are the box's: the board's own (N, ⇧1, ⌥D …) skip events from it, and Esc stops here.
    event.stopPropagation()
    if (event.key === 'Escape') {
      event.preventDefault()
      onCancel()
    }
  }

  const projectName = projects.find((p) => p.id === projectId)?.name ?? ''
  const place: CSSProperties | undefined = at ? { left: at.x, top: at.y } : undefined

  return (
    <div ref={box} className={styles.compose} style={place} data-placed={at !== undefined} data-testid="task-compose" data-no-pan="" data-own-keys="" data-leaving={leaving} tabIndex={-1} onKeyDown={onKeyDown}>
      <div className={`${chat.composer} ${styles.box}`}>
        {attachments.length > 0 && (
          // The preview is portalled to <body>.
          <MenuHost>
            <ImageGalleryProvider images={draftGalleryOf(GALLERY, attachments)}>
              <ul className={`${chat.attachments} ${styles.attachments}`} aria-label={m.attachments}>
                {attachments.map((path) => (
                  <Attachment key={path} path={path} galleryKey={draftImageKey(GALLERY, path)} mark={<File size={14} aria-hidden />} remove={() => setAttachments((now) => now.filter((p) => p !== path))} />
                ))}
              </ul>
            </ImageGalleryProvider>
          </MenuHost>
        )}
        <div className={`${chat.composerText} ${styles.text}`} data-testid="task-compose-input">
          <ComposerEditor draft={text} onChange={setText} onKeyDown={onEditorKey} editorRef={editor} label={m.placeholder} autoFocus editable={!busy && !leaving} />
        </div>
        <div className={`${chat.controls} ${styles.controls}`}>
          <button
            type="button"
            className={chat.barIcon}
            aria-label={m.addAttachment}
            title={m.addAttachment}
            data-testid="task-compose-attach"
            // The text keeps the keyboard and the caret.
            onMouseDown={(e) => e.preventDefault()}
            onClick={() => void window.tr.ui.pickFiles().then(add)}
          >
            <Plus {...ICON} />
          </button>
          {!child && projects.length > 1 && (
            <Picker label={m.project} popup="listbox" open={projectMenu !== null} testId="task-compose-project" onClick={(el) => setProjectMenu(projectMenu ? null : el)}>
              <span className={styles.project}>{projectName}</span>
            </Picker>
          )}
          {!child && <LeaderPickers state={leader} onClosed={focusInput} />}
          <button
            type="button"
            className={`${chat.round} ${styles.send}`}
            aria-label={m.paste}
            title={`${m.paste} ↵`}
            disabled={busy || leaving || !ready}
            data-testid="task-compose-submit"
            onClick={() => void submit()}
          >
            <ArrowUp {...ICON} />
          </button>
        </div>
      </div>
      <MenuHost>
        {projectMenu && (
          <SheetMenu
            fit
            anchor={projectMenu}
            label={m.project}
            sections={() => [{ items: projects.map((p) => ({ value: p.id, label: p.name, icon: p.id === projectId ? <Check {...ICON} /> : null })) }]}
            selected={projectId}
            onPick={(value) => {
              setProjectId(value)
              setProjectMenu(null)
              focusInput()
            }}
            onClose={(refocus) => {
              setProjectMenu(null)
              if (refocus) focusInput()
            }}
          />
        )}
      </MenuHost>
    </div>
  )
}
