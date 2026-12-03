import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { describe, expect, it } from 'vitest'
import { WINDOW_BACKGROUND } from '@shared/appearance'

const css = readFileSync(resolve(__dirname, '../renderer/styles/tokens.css'), 'utf8')

describe('WINDOW_BACKGROUND', () => {
  it.each(['dark', 'light'] as const)('is --bg-app of the %s window', (theme) => {
    const start = css.indexOf(`:root[data-theme='${theme}'][data-material='solid'] {`)
    expect(start).toBeGreaterThanOrEqual(0)
    const block = css.slice(start, css.indexOf('\n}', start))
    expect(/--bg-app:\s*([^;]+);/.exec(block)?.[1]).toBe(WINDOW_BACKGROUND[theme])
  })
})
