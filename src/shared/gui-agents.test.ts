import { describe, expect, it } from 'vitest'
import { CLI_AGENTS } from './agents'
import { AGENT_GUI, guiAvailability, guiBinary, guiPermissionLevels, launchPermissionOf } from './gui-agents'

describe('gui agents', () => {
  it('drives 18 of the 20 agents: Claude, Codex and Pi natively, the rest over ACP', () => {
    const drivable = CLI_AGENTS.filter((a) => AGENT_GUI[a] !== null)
    expect(drivable).toHaveLength(18)
    expect(AGENT_GUI.claude?.protocol).toBe('claude-stream')
    expect(AGENT_GUI.codex?.protocol).toBe('codex-app-server')
    expect(AGENT_GUI.pi?.protocol).toBe('pi-rpc')
    expect(drivable.filter((a) => AGENT_GUI[a]?.protocol === 'acp')).toHaveLength(15)
    expect(AGENT_GUI.crush).toBeNull()
  })

  it('DeepSeek Harness: 询问 and 完全访问 only, each a launch property', () => {
    expect(AGENT_GUI.dsh).toMatchObject({ protocol: 'acp', args: ['--profile', 'acp'] })
    expect(guiPermissionLevels('dsh')).toEqual(['ask', 'full-access'])
    expect(launchPermissionOf('dsh')).toEqual({ auto: false, plan: false, perLevel: true, levels: ['ask', 'full-access'] })
    expect(launchPermissionOf('grok')).toEqual({ auto: true, plan: true, perLevel: false })
  })

  it('runs the adapter for Amp, the agent’s own binary otherwise (Pi too)', () => {
    expect(guiBinary('amp', 'amp')).toBe('amp-acp')
    expect(guiBinary('pi', 'pi')).toBe('pi')
    expect(guiBinary('grok', 'grok')).toBe('grok')
  })

  it('says whether 界面 can offer GUI (Figma 49″B)', () => {
    expect(guiAvailability('grok', () => false)).toEqual({ kind: 'available' })
    expect(guiAvailability('pi', () => false)).toEqual({ kind: 'available' })
    expect(guiAvailability('amp', () => false)).toEqual({ kind: 'needs-adapter', binary: 'amp-acp', install: 'npm install -g amp-acp' })
    expect(guiAvailability('amp', (b) => b === 'amp-acp')).toEqual({ kind: 'available' })
    expect(guiAvailability('crush', () => true)).toMatchObject({ kind: 'cli-only' })
  })
})
