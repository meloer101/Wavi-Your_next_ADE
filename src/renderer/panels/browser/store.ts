// 浏览器 view state: each worktree's page as main reports it, each watched session's listening ports, and the
// notice line (main's "blocked a pop-up / download", or an address that cannot be opened). Main owns the pages.
import { create } from 'zustand'
import type { BrowserPageState, ListeningPort } from '@shared/browser'
import type { SessionId } from '@shared/types'
import { MAX_ANNOTATIONS, MAX_NOTE, type Annotation } from './annotate/model'

interface BrowserStore {
  pages: Record<string, BrowserPageState>
  ports: Record<SessionId, ListeningPort[]>
  /** One line under the toolbar, per worktree. */
  notices: Record<string, string>
  /** 标注 (v1.301): what the user marked on a worktree's page and has not sent; gone when the page loads or navigates. */
  annotations: Record<string, Annotation[]>
  /** The CSS size of the page the worktree's annotations were made on: a page of another size is not that page. */
  annotationPage: Record<string, PageSize>
}

export interface PageSize {
  width: number
  height: number
}

export const useBrowser = create<BrowserStore>(() => ({ pages: {}, ports: {}, notices: {}, annotations: {}, annotationPage: {} }))

let nextAnnotationId = 1

let listening = false

/** Subscribes once to main's page, port and notice updates. */
export function listenForBrowser(): void {
  if (listening) return
  listening = true
  window.tr.browser.onState(applyPageState)
  window.tr.browser.onPorts(({ sessionId, ports }) => useBrowser.setState((s) => ({ ports: { ...s.ports, [sessionId]: ports } })))
  window.tr.browser.onNotice(({ worktree, message }) => setNotice(worktree, message))
}

/** A page update from main. The page loading or moving to another address ends the annotations made on the old one. */
export function applyPageState(state: BrowserPageState): void {
  useBrowser.setState((s) => {
    const before = s.pages[state.worktree]
    const moved = before !== undefined && (before.url !== state.url || before.documents !== state.documents || (!before.loading && state.loading))
    const pages = { ...s.pages, [state.worktree]: state }
    if (!moved || s.annotations[state.worktree] === undefined) return { pages }
    const { [state.worktree]: _list, ...annotations } = s.annotations
    const { [state.worktree]: _page, ...annotationPage } = s.annotationPage
    return { pages, annotations, annotationPage }
  })
}

const setList = (worktree: string, change: (list: Annotation[]) => Annotation[]): void =>
  useBrowser.setState((s) => {
    const next = change(s.annotations[worktree] ?? [])
    if (next.length > 0) return { annotations: { ...s.annotations, [worktree]: next } }
    const { [worktree]: _list, ...annotations } = s.annotations
    const { [worktree]: _page, ...annotationPage } = s.annotationPage
    return { annotations, annotationPage }
  })

/** Adds an annotation (without its id) made on a page of CSS size `page`; its id, or null when the worktree already has the most there can be. */
export function addAnnotation(worktree: string, annotation: Omit<Annotation, 'id' | 'note'>, page: PageSize): number | null {
  if ((useBrowser.getState().annotations[worktree]?.length ?? 0) >= MAX_ANNOTATIONS) return null
  const id = nextAnnotationId++
  setList(worktree, (list) => [...list, { ...annotation, id, note: '' }])
  useBrowser.setState((s) => ({ annotationPage: { ...s.annotationPage, [worktree]: page } }))
  return id
}

/** Entering 标注 on a page of another size than the one the annotations were made on drops them, like a navigation does. */
export function reconcileAnnotationPage(worktree: string, page: PageSize): void {
  const known = useBrowser.getState().annotationPage[worktree]
  if (known && (Math.round(known.width) !== Math.round(page.width) || Math.round(known.height) !== Math.round(page.height))) clearAnnotations(worktree)
}

export function setAnnotationNote(worktree: string, id: number, note: string): void {
  setList(worktree, (list) => list.map((a) => (a.id === id ? { ...a, note: note.slice(0, MAX_NOTE) } : a)))
}

export function removeAnnotation(worktree: string, id: number): void {
  setList(worktree, (list) => list.filter((a) => a.id !== id))
}

export function clearAnnotations(worktree: string): void {
  setList(worktree, () => [])
}

/** Fetches a worktree's page the first time the view shows it; a pushed update always wins over this answer. */
export async function loadPage(worktree: string): Promise<void> {
  if (useBrowser.getState().pages[worktree]) return
  const state = await window.tr.browser.getState(worktree)
  useBrowser.setState((s) => (s.pages[worktree] ? s : { pages: { ...s.pages, [worktree]: state } }))
}

/** Shows `message` under the toolbar; null clears it. */
export function setNotice(worktree: string, message: string | null): void {
  useBrowser.setState((s) => {
    if ((s.notices[worktree] ?? null) === message) return s
    const notices = { ...s.notices }
    if (message === null) delete notices[worktree]
    else notices[worktree] = message
    return { notices }
  })
}
