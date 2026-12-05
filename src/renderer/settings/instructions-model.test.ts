import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { CliAgent } from '@shared/agents'
import { createAutosave, SAVE_DELAY_MS } from './instructions-model'

beforeEach(() => void vi.useFakeTimers())
afterEach(() => void vi.useRealTimers())

function setup(outcomes: boolean[] = [], agent: CliAgent = 'claude') {
  const written: string[] = []
  const failed: boolean[] = []
  const autosave = createAutosave({
    agent,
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

  it('keeps what the disk refuses on leaving, for the next editor, until it is written', async () => {
    const first = setup([false], 'codex')
    first.autosave.edit('mine')
    first.autosave.leave()
    await vi.advanceTimersByTimeAsync(0)
    expect(setup([], 'gemini').autosave.restore()).toBeNull()

    // Taken up as pending; refused again on leaving, it stays.
    const second = setup([false], 'codex')
    expect(second.autosave.restore()).toBe('mine')
    expect(second.autosave.pending()).toBe(true)
    expect(second.written).toEqual([])
    second.autosave.leave()
    await vi.advanceTimersByTimeAsync(0)
    expect(second.written).toEqual(['mine'])

    const third = setup([], 'codex')
    expect(third.autosave.restore()).toBe('mine')
    third.autosave.edit('mine, edited')
    await vi.advanceTimersByTimeAsync(SAVE_DELAY_MS)
    expect(third.written).toEqual(['mine, edited'])
    expect(setup([], 'codex').autosave.restore()).toBeNull()
  })

  it('keeps nothing when the write on leaving succeeds', async () => {
    const first = setup([], 'pi')
    first.autosave.edit('fine')
    first.autosave.leave()
    await vi.advanceTimersByTimeAsync(0)
    expect(setup([], 'pi').autosave.restore()).toBeNull()
  })
})
