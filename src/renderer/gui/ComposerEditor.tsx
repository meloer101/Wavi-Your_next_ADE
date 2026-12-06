// The composer's text (PRD F23, Figma 50C–E): a Tiptap (ProseMirror) editor with bold, italic, strike, inline code,
// bullet and ordered lists, quotes and code blocks. A list, quote or code block starts from `- ` / `1. ` / `> ` / ```
// at a line's start; marks come from the toolbar over a selection (formats are always on, Figma 65) or ⌘I / ⌘⇧S / ⌘E (⌘B and ⌘⇧B are
// the app's). `**x**` typed inline stays text. The draft in the store is the text the agent gets (rich-text.ts); text
// set from outside (a picked command, inserted text, a restored draft) comes in as plain lines. Paste is plain text,
// spaces kept; pasted or dropped files are the chat's (attachFileInput). Keys go to the Composer first.
import { useEffect, useLayoutEffect, useReducer, useRef, useState, type RefObject } from 'react'
import { EditorContent, useEditor, useEditorState, type Editor } from '@tiptap/react'
import StarterKit from '@tiptap/starter-kit'
import { Placeholder } from '@tiptap/extensions'
import { Fragment, Slice } from '@tiptap/pm/model'
import { Selection } from '@tiptap/pm/state'
import { Bold, Code, Italic, List, ListOrdered, SquareCode, Strikethrough, TextQuote } from '../ui/icons'
import { defineMessages } from '@shared/i18n'
import { PATHS_DRAG_TYPE } from '../terminal/attachments'
import { docText, textDoc } from './rich-text'
import { useMessages } from '../ui/i18n'
import styles from './Chat.module.css'

const M = defineMessages({
  zh: {
    reply: '回复',
    selectionFormat: '选中文字的格式',
    formats: {
      bold: '粗体',
      italic: '斜体 ⌘I',
      strike: '删除线 ⌘⇧S',
      code: '行内代码 ⌘E',
      bulletList: '无序列表',
      orderedList: '有序列表',
      blockquote: '引用',
      codeBlock: '代码块'
    }
  },
  en: {
    reply: 'Reply',
    selectionFormat: 'Format selected text',
    formats: {
      bold: 'Bold',
      italic: 'Italic ⌘I',
      strike: 'Strikethrough ⌘⇧S',
      code: 'Inline code ⌘E',
      bulletList: 'Bulleted list',
      orderedList: 'Numbered list',
      blockquote: 'Quote',
      codeBlock: 'Code block'
    }
  }
})

const ICON = { size: 16, 'aria-hidden': true } as const

/** Where the caret is, for the Composer's keys: ⏎ is a newline in a code block, ⇧⏎ a new item in a list. */
export interface CaretContext {
  inCode: boolean
  inList: boolean
  inQuote: boolean
}

interface Props {
  draft: string
  onChange(text: string): void
  /** The Composer's keys: true when it took the key (the editor does nothing more with it). */
  onKeyDown(event: KeyboardEvent, caret: CaretContext): boolean
  editorRef: RefObject<Editor | null>
  /** The text box's name and placeholder (default 回复). */
  label?: string
  /** Takes the keyboard, the caret at the end, as soon as it is there (an inline edit). */
  autoFocus?: boolean
  /** False: the text cannot be changed (default true). */
  editable?: boolean
}

const caretOf = (editor: Editor): CaretContext => ({ inCode: editor.isActive('codeBlock'), inList: editor.isActive('listItem'), inQuote: editor.isActive('blockquote') })

/** ⇧⏎: a new item in a list (an empty one leaves the list), a newline in a code block, else a new line. */
export function insertNewline(editor: Editor, caret: CaretContext): void {
  if (caret.inCode) editor.view.dispatch(editor.state.tr.insertText('\n'))
  else if (caret.inList) void (editor.commands.splitListItem('listItem') || editor.commands.liftListItem('listItem'))
  else if (caret.inQuote && editor.state.selection.$from.parent.content.size === 0) editor.commands.lift('blockquote')
  // A new line starts plain: inline code or bold at the end of the line above does not carry on.
  else editor.commands.splitBlock({ keepMarks: false })
}

export function ComposerEditor({ draft, onChange, onKeyDown, editorRef, label: labelProp, autoFocus = false, editable = true }: Props) {
  const m = useMessages(M)
  const label = labelProp ?? m.reply
  // The text the editor last reported: a draft equal to it came from the editor itself.
  const reported = useRef(draft)
  // The editor's callbacks are set once; they reach the latest props through this.
  const handlers = useRef({ onChange, onKeyDown })
  useLayoutEffect(() => {
    handlers.current = { onChange, onKeyDown }
  })
  const plainPaste = useRef(false)

  const editor = useEditor({
    extensions: [
      StarterKit.configure({ heading: false, horizontalRule: false, underline: false, link: false, dropcursor: false, trailingNode: false }),
      Placeholder.configure({ placeholder: label })
    ],
    content: textDoc(draft),
    autofocus: autoFocus ? 'end' : false,
    // Only the line-start shortcuts (lists, quote, code block); `**x**` and the like stay as typed. No paste rules.
    enableInputRules: ['bulletList', 'orderedList', 'blockquote', 'codeBlock'],
    enablePasteRules: false,
    shouldRerenderOnTransaction: false,
    editorProps: {
      attributes: { class: styles.input ?? '', role: 'textbox', 'aria-label': label, 'aria-multiline': 'true', 'data-gui-input': '', spellcheck: 'false' },
      handleKeyDown: (_view, event) => {
        const current = editorRef.current
        return current ? handlers.current.onKeyDown(event, caretOf(current)) : false
      },
      // Pasted text goes in as plain lines with its spaces (code from an editor keeps its indentation); HTML is not
      // parsed. Files and pictures never get here: the chat takes them first (attachFileInput).
      handlePaste: (view, event) => {
        if (plainPaste.current) return false
        const text = event.clipboardData?.getData('text/plain') ?? ''
        if (!text || !event.clipboardData?.getData('text/html')) return false
        plainPaste.current = true
        try {
          view.pasteText(text, event)
        } finally {
          plainPaste.current = false
        }
        return true
      },
      clipboardTextParser: (text, _context, _plain, view) => {
        const lines = text.replace(/\r\n?/g, '\n').split('\n')
        const { schema } = view.state
        const paragraphs = lines.map((line) => schema.nodes.paragraph!.create(null, line ? schema.text(line) : null))
        return Slice.maxOpen(Fragment.from(paragraphs))
      },
      // Files dropped on the text are the chat's attachments, not text.
      handleDrop: (_view, event) => !!event.dataTransfer && (event.dataTransfer.types.includes('Files') || event.dataTransfer.types.includes(PATHS_DRAG_TYPE))
    },
    onUpdate: ({ editor }) => {
      const text = docText(editor.getJSON())
      reported.current = text
      handlers.current.onChange(text)
    }
  })

  useEffect(() => {
    editorRef.current = editor
    return () => {
      editorRef.current = null
    }
  }, [editor, editorRef])

  useLayoutEffect(() => {
    // No update event: the text did not change.
    if (editor.isEditable !== editable) editor.setEditable(editable, false)
  }, [editable, editor])

  // A draft set from outside: text added after what is there goes in at the end (the formatting stays); anything else
  // replaces the text.
  useLayoutEffect(() => {
    if (draft === reported.current) return
    const before = reported.current
    reported.current = draft
    if (before !== '' && draft.startsWith(before)) {
      appendLines(editor, draft.slice(before.length))
      return
    }
    editor.commands.setContent(textDoc(draft), { emitUpdate: false })
  }, [draft, editor])

  return (
    <>
      <div className={styles.inputScroll}>
        <EditorContent editor={editor} />
      </div>
      <SelectionToolbar editor={editor} />
    </>
  )
}

/** Text at the end of the document, its lines as new paragraphs after the last one's end. */
function appendLines(editor: Editor, text: string): void {
  const [first = '', ...rest] = text.split('\n')
  const { tr } = editor.state
  let at = Selection.atEnd(tr.doc).from
  tr.insertText(first, at)
  at += first.length
  for (const line of rest) {
    tr.split(at)
    at = Selection.atEnd(tr.doc).from
    tr.insertText(line, at)
    at += line.length
  }
  editor.view.dispatch(tr)
}

type Format = 'bold' | 'italic' | 'strike' | 'code' | 'bulletList' | 'orderedList' | 'blockquote' | 'codeBlock'

const BUTTONS: readonly { format: Format; icon: typeof Bold; run(editor: Editor): boolean; can(editor: Editor): boolean }[] = [
  { format: 'bold', icon: Bold, run: (e) => e.chain().focus().toggleBold().run(), can: (e) => e.can().toggleBold() },
  { format: 'italic', icon: Italic, run: (e) => e.chain().focus().toggleItalic().run(), can: (e) => e.can().toggleItalic() },
  { format: 'strike', icon: Strikethrough, run: (e) => e.chain().focus().toggleStrike().run(), can: (e) => e.can().toggleStrike() },
  { format: 'code', icon: Code, run: (e) => e.chain().focus().toggleCode().run(), can: (e) => e.can().toggleCode() },
  { format: 'bulletList', icon: List, run: (e) => e.chain().focus().toggleBulletList().run(), can: (e) => e.can().toggleBulletList() },
  { format: 'orderedList', icon: ListOrdered, run: (e) => e.chain().focus().toggleOrderedList().run(), can: (e) => e.can().toggleOrderedList() },
  { format: 'blockquote', icon: TextQuote, run: (e) => e.chain().focus().toggleBlockquote().run(), can: (e) => e.can().toggleBlockquote() },
  { format: 'codeBlock', icon: SquareCode, run: (e) => e.chain().focus().toggleCodeBlock().run(), can: (e) => e.can().toggleCodeBlock() }
]

/** 50D / 50E: the eight format buttons, the one under the caret highlighted; marks | blocks. */
function FormatButtons({ editor, className, label }: { editor: Editor; className: string | undefined; label: string }) {
  const m = useMessages(M)
  // Drawn again after every transaction (the caret moved, a format changed).
  const [, redraw] = useReducer((n: number) => n + 1, 0)
  useEffect(() => {
    editor.on('transaction', redraw)
    return () => {
      editor.off('transaction', redraw)
    }
  }, [editor])
  const state = Object.fromEntries(BUTTONS.map((b) => [b.format, { active: editor.isActive(b.format), can: b.can(editor) }])) as Record<Format, { active: boolean; can: boolean }>
  return (
    <div className={className} role="toolbar" aria-label={label} data-testid="gui-format-bar">
      {BUTTONS.map(({ format, icon: Icon, run }) => (
        <span key={format} className={styles.formatGroup}>
          {format === 'bulletList' && <span className={styles.formatDivider} aria-hidden />}
          <button
            type="button"
            className={styles.formatButton}
            aria-label={m.formats[format]}
            title={m.formats[format]}
            aria-pressed={state[format].active}
            disabled={!state[format].can}
            // The text keeps its selection and the keyboard.
            onMouseDown={(e) => e.preventDefault()}
            onClick={() => run(editor)}
          >
            <Icon {...ICON} />
          </button>
        </span>
      ))}
    </div>
  )
}

/** 50E: over a selection, the same buttons, while the toolbar is closed. */
function SelectionToolbar({ editor }: { editor: Editor }) {
  const m = useMessages(M)
  const selection = useEditorState({
    editor,
    selector: ({ editor }) => {
      const { from, to, empty } = editor.state.selection
      return { from, to, show: !empty && editor.isFocused && !editor.isActive('codeBlock') }
    }
  })
  const ref = useRef<HTMLDivElement>(null)
  const [place, setPlace] = useState<{ left: number; top: number } | null>(null)

  useLayoutEffect(() => {
    const bar = ref.current
    const host = bar?.offsetParent
    if (!selection.show || !bar || !host) {
      setPlace(null)
      return
    }
    const start = editor.view.coordsAtPos(selection.from)
    const end = editor.view.coordsAtPos(selection.to)
    const frame = host.getBoundingClientRect()
    const middle = (Math.min(start.left, end.left) + Math.max(start.right, end.right)) / 2
    const left = Math.min(Math.max(0, middle - frame.left - bar.offsetWidth / 2), frame.width - bar.offsetWidth)
    setPlace({ left: Math.round(left), top: Math.round(Math.min(start.top, end.top) - frame.top - bar.offsetHeight - 6) })
  }, [selection, editor])

  if (!selection.show) return null
  return (
    <div ref={ref} className={styles.selectionBar} style={place ? { left: place.left, top: place.top } : { visibility: 'hidden' }}>
      <FormatButtons editor={editor} className={styles.selectionButtons} label={m.selectionFormat} />
    </div>
  )
}
