// On-demand report (`npm run audit:fields`, not part of `npm run check`): interface / type / class fields that production
// code writes but never reads. A field is listed when no production reference reads it in any tsconfig whose program
// holds its file (a field in src/shared is read from main or from the renderer: both programs must agree it is unread).
// Prints a TSV on stdout and exits 0; the first line is a header, the count goes to stderr.
//   file:line  Owner.field  writes=<production writes> testReads=<reads in tests>  <the declaration>
// Candidates only: a field that is sent over IPC, a socket or the phone, or persisted, is read on the other side
// (see CLAUDE.md and docs/prd/PRD.md before deleting one). Adapted from the dead-code sweep's fields.cjs / merge.cjs.
import { existsSync, readFileSync } from 'node:fs'
import { join, relative, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import ts from 'typescript'

const repo = resolve(fileURLToPath(new URL('..', import.meta.url)))
const CONFIGS = ['tsconfig.node.json', 'tsconfig.web.json']

const isTest = (file) => /\.test\.tsx?$/.test(file) || file.includes('/e2e/')
const own = (file) => file.startsWith(join(repo, 'src')) && !file.endsWith('.d.ts')

const nodeAt = (sf, pos) => {
  let found
  const visit = (node) => {
    if (pos >= node.getStart(sf) && pos < node.getEnd()) {
      found = node
      ts.forEachChild(node, visit)
    }
  }
  visit(sf)
  return found
}

/** How a reference to a field is used: its declaration, a write (initializer, assignment, JSX attribute, delete) or a read. */
function classify(sf, start) {
  const id = nodeAt(sf, start)
  if (!id) return 'read'
  const parent = id.parent
  if (ts.isPropertyAssignment(parent) && parent.name === id) return 'write'
  if (ts.isShorthandPropertyAssignment(parent) && parent.name === id) return 'write'
  if (ts.isJsxAttribute(parent) && parent.name === id) return 'write'
  if ((ts.isPropertySignature(parent) || ts.isPropertyDeclaration(parent) || ts.isParameter(parent)) && parent.name === id) return 'decl'
  if (ts.isPropertyAccessExpression(parent) && parent.name === id) {
    const grand = parent.parent
    if (ts.isBinaryExpression(grand) && grand.left === parent && grand.operatorToken.kind === ts.SyntaxKind.EqualsToken) return 'write'
    if (ts.isDeleteExpression(grand)) return 'write'
  }
  return 'read'
}

/** Fields of `configName`'s program that no production code reads, keyed by `file:line:field`. */
function unreadFields(configName) {
  const configPath = join(repo, configName)
  const config = ts.getParsedCommandLineOfConfigFile(configPath, {}, { ...ts.sys, onUnRecoverableConfigFileDiagnostic: () => {} })
  const files = config.fileNames
  const host = {
    getScriptFileNames: () => files,
    getScriptVersion: () => '1',
    getScriptSnapshot: (file) => (existsSync(file) ? ts.ScriptSnapshot.fromString(readFileSync(file, 'utf8')) : undefined),
    getCurrentDirectory: () => repo,
    getCompilationSettings: () => config.options,
    getDefaultLibFileName: (options) => ts.getDefaultLibFilePath(options),
    fileExists: ts.sys.fileExists,
    readFile: ts.sys.readFile,
    readDirectory: ts.sys.readDirectory,
    directoryExists: ts.sys.directoryExists,
    getDirectories: ts.sys.getDirectories
  }
  const service = ts.createLanguageService(host, ts.createDocumentRegistry())
  const program = service.getProgram()
  const inProgram = new Set(program.getSourceFiles().map((sf) => sf.fileName))
  const found = new Map()

  for (const sf of program.getSourceFiles()) {
    if (!own(sf.fileName) || isTest(sf.fileName)) continue
    const visit = (node) => {
      let owner = null
      if ((ts.isPropertySignature(node) || ts.isPropertyDeclaration(node)) && node.name && (ts.isIdentifier(node.name) || ts.isStringLiteral(node.name))) {
        for (let up = node.parent; up; up = up.parent) {
          if (ts.isInterfaceDeclaration(up) || ts.isTypeAliasDeclaration(up) || ts.isClassDeclaration(up)) {
            owner = up
            break
          }
          if (ts.isTypeLiteralNode(up) || ts.isUnionTypeNode(up) || ts.isIntersectionTypeNode(up) || ts.isParenthesizedTypeNode(up)) continue
          break
        }
      }
      if (owner) {
        const seen = new Set()
        let prodRead = 0
        let testRead = 0
        let prodWrite = 0
        for (const group of service.findReferences(sf.fileName, node.name.getStart(sf)) ?? []) {
          for (const ref of group.references) {
            const key = `${ref.fileName}:${ref.textSpan.start}`
            if (seen.has(key)) continue
            seen.add(key)
            const refFile = program.getSourceFile(ref.fileName)
            if (!refFile || (!own(ref.fileName) && !ref.fileName.includes('/e2e/'))) continue
            const kind = classify(refFile, ref.textSpan.start)
            if (kind === 'decl') continue
            if (kind === 'read') {
              if (isTest(ref.fileName)) testRead++
              else prodRead++
            } else if (!isTest(ref.fileName)) prodWrite++
          }
        }
        if (prodRead === 0) {
          const line = sf.getLineAndCharacterOfPosition(node.getStart(sf)).line + 1
          const name = owner.name ? owner.name.getText(sf) : '?'
          found.set(`${sf.fileName}:${line}:${node.name.getText(sf)}`, { file: sf.fileName, line, name, field: node.name.getText(sf), prodWrite, testRead })
        }
      }
      ts.forEachChild(node, visit)
    }
    visit(sf)
  }
  return { found, inProgram }
}

const results = CONFIGS.map(unreadFields)
const rows = []
for (const { found } of results) {
  for (const [key, row] of found) {
    // Every program that holds the file must agree the field is unread.
    const agree = results.every((other) => !other.inProgram.has(row.file) || other.found.has(key))
    if (agree && !rows.some((seen) => seen.file === row.file && seen.line === row.line && seen.field === row.field)) rows.push(row)
  }
}
rows.sort((a, b) => a.file.localeCompare(b.file) || a.line - b.line)

const lines = new Map()
const sourceLine = (file, line) => {
  if (!lines.has(file)) lines.set(file, readFileSync(file, 'utf8').split('\n'))
  return lines.get(file)[line - 1].trim().slice(0, 100)
}
console.log('location\tfield\tcounts\tdeclaration')
for (const row of rows) console.log(`${relative(repo, row.file)}:${row.line}\t${row.name}.${row.field}\twrites=${row.prodWrite} testReads=${row.testRead}\t${sourceLine(row.file, row.line)}`)
console.error(`${rows.length} fields written by production code and never read by it`)
