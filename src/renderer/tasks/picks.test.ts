import { describe, expect, it } from 'vitest'
import { effortsOf, leaderAgents, modelColumn, modelsFor, parseLeaderPicks, usedPick } from './picks'

describe('leader picks', () => {
  it('lists the installed agents first, then the others, both in CLI_AGENTS order', () => {
    const { installed, missing } = leaderAgents({ claude: true, pi: true, codex: true })
    expect(installed).toEqual(['claude', 'codex', 'pi'])
    expect(missing[0]).toBe('opencode')
    expect(missing).toHaveLength(17)
  })
  it('offers models only to a CLI with a model flag, without its own "default" entry or ids no command line takes', () => {
    const probed = [{ value: 'default', label: 'Default' }, { value: 'opus', label: 'Opus' }, { value: 'bad id', label: 'x' }]
    expect(modelsFor('claude', probed)).toEqual([{ value: 'opus', label: 'Opus' }])
    expect(modelsFor('droid', probed)).toEqual([])
    expect(modelsFor('claude', undefined)).toEqual([])
  })
  it('lists 默认 first in the merged menu’s models column, ticked only for the chosen agent', () => {
    const listed = [{ value: 'default', label: 'Default' }, { value: 'opus', label: 'Opus 5.5' }]
    const claude = { agent: 'claude', model: 'opus' } as const
    expect(modelColumn('claude', listed, claude, '默认')).toEqual({ values: [{ value: '', label: '默认' }, { value: 'opus', label: 'Opus 5.5' }], current: 'opus' })
    expect(modelColumn('claude', listed, { agent: 'claude', model: 'gone' }, '默认').current).toBe('')
    expect(modelColumn('codex', listed, claude, '默认').current).toBeUndefined()
    // No model flag, or no agent chosen: only 默认.
    expect(modelColumn('droid', listed, { agent: 'droid', model: undefined }, '默认')).toEqual({ values: [{ value: '', label: '默认' }], current: '' })
    expect(modelColumn('claude', listed, { agent: 'none', model: undefined }, '默认').current).toBeUndefined()
  })
  it('offers effort levels per agent, none where there is no flag', () => {
    expect(effortsOf('claude')).toEqual(['low', 'medium', 'high', 'xhigh', 'max'])
    expect(effortsOf('codex')).toEqual(['low', 'medium', 'high', 'xhigh'])
    expect(effortsOf('pi')).toEqual(['off', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max'])
    expect(effortsOf('grok')).toEqual(['low', 'medium', 'high', 'xhigh'])
    expect(effortsOf('cursor')).toEqual([])
  })
  it('passes a remembered value only while it is offered', () => {
    expect(usedPick('high', ['low', 'high'])).toBe('high')
    expect(usedPick('max', ['low'])).toBeUndefined()
    expect(usedPick(undefined, ['low'])).toBeUndefined()
  })
  it('reads back only what fits', () => {
    expect(parseLeaderPicks({ models: { claude: 'opus', nobody: 'x', codex: 'a b' }, efforts: { claude: 'high', codex: 'max', cursor: 'low' } })).toEqual({
      models: { claude: 'opus' },
      efforts: { claude: 'high' }
    })
    expect(parseLeaderPicks(null)).toEqual({ models: {}, efforts: {} })
  })
})
