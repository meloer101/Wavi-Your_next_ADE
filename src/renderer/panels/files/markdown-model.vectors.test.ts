// Inputs and outputs of markdown-model.ts for the native app's Swift port to replay (PRD §6.21). Recomputed by this
// test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/renderer/panels/files/markdown-model.vectors.test.ts`
// writes it after a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/MarkdownModelTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { headingSlug, imagePath, isMarkdownPath, resolveMarkdownHref } from './markdown-model'

const FILE = join(__dirname, '../../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/markdown-model.json')

const PATHS = ['docs/PRD.md', 'README.MD', 'notes.markdown', 'a.mdown', 'b.mkd', 'page.mdx', 'md', '.md', 'a.md.txt', 'x.Markdown', 'dir.md/file', 'a.MKD', 'a. md']

const FROM = ['README.md', 'docs/architecture.md', 'docs/x/y.md', 'a.md', '中文/说明.md']

const HREFS = [
  'https://example.com/a', 'HTTP://EXAMPLE.COM', 'http://x', 'https:/broken', 'javascript:alert(1)', 'mailto:a@b.c', 'file:///etc/passwd',
  '//evil.example/x', '  ', '', '#package-topology', '#%E4%B8%AD%E6%96%87', '#', '#%E4%B8', '../README.md', './web.md', '/src/a.ts',
  'my%20file.md?raw=1', 'src/a.ts#L42', 'src/a.ts#L42-L50', 'other.md#usage', '../../etc/passwd', '..', './', 'a//b/./c.md', 'x/../y.md',
  '%E4%B8%AD%E6%96%87.md', 'bad%zz.md', 'a.md#L', 'a.md#l5', 'a.md#L007', ' spaced.md ', 'C:/x', 'a+b:c', '1a:b', 'a?b#c', '?q', 'a.md?x#L3',
  'data:image/png;base64,AAAA', 'assets/logo.png', '../x.png', '/'
]

const HEADINGS = [
  'Package topology', 'F17 · 右侧栏 (P1)', '`npm run dev`!', '  Trim me  ', 'Ünïcödé Straße', 'a_b-c d', 'Tabs\there', 'Émoji 😀 ok',
  'Ⅻ roman', 'ÀÉ CAPS', 'a  double', 'カタカナ・テスト', 'x — y', '', '1.2.3', 'İstanbul', 'ΣΑΣ'
]

function compute(): unknown {
  return {
    isMarkdownPath: PATHS.map((path) => ({ path, out: isMarkdownPath(path) })),
    resolveMarkdownHref: FROM.flatMap((from) => HREFS.map((href) => ({ href, from, out: resolveMarkdownHref(href, from) }))),
    imagePath: FROM.flatMap((from) => HREFS.map((src) => ({ src, from, out: imagePath(src, from) }))),
    headingSlug: HEADINGS.map((text) => ({ text, out: headingSlug(text) }))
  }
}

describe('markdown-model vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/markdown-model.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
