import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { createAutosave, SAVE_DELAY_MS } from './instructions-model'

beforeEach(() => void vi.useFakeTimers())
afterEach(() => void vi.useRealTimers())

function setup(outcomes: boolean[] = []) {
  const written: string[] = []
  const failed: boolean[] = []
  const autosave = createAutosave({
    write: (text) => {
      written.push(text)
      return Promise.resolve(outcomes.shift() ?? true)
    },
    onResult: (value) => failed.push(value)
  })
  return { autosave, written, failed }
}

describe('createAutosave', () => {
  it('writes once, 500 ms after the last keystroke', async () => {
    const { autosave, written } = setup()
    autosave.edit('a')
    await vi.advanceTimersByTimeAsync(SAVE_DELAY_MS - 1)
    autosave.edit('ab')
    await vi.advanceTimersByTimeAsync(SAVE_DELAY_MS - 1)
    expect(written).toEqual([])
    await vi.advanceTimersByTimeAsync(1)
    expect(written).toEqual(['ab'])
    expect(autosave.pending()).toBe(false)
  })

  it('writes at once on flush, and nothing when there is nothing waiting', async () => {
    const { autosave, written } = setup()
    autosave.flush()
    autosave.edit('a')
    autosave.flush()
    expect(written).toEqual(['a'])
    await vi.advanceTimersByTimeAsync(SAVE_DELAY_MS * 2)
    autosave.flush()
    expect(written).toEqual(['a'])
  })

  // The two branches for content another writer put on disk: taken when nothing is pending, ignored otherwise.
  it('is pending from an edit until its write succeeds', async () => {
    const { autosave } = setup()
    expect(autosave.pending()).toBe(false)
    autosave.edit('a')
    expect(autosave.pending()).toBe(true)
    autosave.flush()
    expect(autosave.pending()).toBe(true)
    await vi.advanceTimersByTimeAsync(0)
    expect(autosave.pending()).toBe(false)
  })

  it('keeps a refused text and writes it again with the next edit', async () => {
    const { autosave, written, failed } = setup([false])
    autosave.edit('a')
    await vi.advanceTimersByTimeAsync(SAVE_DELAY_MS)
    expect(failed).toEqual([true])
    expect(autosave.pending()).toBe(true)
    await vi.advanceTimersByTimeAsync(SAVE_DELAY_MS * 4)
    expect(written).toEqual(['a'])
    autosave.edit('ab')
    await vi.advanceTimersByTimeAsync(SAVE_DELAY_MS)
    expect(written).toEqual(['a', 'ab'])
    expect(failed).toEqual([true, false])
    expect(autosave.pending()).toBe(false)
  })
})
