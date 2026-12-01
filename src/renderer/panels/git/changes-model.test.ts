import { describe, expect, it } from 'vitest'
import type { GitChanges, GitFileChange } from '@shared/git-graph/log'
import type { ReviewComment } from '@shared/review-comments'
import type { DiffRow } from '@shared/git-graph/diff'
import { changedSince, compareLine, changeItems, changeKey, codeBetween, ITEM_HEIGHT, itemHeight, MAX_DIFF_LINES, marksSettled, noDiffReason, onOwnBase, preflightKey, pruneUnticked, runUnticked, tickedPaths, tickState, rowAnchor, splitAnchors, splitRows, endsOpenFile, stickyFileIndex, toggleMark } from './changes-model'

const file = (path: string, extra: Partial<GitFileChange> = {}): GitFileChange => ({ path, status: 'M', added: 1, removed: 1, ...extra })

const changes = (patch: Partial<GitChanges> = {}): GitChanges => ({
  branch: 'work',
  base: 'main',
  baseRef: 'refs/heads/main',
  ahead: 2,
  behind: 0,
  uncommitted: [],
  untrackedOmitted: 0,
  committed: [],
  ...patch
})

describe('noDiffReason', () => {
  it('skips nested repos, binaries and files too large to show', () => {
    expect(noDiffReason(file('a.ts'))).toBeNull()
    expect(noDiffReason(file('nested', { nested: true, added: null, removed: null }))).toBe('nested')
    expect(noDiffReason(file('big.log', { tooLarge: true, added: null, removed: null }))).toBe('large')
    expect(noDiffReason(file('a.png', { added: null, removed: null }))).toBe('binary')
    expect(noDiffReason(file('gen.ts', { added: MAX_DIFF_LINES, removed: 1 }))).toBe('large')
  })
})

describe('changedSince', () => {
  it('only refetches a diff whose counts or status moved', () => {
    expect(changedSince(file('a'), file('a'))).toBe(false)
    expect(changedSince(file('a'), file('a', { added: 2 }))).toBe(true)
    expect(changedSince(undefined, file('a'))).toBe(true)
  })
})

describe('changeItems', () => {
  it('lists groups and files, with diff rows under an open file', () => {
    const key = changeKey('committed', 'src/a.ts')
    const items = changeItems(
      changes({ uncommitted: [file('notes.md', { status: 'A', untracked: true })], committed: [file('src/a.ts')] }),
      new Set([key]),
      { [key]: { kind: 'ready', binary: false, truncated: 0, rows: [{ kind: 'add', old: null, new: 1, text: 'x' }] } }
    )
    expect(items.map((i) => i.kind)).toEqual(['group', 'file', 'group', 'file', 'diff'])
    expect(items[0]).toMatchObject({ title: '未提交', meta: '1 个文件' })
    expect(items[2]).toMatchObject({ title: '已提交', meta: '2 个提交 · 对比 main' })
  })

  it('leaves out an empty 未提交 group', () => {
    const items = changeItems(changes({ uncommitted: [], committed: [file('src/a.ts')] }), new Set(), {})
    expect(items.map((i) => (i.kind === 'group' ? i.title : i.kind))).toEqual(['已提交', 'file'])
  })

  it('says why a nested repo or a huge file has no diff, and counts untracked files left out', () => {
    const nested = changeKey('uncommitted', 'nested')
    const big = changeKey('uncommitted', 'big.log')
    const items = changeItems(
      changes({
        base: null,
        uncommitted: [file('big.log', { tooLarge: true, added: null, removed: null }), file('nested', { nested: true, added: null, removed: null })],
        untrackedOmitted: 3
      }),
      new Set([nested, big]),
      {}
    )
    expect(items.filter((i) => i.kind === 'note')).toEqual([
      { kind: 'note', key: big, text: '文件太大，用编辑器打开', open: 'big.log' },
      { kind: 'note', key: nested, text: '嵌套的 git 仓库，不显示 diff' },
      { kind: 'note', key: 'untracked-omitted', text: '还有 3 个未跟踪文件没有列出' }
    ])
    expect(items[0]).toMatchObject({ meta: '5 个文件' })
    expect(items.at(-1)).toMatchObject({ title: '已提交', meta: '没有可对比的基线分支' })
  })
})

describe('已看 marks in the list (合入链路 v2, Figma 73A)', () => {
  const data = changes({
    uncommitted: [file('a.ts', { stamp: 'a1' }), file('b.ts', { stamp: 'b1' })],
    committed: [file('a.ts', { stamp: 'c1' }), file('d.ts')]
  })
  const marks = { 'uncommitted:a.ts': 'a1', 'uncommitted:b.ts': 'old', 'committed:a.ts': 'c1' }
  const rowsOf = (items: ReturnType<typeof changeItems>) =>
    items.map((i) => (i.kind === 'group' ? i.title : i.kind === 'file' ? `${i.key}=${i.mark}` : i.kind))

  it('gives every file row its mark: viewed at its diff, stale after the diff changed, else unviewed', () => {
    expect(rowsOf(changeItems(data, new Set(), {}, [], null, 'unified', null, { marks, unviewedOnly: false }))).toEqual([
      '未提交',
      'uncommitted:a.ts=viewed',
      'uncommitted:b.ts=stale',
      '已提交',
      'committed:a.ts=viewed',
      'committed:d.ts=unviewed'
    ])
    // Without marks every row is unviewed.
    expect(rowsOf(changeItems(data, new Set(), {})).filter((r) => r.includes('='))).toEqual([
      'uncommitted:a.ts=unviewed',
      'uncommitted:b.ts=unviewed',
      'committed:a.ts=unviewed',
      'committed:d.ts=unviewed'
    ])
  })

  it('lists only unviewed and stale rows under 未看; the group headers stay, with no caption once all are viewed', () => {
    expect(rowsOf(changeItems(data, new Set(), {}, [], null, 'unified', null, { marks, unviewedOnly: true }))).toEqual([
      '未提交',
      'uncommitted:b.ts=stale',
      '已提交',
      'committed:d.ts=unviewed'
    ])
    const all = { ...marks, 'uncommitted:b.ts': 'b1', 'committed:d.ts': 'M:1:1:' }
    expect(rowsOf(changeItems(data, new Set(), {}, [], null, 'unified', null, { marks: all, unviewedOnly: true }))).toEqual(['未提交', '已提交'])
  })

  it('hides an open viewed file with its diff under 未看', () => {
    const key = changeKey('uncommitted', 'a.ts')
    const diffs = { [key]: { kind: 'ready' as const, binary: false, truncated: 0, rows: [{ kind: 'add' as const, old: null, new: 1, text: 'x' }] } }
    const items = changeItems(data, new Set([key]), diffs, [], null, 'unified', null, { marks, unviewedOnly: true })
    expect(items.some((i) => i.kind === 'diff')).toBe(false)
  })
})

describe('toggleMark', () => {
  const file = { key: 'committed:a.ts', stamp: 's1' }

  it('marks a file viewed and folds it when it is open', () => {
    const expanded = new Set(['committed:a.ts', 'committed:b.ts'])
    const next = toggleMark({}, expanded, file)
    expect(next.marks).toEqual({ 'committed:a.ts': 's1' })
    expect(next.expanded).toEqual(new Set(['committed:b.ts']))
  })

  it('unmarks a viewed file and leaves what is open alone', () => {
    const expanded = new Set(['committed:a.ts'])
    const next = toggleMark({ 'committed:a.ts': 's1' }, expanded, file)
    expect(next.marks).toEqual({})
    expect(next.expanded).toBe(expanded)
  })

  it('marks a stale file viewed again', () => {
    expect(toggleMark({ 'committed:a.ts': 'old' }, new Set(), file).marks).toEqual({ 'committed:a.ts': 's1' })
  })
})

describe('review comments in the list (F5)', () => {
  const rows = [
    { kind: 'hunk' as const, old: null, new: null, text: '@@ -1,3 +1,3 @@' },
    { kind: 'context' as const, old: 1, new: 1, text: 'a' },
    { kind: 'del' as const, old: 2, new: null, text: 'b' },
    { kind: 'add' as const, old: null, new: 2, text: 'B' },
    { kind: 'context' as const, old: 3, new: 3, text: 'c' }
  ]
  const data = changes({ uncommitted: [file('a.ts')] })
  const open = new Set([changeKey('uncommitted', 'a.ts')])
  const diffs = { [changeKey('uncommitted', 'a.ts')]: { kind: 'ready' as const, rows, binary: false, truncated: 0 } }
  const note = (patch: Partial<ReviewComment>): ReviewComment => ({
    id: 'c',
    group: 'uncommitted',
    path: 'a.ts',
    side: 'new',
    line: 2,
    endLine: 2,
    code: '',
    text: 'x',
    createdAt: 0,
    ...patch
  })
  const kinds = (items: ReturnType<typeof changeItems>) =>
    items.map((i) => (i.kind === 'diff' ? `${i.row.kind}${i.row.new ?? i.row.old ?? ''}` : i.kind === 'comment' ? `comment:${i.comment.id}` : i.kind))

  it('anchors each comment under its last line, on its side', () => {
    const items = changeItems(data, open, diffs, [note({ id: 'n2' }), note({ id: 'o2', side: 'old' }), note({ id: 'r', line: 1, endLine: 3 })])
    expect(kinds(items)).toEqual(['group', 'file', 'hunk', 'context1', 'del2', 'comment:o2', 'add2', 'comment:n2', 'context3', 'comment:r', 'group'])
    expect(items[1]).toMatchObject({ kind: 'file', comments: 3 })
  })

  it('puts the editor where a new comment goes, or in place of the one being edited', () => {
    const fresh = changeItems(data, open, diffs, [], { id: null, group: 'uncommitted', path: 'a.ts', side: 'new', endLine: 1 })
    expect(kinds(fresh)).toEqual(['group', 'file', 'hunk', 'context1', 'editor', 'del2', 'add2', 'context3', 'group'])
    const editing = changeItems(data, open, diffs, [note({ id: 'n2' })], { id: 'n2', group: 'uncommitted', path: 'a.ts', side: 'new', endLine: 2 })
    expect(kinds(editing)).toContain('editor')
    expect(kinds(editing)).not.toContain('comment:n2')
  })

  it('keeps comments whose line left the diff, after the file; a collapsed file only counts them', () => {
    const items = changeItems(data, open, diffs, [note({ id: 'gone', line: 99, endLine: 99 })])
    expect(kinds(items).slice(-2)).toEqual(['comment:gone', 'group'])
    const collapsed = changeItems(data, new Set(), diffs, [note({ id: 'n2' })])
    expect(kinds(collapsed)).toEqual(['group', 'file', 'group'])
    expect(collapsed[1]).toMatchObject({ comments: 1 })
  })

  it('leaves background-review findings out of the list: the review block and the diff tag show them (F13)', () => {
    const review = [note({ id: 'p1', origin: 'review', severity: 'P1' }), note({ id: 'p3', origin: 'review', severity: 'P3', side: 'old' }), note({ id: 'mine' })]
    const items = changeItems(data, open, diffs, review)
    expect(kinds(items)).toEqual(['group', 'file', 'hunk', 'context1', 'del2', 'add2', 'comment:mine', 'context3', 'group'])
    expect(items[1]).toMatchObject({ kind: 'file', comments: 1 })
    expect(items.filter((i) => i.kind === 'comment').map(itemHeight)).toEqual([ITEM_HEIGHT.comment])
    // A collapsed file counts only the user's own comments, and findings whose line left the diff are not appended.
    const gone = changeItems(data, open, diffs, [note({ id: 'f', origin: 'review', line: 99, endLine: 99 })])
    expect(kinds(gone).slice(-2)).toEqual(['context3', 'group'])
    expect(changeItems(data, new Set(), diffs, review)[1]).toMatchObject({ comments: 1 })
  })

  it('quotes the code of one side between two lines', () => {
    expect(codeBetween(rows, 'new', 1, 3)).toEqual(['a', 'B', 'c'])
    expect(codeBetween(rows, 'old', 2, 2)).toEqual(['b'])
    expect(rowAnchor(rows[0]!)).toBeNull()
  })
})

describe('splitRows (F5 并排)', () => {
  // Figma 17F: two removed lines replaced by six, context around them.
  const rows: DiffRow[] = [
    { kind: 'hunk', old: null, new: null, text: '@@ -24,10 +24,14 @@' },
    { kind: 'context', old: 24, new: 24, text: 'const ref = useRef()' },
    { kind: 'del', old: 25, new: null, text: 'const [offset, setOffset] = useState(0)' },
    { kind: 'add', old: null, new: 25, text: 'const [hidden, setHidden] = useState(false)' },
    { kind: 'context', old: 26, new: 26, text: '' },
    { kind: 'del', old: 27, new: null, text: 'useEffect(() => {' },
    { kind: 'del', old: 28, new: null, text: 'const onScroll = …' },
    { kind: 'add', old: null, new: 27, text: 'useEffect(() => {' },
    { kind: 'add', old: null, new: 28, text: 'const max = …' },
    { kind: 'add', old: null, new: 29, text: 'const onScroll = () => {' },
    { kind: 'add', old: null, new: 30, text: 'const y = …' },
    { kind: 'context', old: 29, new: 31, text: 'addEventListener(…)' }
  ]

  it('pairs a block’s removed and added lines in order and fills the shorter side', () => {
    const split = splitRows(rows)
    const shape = split.map((r) => (r.kind === 'hunk' ? 'hunk' : `${r.old?.old ?? '·'}|${r.new?.new ?? '·'}`))
    expect(shape).toEqual(['hunk', '24|24', '25|25', '26|26', '27|27', '28|28', '·|29', '·|30', '29|31'])
  })

  it('handles a pure deletion, a pure addition and a removal after additions', () => {
    const del: DiffRow = { kind: 'del', old: 1, new: null, text: 'a' }
    const add: DiffRow = { kind: 'add', old: null, new: 1, text: 'b' }
    expect(splitRows([del])).toEqual([{ kind: 'pair', old: del, new: null }])
    expect(splitRows([add])).toEqual([{ kind: 'pair', old: null, new: add }])
    expect(splitRows([add, del])).toEqual([
      { kind: 'pair', old: null, new: add },
      { kind: 'pair', old: del, new: null }
    ])
  })

  it('anchors comments to the removed line and to the new line', () => {
    const [, context, changed] = splitRows(rows)
    expect(splitAnchors(context!)).toEqual([{ side: 'new', line: 24 }])
    expect(splitAnchors(changed!)).toEqual([
      { side: 'old', line: 25 },
      { side: 'new', line: 25 }
    ])
    expect(splitAnchors({ kind: 'hunk', row: rows[0]! })).toEqual([])
  })

  it('lays a file out side by side with comments on the right half', () => {
    const key = changeKey('committed', 'nav.tsx')
    const comment: ReviewComment = { id: 'c1', group: 'committed', path: 'nav.tsx', side: 'new', line: 28, endLine: 28, text: 'ResizeObserver', code: '', createdAt: 1 }
    const items = changeItems(
      changes({ committed: [file('nav.tsx')] }),
      new Set([key]),
      { [key]: { kind: 'ready', binary: false, truncated: 0, rows } },
      [comment],
      null,
      'split'
    )
    const kinds = items.map((i) => i.kind)
    expect(kinds.filter((k) => k === 'split')).toHaveLength(9)
    expect(kinds).not.toContain('diff')
    const at = items.findIndex((i) => i.kind === 'comment')
    expect(items[at]).toMatchObject({ kind: 'comment', split: true })
    expect(items[at - 1]).toMatchObject({ kind: 'split', row: { kind: 'pair', new: { new: 28 } } })
    expect(itemHeight(items[at - 1]!)).toBe(ITEM_HEIGHT.split)
  })
})

describe('onOwnBase', () => {
  it('lets a feature branch checked out in the main checkout merge and open a PR', () => {
    expect(onOwnBase(true, { branch: 'feat/logo', base: 'main' })).toBe(false)
    expect(onOwnBase(true, { branch: 'feat/logo', base: 'origin/main' })).toBe(false)
  })

  it('blocks the main checkout on its base, without a base or detached', () => {
    // On main itself the base is its upstream.
    expect(onOwnBase(true, { branch: 'main', base: 'origin/main' })).toBe(true)
    expect(onOwnBase(true, { branch: 'main', base: 'main' })).toBe(true)
    expect(onOwnBase(true, { branch: 'main', base: null })).toBe(true)
    expect(onOwnBase(true, { branch: null, base: 'main' })).toBe(true)
  })

  it('never blocks a worktree of its own', () => {
    expect(onOwnBase(false, { branch: 'work', base: null })).toBe(false)
  })
})

describe('stickyFileIndex / endsOpenFile', () => {
  const rows: DiffRow[] = Array.from({ length: 10 }, (_, i) => ({ kind: 'add', old: null, new: i + 1, text: `line ${i + 1}` }))
  const list = changeItems(
    changes({ committed: [file('a.ts'), file('b.ts')] }),
    new Set([changeKey('committed', 'a.ts')]),
    { [changeKey('committed', 'a.ts')]: { kind: 'ready', rows, binary: false, truncated: 0 } }
  )
  const offsets = list.reduce<number[]>((acc, item) => [...acc, acc[acc.length - 1]! + itemHeight(item)], [0])
  // group 0–32, a.ts 32–64, its lines 64–264, b.ts 264–296.

  it('pins an open file once its row has scrolled above the top, while its diff is still there', () => {
    expect(stickyFileIndex(list, offsets, 0)).toBeNull()
    expect(stickyFileIndex(list, offsets, 32)).toBeNull()
    expect(stickyFileIndex(list, offsets, 40)).toBe(1)
    expect(stickyFileIndex(list, offsets, 200)).toBe(1)
    expect(stickyFileIndex(list, offsets, 270)).toBeNull()
  })

  it('marks the last line of an open file, not the file row of a closed one', () => {
    expect(list.map((_, i) => endsOpenFile(list, i)).lastIndexOf(true)).toBe(11)
    expect(endsOpenFile(list, 12)).toBe(false)
  })
})

describe('ticked files (合入链路 v2, Figma 73F1)', () => {
  const list = [file('a.ts'), file('b.ts'), file('vendor', { nested: true, added: null, removed: null })]

  it('every tickable row starts ticked; unticked paths stay out; a nested repository is never committed', () => {
    expect(tickedPaths(list, new Set())).toEqual(['a.ts', 'b.ts'])
    expect(tickedPaths(list, new Set(['b.ts']))).toEqual(['a.ts'])
  })

  it('the header reads all, none or mixed', () => {
    expect(tickState(list, new Set())).toBe('all')
    expect(tickState(list, new Set(['a.ts']))).toBe('mixed')
    expect(tickState(list, new Set(['a.ts', 'b.ts']))).toBe('none')
  })

  it('forgets paths that left the list, and keeps the same set when nothing left', () => {
    const unticked = new Set(['a.ts', 'gone.ts'])
    expect([...pruneUnticked(unticked, list)]).toEqual(['a.ts'])
    const same = new Set(['a.ts'])
    expect(pruneUnticked(same, list)).toBe(same)
  })

  // Review finding 13: while a Ship run is open the checkboxes show what it commits (its paths), not later clicks.
  it('a run’s selection: the rows it does not commit read as unticked, a file that appeared since among them', () => {
    const rows = [...list, file('c.ts')]
    expect([...runUnticked(rows, ['a.ts'])].sort()).toEqual(['b.ts', 'c.ts'])
    expect(tickedPaths(rows, runUnticked(rows, ['a.ts']))).toEqual(['a.ts'])
  })

  it('the 未提交 header counts the ticked files and carries the checkbox only when rows can be ticked', () => {
    const data = changes({ uncommitted: [file('a.ts'), file('b.ts'), file('c.ts')] })
    expect(changeItems(data, new Set(), {}, [], null, 'unified', new Set(['c.ts']))[0]).toEqual({
      kind: 'group',
      title: '未提交',
      meta: '3 个文件 · 勾选 2 个',
      group: 'uncommitted'
    })
    expect(changeItems(data, new Set(), {}, [], null, 'unified', new Set())[0]).toMatchObject({ meta: '3 个文件', group: 'uncommitted' })
    expect(changeItems(data, new Set(), {}, [])[0]).toEqual({ kind: 'group', title: '未提交', meta: '3 个文件' })
  })
})

// Review finding 19: a stopped merge / rebase / cherry-pick shows a partial branch; its marks are not pruned meanwhile.
describe('marksSettled', () => {
  it('holds while an operation is stopped: a rebase’s detached HEAD, unmerged files, or the preflight naming one', () => {
    expect(marksSettled(changes(), null)).toBe(true)
    expect(marksSettled(changes({ branch: null }), null)).toBe(false)
    expect(marksSettled(changes({ uncommitted: [file('a.ts', { status: 'U' })] }), null)).toBe(false)
    expect(marksSettled(changes(), { kind: 'merge', unresolved: [] })).toBe(false)
    expect(marksSettled(changes(), { kind: 'cherry-pick', unresolved: [] })).toBe(false)
  })
})

// Review finding 49: an amend or a reset that keeps every count still asks for the preflight again.
describe('preflightKey', () => {
  const parts = { gh: 'ready', changes: changes(), pr: null, head: 'aaa', shipping: false }
  it('changes with the branch head, not only with the counts', () => {
    expect(preflightKey(parts)).toBe(preflightKey({ ...parts }))
    expect(preflightKey({ ...parts, head: 'bbb' })).not.toBe(preflightKey(parts))
    expect(preflightKey({ ...parts, changes: changes({ ahead: 3 }) })).not.toBe(preflightKey(parts))
    expect(preflightKey({ ...parts, shipping: true })).not.toBe(preflightKey(parts))
  })
})

describe('compareLine', () => {
  it('names 落后 only when there is some', () => {
    expect(compareLine('main', 3, 0)).toBe('对比 main · 领先 3')
    expect(compareLine('main', 3, 2)).toBe('对比 main · 领先 3 · 落后 2')
  })
})
