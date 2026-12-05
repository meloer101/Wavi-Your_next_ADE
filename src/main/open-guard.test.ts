import { describe, expect, it } from 'vitest'
import { opensAsProgram } from './open-guard'

const file = (mode = 0o100644) => ({ isDirectory: () => false, mode })
const folder = { isDirectory: () => true, mode: 0o40755 }

describe('opensAsProgram', () => {
  it.each(['/a/Calculator.app', '/a/run.command', '/a/x.tool', '/a/x.terminal', '/a/x.workflow', '/a/x.scpt', '/a/x.applescript', '/a/x.pkg', '/a/x.SH'])('refuses %s by its name', (path) => {
    expect(opensAsProgram(path, file())).toBe(true)
  })

  it('refuses an app bundle, which is a folder', () => {
    expect(opensAsProgram('/Applications/Safari.app', folder)).toBe(true)
  })

  it('refuses a file with any execute bit', () => {
    for (const mode of [0o100744, 0o100654, 0o100645]) expect(opensAsProgram('/a/binary', file(mode))).toBe(true)
  })

  it('lets documents and folders through', () => {
    expect(opensAsProgram('/a/spec.pdf', file())).toBe(false)
    expect(opensAsProgram('/a/fixtures', folder)).toBe(false)
  })
})
