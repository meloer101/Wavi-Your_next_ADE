// The agent's task list (PRD F23, Figma 59J / 138A2): Claude's TodoWrite, Codex's and ACP agents' plan. The latest list
// sits in a box above the composer while something in it is left (ChatPane, `currentTodos`); in the feed its row
// 「任务 · N 项」 opens to the same list (Feed). Each task: its status glyph — done, in progress, not started — and its
// text, the one in progress in the primary colour, done ones tertiary.
import { defineMessages } from '@shared/i18n'
import type { ChatTodo } from '@shared/transcript-chat'
import { StatusGlyph } from '../ui/StatusGlyph'
import { todoProgress, todoStatus } from './model'
import { useMessages } from '../ui/i18n'
import styles from './Chat.module.css'

const M = defineMessages({
  zh: { tasks: '任务' },
  en: { tasks: 'Tasks' }
})

export function TodoList({ todos, className }: { todos: readonly ChatTodo[]; className?: string }) {
  return (
    <ul className={className ? `${styles.todos} ${className}` : styles.todos}>
      {todos.map((todo, i) => (
        <li key={i} className={styles.todo} data-status={todo.status}>
          <StatusGlyph status={todoStatus(todo.status)} />
          <span className={styles.todoText}>{todo.text}</span>
        </li>
      ))}
    </ul>
  )
}

/** The task list above the composer while something in it is left (Figma 138A2): 任务, how many are done, a row per task. */
export function TodoCard({ todos }: { todos: readonly ChatTodo[] }) {
  const m = useMessages(M)
  const { done, total } = todoProgress(todos)
  return (
    <section className={styles.taskBox} aria-label={m.tasks} data-testid="gui-todos">
      <header className={styles.taskHeader}>
        <span className={styles.taskName}>{m.tasks}</span>
        <span className={styles.taskCount}>
          {done} / {total}
        </span>
      </header>
      <TodoList todos={todos} className={styles.taskList} />
    </section>
  )
}
