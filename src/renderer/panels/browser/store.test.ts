import { beforeEach, describe, expect, it } from 'vitest'
import type { BrowserPageState } from '@shared/browser'
import { addAnnotation, applyPageState, clearAnnotations, reconcileAnnotationPage, removeAnnotation, setAnnotationNote, useBrowser } from './store'

const W = '/w'
const state = (patch: Partial<BrowserPageState> = {}): BrowserPageState => ({
  worktree: W,
  url: 'http://localhost:5173/',
  title: '',
  loading: false,
  canGoBack: false,
  canGoForward: false,
  mobile: false,
  documents: 1,
  loadError: null,
  console: { errors: 0, warnings: 0, recentErrors: [] },
  ...patch
})
const mark = () => addAnnotation(W, { kind: 'region', box: { x: 1, y: 2, width: 30, height: 40 }, element: null }, { width: 464, height: 776 })
const list = () => useBrowser.getState().annotations[W] ?? []

describe('annotations', () => {
  beforeEach(() => {
    useBrowser.setState({ pages: {}, annotations: {}, annotationPage: {} })
    applyPageState(state())
  })

  it('adds, writes notes (capped), removes and clears', () => {
    const a = mark()!
    const b = mark()!
    setAnnotationNote(W, a, 'x'.repeat(1000))
    expect(list().map((x) => x.id)).toEqual([a, b])
    expect(list()[0]!.note.length).toBe(300)
    removeAnnotation(W, a)
    expect(list().map((x) => x.id)).toEqual([b])
    clearAnnotations(W)
    expect(useBrowser.getState().annotations[W]).toBeUndefined()
  })

  it('drops them when 标注 is entered on a page of another size, keeps them on the same size', () => {
    mark()
    reconcileAnnotationPage(W, { width: 464.2, height: 776 })
    expect(list()).toHaveLength(1)
    reconcileAnnotationPage(W, { width: 600, height: 776 })
    expect(list()).toHaveLength(0)
    expect(useBrowser.getState().annotationPage[W]).toBeUndefined()
    // Nothing recorded: nothing to drop.
    reconcileAnnotationPage(W, { width: 1, height: 1 })
  })

  it('forgets the page size together with the annotations on a navigation', () => {
    mark()
    applyPageState(state({ url: 'http://localhost:5173/other' }))
    expect(useBrowser.getState().annotationPage[W]).toBeUndefined()
  })

  it('refuses the 21st', () => {
    for (let i = 0; i < 20; i++) expect(mark()).not.toBeNull()
    expect(mark()).toBeNull()
  })

  it('keeps them across updates that are not a navigation or a load', () => {
    mark()
    applyPageState(state({ title: 'Pricing', console: { errors: 1, warnings: 0, recentErrors: [] } }))
    expect(list()).toHaveLength(1)
  })

  it('clears them when the page moves to another address', () => {
    mark()
    applyPageState(state({ url: 'http://localhost:5173/pricing' }))
    expect(list()).toHaveLength(0)
  })

  it('clears them when a new document loaded, even if the load was too quick to show as loading', () => {
    mark()
    applyPageState(state({ documents: 2 }))
    expect(list()).toHaveLength(0)
  })

  it('clears them when the page starts loading, a reload included', () => {
    mark()
    applyPageState(state({ loading: true }))
    expect(list()).toHaveLength(0)
  })

  it('keeps them while the same address goes on loading, and for another worktree’s update', () => {
    applyPageState(state({ loading: true }))
    mark()
    applyPageState(state({ loading: true, title: 'x' }))
    applyPageState(state({ worktree: '/other', url: 'http://localhost:1/' }))
    expect(list()).toHaveLength(1)
  })
})
