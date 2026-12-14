// What a GUI session's agent waits on (PRD F23, Figma 138C / 138D): a card above the composer (ChatPane), in its
// glass, magenta only on the status glyph. Permission: 拒绝 (⎋) · 总是允许 · 允许 (↵), a change to a file drawn between
// the title and the buttons (Figma 59I). Question: the question as the title, numbered options with their descriptions,
// the 其他… field, 跳过 (⎋) · 下一题 / 提交 (↵). Plan: 继续规划 · 批准，编辑时问我 · 批准并自动接受编辑 (↵). Each card
// answers keys through `bindKeys` (the chat routes them, see ChatPane).
import { useEffect, useRef, useState, type ReactNode } from 'react'
import type { GuiAnswer, GuiPrompt } from '@shared/gui-chat'
import { defineMessages } from '@shared/i18n'
import type { SessionId } from '@shared/types'
import { Check } from '../ui/icons'
import { StatusGlyph } from '../ui/StatusGlyph'
import { ChatMarkdown } from './ChatMarkdown'
import { DiffBlock } from './DiffBlock'
import { permissionBody, permissionButtons, permissionPrimary, permissionTitle, pickChoice, planParts, questionAnswers, stepIndex, type CardKey, type QuestionChoice } from './model'
import { useMessages } from '../ui/i18n'
import styles from './Chat.module.css'

const M = defineMessages({
  zh: {
    confirm: '等你确认',
    deny: '拒绝',
    alwaysAllow: '总是允许',
    allow: '允许',
    answer: '等你回答',
    otherOption: '其他…',
    other: '其他',
    skip: '跳过',
    next: '下一题',
    submit: '提交',
    confirmPlan: '等你确认计划',
    keepPlanning: '继续规划',
    approveAsk: '批准，编辑时问我',
    approveAuto: '批准并自动接受编辑'
  },
  en: {
    confirm: 'Confirm',
    deny: 'Deny',
    alwaysAllow: 'Always allow',
    allow: 'Allow',
    answer: 'Answer',
    otherOption: 'Other…',
    other: 'Other',
    skip: 'Skip',
    next: 'Next',
    submit: 'Submit',
    confirmPlan: 'Confirm plan',
    keepPlanning: 'Keep planning',
    approveAsk: 'Approve, ask before edits',
    approveAuto: 'Approve and auto-accept edits'
  }
})

/** A card's key handler; true when the key did something. */
export type CardKeys = (key: NonNullable<CardKey>) => boolean

interface CardProps<P> {
  sessionId: SessionId
  prompt: P
  agentLabel: string
  answer(answer: GuiAnswer): void
  /** An answer is on its way: the buttons wait. */
  pending: boolean
  bindKeys(keys: CardKeys | null): void
}

export function PromptCard(props: Omit<CardProps<GuiPrompt>, 'prompt'> & { prompt: GuiPrompt }) {
  const { prompt } = props
  switch (prompt.kind) {
    case 'permission':
      return <PermissionCard {...props} prompt={prompt} />
    case 'question':
      return <QuestionCard {...props} prompt={prompt} />
    case 'plan':
      return <PlanCard {...props} prompt={prompt} />
  }
}

function Card({ label, title, aside, children, testId }: { label: string; title: ReactNode; aside?: ReactNode; children: ReactNode; testId: string }) {
  return (
    <section className={styles.card} aria-label={label} data-testid={testId} data-gui-card>
      <header className={styles.cardHeader}>
        <StatusGlyph status="needs_you" />
        <h3 className={styles.cardTitle}>{title}</h3>
        {aside}
      </header>
      {children}
    </section>
  )
}

function Button({ label, primary = false, disabled, onClick, title }: { label: string; primary?: boolean; disabled?: boolean; onClick(): void; title?: string }) {
  return (
    <button type="button" className={styles.button} data-primary={primary} disabled={disabled} onClick={onClick} title={title}>
      {label}
    </button>
  )
}

function PermissionCard({ prompt, agentLabel, answer, pending, bindKeys }: CardProps<Extract<GuiPrompt, { kind: 'permission' }>>) {
  const m = useMessages(M)
  const buttons = permissionButtons(prompt.options)
  const body = permissionBody(prompt)
  const primary = permissionPrimary(buttons)
  const choose = (optionId: string | undefined): boolean => {
    if (!optionId || pending) return false
    answer({ kind: 'permission', id: prompt.id, optionId })
    return true
  }
  // Rebound after every render, so the keys see this render's state.
  useEffect(() => {
    bindKeys((key) => (key.type === 'primary' ? choose(primary?.id) : key.type === 'dismiss' ? choose(buttons.reject?.id) : false))
    return () => bindKeys(null)
  })
  return (
    <Card label={m.confirm} title={permissionTitle(agentLabel, prompt.tool)} testId="gui-permission">
      {body.detail && <pre className={styles.cardDetail}>{body.detail}</pre>}
      {/* Figma 59I: a change shows each file, its path on the block's header; several scroll together. */}
      {body.files.length > 0 && (
        <div className={styles.cardDiffs} data-several={body.files.length > 1}>
          {body.files.map((file, i) => (
            <DiffBlock key={i} diff={file} className={styles.cardDiff} />
          ))}
        </div>
      )}
      <div className={styles.cardActions}>
        {buttons.reject && <Button label={m.deny} disabled={pending} onClick={() => choose(buttons.reject?.id)} />}
        {buttons.always && buttons.always !== primary && <Button label={m.alwaysAllow} title={buttons.always.label} disabled={pending} onClick={() => choose(buttons.always?.id)} />}
        {primary && <Button label={primary === buttons.always ? m.alwaysAllow : m.allow} primary disabled={pending} onClick={() => choose(primary.id)} />}
      </div>
    </Card>
  )
}

function QuestionCard({ prompt, answer, pending, bindKeys }: CardProps<Extract<GuiPrompt, { kind: 'question' }>>) {
  const m = useMessages(M)
  const [step, setStep] = useState(0)
  const [choices, setChoices] = useState<(QuestionChoice | undefined)[]>([])
  const [focused, setFocused] = useState(0)
  // What was typed into 其他…, per question: it stays while another option is picked.
  const [typed, setTyped] = useState<string[]>([])
  const otherRef = useRef<HTMLInputElement>(null)
  const optionsRef = useRef<HTMLDivElement>(null)
  // The next question reuses the option buttons: a focus left on one goes to the first, where the highlight is.
  useEffect(() => {
    const list = optionsRef.current
    if (list?.contains(list.ownerDocument.activeElement)) list.querySelector('button')?.focus()
  }, [step])
  const question = prompt.questions[step]
  const choice = choices[step]
  const count = (question?.options.length ?? 0) + 1

  const choose = (index: number): void => {
    if (!question) return
    const picking = pickChoice(question, choice, index)
    const next: QuestionChoice = picking.kind === 'other' ? { kind: 'other', text: typed[step] ?? '' } : picking
    setChoices((all) => Object.assign([...all], { [step]: next }))
    setFocused(index)
    if (next.kind === 'other') requestAnimationFrame(() => otherRef.current?.focus())
  }
  const submit = (all = choices): boolean => {
    if (pending) return false
    if (step < prompt.questions.length - 1) {
      if (!question || !all[step]) return false
      setStep(step + 1)
      setFocused(0)
      return true
    }
    const answers = questionAnswers(prompt.questions, all)
    if (!answers) return false
    answer({ kind: 'question', id: prompt.id, answers })
    return true
  }
  const skip = (): boolean => {
    if (pending) return false
    answer({ kind: 'question', id: prompt.id, answers: {} })
    return true
  }
  /** ↵ / 提交: with nothing picked yet, the highlighted option is the answer (Figma 49″F: option 1 highlighted). */
  const primary = (): boolean => {
    if (pending || !question) return false
    if (choice !== undefined || question.multiSelect || focused >= count) return submit()
    return answerWith(focused)
  }
  /** Option `index` as this question's answer, and on to the next one. */
  const answerWith = (index: number): boolean => {
    if (pending || !question) return false
    const next = pickChoice(question, undefined, index)
    if (next.kind === 'other') {
      choose(index)
      return true
    }
    const all = Object.assign([...choices], { [step]: next })
    setChoices(all)
    if (step < prompt.questions.length - 1) {
      setStep(step + 1)
      setFocused(0)
      return true
    }
    const answers = questionAnswers(prompt.questions, all)
    if (!answers) return false
    answer({ kind: 'question', id: prompt.id, answers })
    return true
  }
  const onKey: CardKeys = (key) => {
    switch (key.type) {
      case 'primary':
        return primary()
      case 'dismiss':
        return skip()
      case 'pick':
        if (key.index >= count) return false
        choose(key.index)
        return true
      case 'move':
        setFocused((at) => stepIndex(at, key.delta, count))
        // One answer: the highlight is what ↵ takes, so moving drops the pick.
        if (question && !question.multiSelect && choice) setChoices((all) => Object.assign([...all], { [step]: undefined }))
        return true
    }
  }
  useEffect(() => {
    bindKeys(onKey)
    return () => bindKeys(null)
  })
  if (!question) return null

  const picked = (index: number): boolean => (index === question.options.length ? choice?.kind === 'other' : choice?.kind === 'option' && choice.indexes.includes(index))
  const total = prompt.questions.length
  const last = question.options.length
  const role = question.multiSelect ? 'checkbox' : 'radio'
  return (
    <Card
      label={m.answer}
      title={question.question}
      testId="gui-question"
      aside={
        total > 1 && (
          <span className={styles.questionCount}>
            {step + 1}/{total}
          </span>
        )
      }
    >
      <div ref={optionsRef} className={styles.options} role={question.multiSelect ? 'group' : 'radiogroup'} aria-label={question.header ?? question.question}>
        {question.options.map((option, index) => (
          <button key={index} type="button" role={role} aria-checked={picked(index)} className={styles.option} data-focused={focused === index} onFocus={() => setFocused(index)}
            onClick={() => choose(index)}
            onKeyDown={(e) => {
              // One answer: ⏎ takes the highlighted option, not an earlier pick the focus has since left.
              if (e.key !== 'Enter' || e.repeat || e.shiftKey || e.metaKey || e.ctrlKey || e.altKey) return
              if (question.multiSelect || focused >= question.options.length) return
              e.preventDefault()
              answerWith(focused)
            }}
          >
            <span className={styles.optionNumber} aria-hidden>
              {index + 1}
            </span>
            <span className={styles.optionText}>
              <span>{option.label}</span>
              {option.description && <span className={styles.optionDescription}>{option.description}</span>}
            </span>
            {question.multiSelect && picked(index) && <Check size={16} aria-hidden />}
          </button>
        ))}
      </div>
      {/* 其他 is always there; typing in it picks it (a click alone changes nothing). */}
      <input
        ref={otherRef}
        className={styles.otherInput}
        data-focused={focused === last || choice?.kind === 'other'}
        aria-label={m.other}
        placeholder={m.otherOption}
        value={typed[step] ?? ''}
        onFocus={() => setFocused(last)}
        onChange={(e) => {
          const text = e.currentTarget.value
          setTyped((all) => Object.assign([...all], { [step]: text }))
          setChoices((all) => Object.assign([...all], { [step]: text ? { kind: 'other', text } : undefined }))
          setFocused(last)
        }}
        onKeyDown={(e) => {
          if (e.nativeEvent.isComposing || e.keyCode === 229) return
          if (e.key === 'Enter') {
            e.preventDefault()
            e.stopPropagation()
            // ⏎ here means what is written here, not an option picked since.
            const text = typed[step]
            const all = text?.trim() ? Object.assign([...choices], { [step]: { kind: 'other' as const, text } }) : choices
            setChoices(all)
            submit(all)
          } else if (e.key === 'Escape') {
            e.preventDefault()
            e.stopPropagation()
            // The pane ignores keys typed in an input, so a second ⎋ skips here.
            if (typed[step]) {
              setTyped((all) => Object.assign([...all], { [step]: '' }))
              setChoices((all) => Object.assign([...all], { [step]: undefined }))
            } else skip()
          }
        }}
      />
      <div className={styles.cardActions}>
        <Button label={m.skip} disabled={pending} onClick={skip} />
        <Button label={step < total - 1 ? m.next : m.submit} primary disabled={pending} onClick={primary} />
      </div>
    </Card>
  )
}

function PlanCard({ sessionId, prompt, answer, pending, bindKeys }: CardProps<Extract<GuiPrompt, { kind: 'plan' }>>) {
  const m = useMessages(M)
  const { title, body } = planParts(prompt.plan)
  const decide = (decision: 'keep-planning' | 'approve-ask' | 'approve-auto'): boolean => {
    if (pending) return false
    answer({ kind: 'plan', id: prompt.id, decision })
    return true
  }
  useEffect(() => {
    bindKeys((key) => (key.type === 'primary' ? decide('approve-auto') : false))
    return () => bindKeys(null)
  })
  return (
    <Card label={m.confirmPlan} title={title} testId="gui-plan">
      {body && <ChatMarkdown sessionId={sessionId} text={body} className={styles.planBody} />}
      <div className={`${styles.cardActions} ${styles.planActions}`}>
        <Button label={m.keepPlanning} disabled={pending} onClick={() => decide('keep-planning')} />
        <Button label={m.approveAsk} disabled={pending} onClick={() => decide('approve-ask')} />
        <Button label={m.approveAuto} primary disabled={pending} onClick={() => decide('approve-auto')} />
      </div>
    </Card>
  )
}
