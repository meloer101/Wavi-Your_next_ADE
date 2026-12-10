// Inputs and outputs of git-graph/lanes.ts for the native app's Swift port to replay (PRD §6.21). Recomputed by this
// test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/git-lanes.vectors.test.ts`
// writes it after a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/GitLanesTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { withoutRepeatedCases } from './swift-vectors'
import { initialLaneState, LANE_COLORS, layoutRows, type GraphCommitInput, type LaneState } from './git-graph/lanes'
import { parseLog, parseRefs, pickTrunk } from './git-graph/log'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/git-lanes.json')

/**
 * Real git output (see git-log.vectors.test.ts for the repo and the environment): git 2.50.1 (Apple Git-155).
 * - log-all: `git log --no-show-signature --topo-order --format=<LOG_FORMAT> --skip=0 --max-count=201 --branches
 *   --tags --remotes <every worktree HEAD> --` of a history with a --no-ff merge, an octopus merge and a detached
 *   worktree's commits; refs: `git for-each-ref --format=<REF_FORMAT> refs/heads refs/remotes refs/tags`;
 *   origin-head: `git symbolic-ref --quiet refs/remotes/origin/HEAD`
 */
const CAPTURED: Record<string, string> = {
  "log-all": "5ba927a732ffcc1ced3365503387eeb646d7508d\u001f1aab6bdd67c3d640b016f5d912b48e1105ac0756\u001f1700000960\u001fJacob\u001fonly here\u001e\n1aab6bdd67c3d640b016f5d912b48e1105ac0756\u001f33be367f361cc03d4a89fea6ec09ff08f5782f56\u001f1700000900\u001fWavi\u001fWavi snapshot\u001e\n9cd9a73c797e2474365cddc9d80c45b611c46701\u001f471685a03f6d8737b3befad71d7f17f070569a28\u001f1700000840\u001fJacob\u001ffeat: ahead of origin\u001e\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u001f6756baa8832db77e0a6e151e6ca9d9ff02ada0da\u001f1700000780\u001fJacob\u001fempty commit\u001e\n6756baa8832db77e0a6e151e6ca9d9ff02ada0da\u001f6b258dc96ced1aa58d3c592360f0bd4ae0fc6945\u001f1700000720\u001fJacob\u001fmany files\u001e\n6b258dc96ced1aa58d3c592360f0bd4ae0fc6945\u001fade7efbd33116063552742294505001644f17d41\u001f1700000660\u001fJacob\u001frefactor: rename a\u001e\nade7efbd33116063552742294505001644f17d41\u001f055b36c9132af2494e3adfaaa153c79ca6de7899 e08261c2daf2ccd8e16991718c78df419a828080 b5c9c6aa784f4d6864db448c2828ce7f6ddecb38\u001f1700000600\u001fJacob\u001fMerge branches o1, o2 and o3\u001e\nb5c9c6aa784f4d6864db448c2828ce7f6ddecb38\u001f33be367f361cc03d4a89fea6ec09ff08f5782f56\u001f1700000540\u001fJacob\u001fo3 work\u001e\ne08261c2daf2ccd8e16991718c78df419a828080\u001f33be367f361cc03d4a89fea6ec09ff08f5782f56\u001f1700000480\u001fJacob\u001fo2 work\u001e\n055b36c9132af2494e3adfaaa153c79ca6de7899\u001f33be367f361cc03d4a89fea6ec09ff08f5782f56\u001f1700000420\u001fJacob\u001fo1 work\u001e\n33be367f361cc03d4a89fea6ec09ff08f5782f56\u001f30a0bcb493c3b42354615a5e0cf55d953ce91b7f 471685a03f6d8737b3befad71d7f17f070569a28\u001f1700000360\u001fJacob\u001fMerge branch 'feature'\u001e\n471685a03f6d8737b3befad71d7f17f070569a28\u001fe1af6e3acfc22e498ead62f20345cfab49cecff0\u001f1700000240\u001fJacob\u001ffeat: f\u001e\ne1af6e3acfc22e498ead62f20345cfab49cecff0\u001fc765a77127effb2798f648e8966af12212faf902\u001f1700000180\u001fJacob\u001ffeat: four\u001e\n30a0bcb493c3b42354615a5e0cf55d953ce91b7f\u001fc765a77127effb2798f648e8966af12212faf902\u001f1700000300\u001fJacob\u001fmain: z\u001e\nc765a77127effb2798f648e8966af12212faf902\u001f\u001f1700000060\u001fJacob\u001finit\u001e\n",
  "refs": "c765a77127effb2798f648e8966af12212faf902\u0000\u0000refs/heads/behind-local\n9cd9a73c797e2474365cddc9d80c45b611c46701\u0000\u0000refs/heads/feature\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/heads/gone-local\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/heads/gone-wt\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/heads/jacob/wt\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/heads/locked-branch\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/heads/main\n055b36c9132af2494e3adfaaa153c79ca6de7899\u0000\u0000refs/heads/o1\ne08261c2daf2ccd8e16991718c78df419a828080\u0000\u0000refs/heads/o2\nb5c9c6aa784f4d6864db448c2828ce7f6ddecb38\u0000\u0000refs/heads/o3\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/heads/登录\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/remotes/origin/HEAD\n471685a03f6d8737b3befad71d7f17f070569a28\u0000\u0000refs/remotes/origin/feature\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/remotes/origin/main\n055b36c9132af2494e3adfaaa153c79ca6de7899\u0000\u0000refs/remotes/origin/o1\ne08261c2daf2ccd8e16991718c78df419a828080\u0000\u0000refs/remotes/origin/o2\nb5c9c6aa784f4d6864db448c2828ce7f6ddecb38\u0000\u0000refs/remotes/origin/o3\nc765a77127effb2798f648e8966af12212faf902\u0000\u0000refs/tags/light\n622ad8a4ec339d2ce929d682bca9cb3ae10e94f0\u0000c765a77127effb2798f648e8966af12212faf902\u0000refs/tags/v1.0\n",
  "origin-head": "refs/remotes/origin/main\n",
}

/** `c('b', 'a')` = commit b with parent a. */
const c = (hash: string, ...parents: string[]): GraphCommitInput => ({ hash, parents })

/** Deterministic pseudo-random DAG in topo order (children before parents), as lanes.test.ts builds it. */
function randomHistory(n: number, start: number): GraphCommitInput[] {
  let seed = start
  const rand = () => (seed = (seed * 1103515245 + 12345) % 2 ** 31) / 2 ** 31
  const commits: GraphCommitInput[] = []
  for (let i = 0; i < n; i++) {
    const parents: string[] = []
    if (i < n - 1) {
      parents.push(`c${i + 1 + Math.floor(rand() * Math.min(5, n - i - 1))}`)
      if (rand() < 0.25 && i < n - 2) {
        const extra = `c${i + 1 + Math.floor(rand() * Math.min(20, n - i - 1))}`
        if (!parents.includes(extra)) parents.push(extra)
      }
    }
    commits.push(c(`c${i}`, ...parents))
  }
  return commits
}

const INCREMENTAL = [c('M2', 'M1', 'h2'), c('h2', 'h1'), c('M1', 'm0', 's1'), c('h1', 'm0'), c('s1', 'm0'), c('m0', 'root'), c('t', 'root'), c('root')]

const tenBranches: GraphCommitInput[] = []
for (let i = 0; i < 10; i++) tenBranches.push(c(`f${i}`, `m${i}`), c(`m${i}`, `m${i + 1}`))
tenBranches.push(c('m10'))

const CASES: Array<[string, GraphCommitInput[], string | null]> = [
  ['linear', [c('c', 'b'), c('b', 'a'), c('a')], null],
  ['fork', [c('f1', 'base'), c('m2', 'base'), c('base')], null],
  ['trunk reserved while a branch is newer', [c('f1', 'base'), c('m2', 'base'), c('base')], 'm2'],
  ['merge', [c('M', 'm1', 'f2'), c('f2', 'f1'), c('m1', 'base'), c('f1', 'base'), c('base')], 'M'],
  ['merged parent already expected', [c('t', 'p'), c('M', 'm', 'p'), c('p', 'root'), c('m', 'root'), c('root')], null],
  ['octopus', [c('O', 'a', 'b', 'c'), c('c', 'r'), c('b', 'r'), c('a', 'r'), c('r')], null],
  ['compaction', [c('b', 'b0'), c('a', 'r'), c('m', 'r'), c('r', 'x'), c('b0', 'x'), c('x')], 'm'],
  ['compaction slides a lane left', [c('a', 'r'), c('b', 'b0'), c('m', 'r'), c('r', 'x'), c('b0', 'x'), c('x')], 'm'],
  ['twelve parallel branches', [...Array.from({ length: 12 }, (_, i) => c(`t${i}`, 'root')), c('root')], null],
  ['ten short-lived branches', tenBranches, 'm0'],
  ['incremental history, whole', INCREMENTAL, 'M2'],
  ['lines left open for later parents', [c('M', 'a', 'b')], null],
  ['random history of 150', randomHistory(150, 7), 'c0'],
  ['random history of 60, other seed', randomHistory(60, 99), null],
  ['trunk merged in from above its tip', [c('f', 'x', 'T'), c('T', 'x'), c('x')], 'T'],
  ['duplicate parent', [c('d', 'p', 'p'), c('p')], null],
  ['parent that is the commit itself', [c('s', 's'), c('s')], null],
  ['trunk never shows up', [c('a', 'b'), c('b')], 'missing'],
  ['empty', [], 'x'],
  ['colours cycle past five', Array.from({ length: 8 }, (_, i) => c(`b${i}`)), null],
  ['empty trunk name', [c('a')], '']
]

/** A state as a caller could hand it in: gaps, a colour past the cycle. */
const STATES: Array<[string, GraphCommitInput[], LaneState]> = [
  ['state with a gap', [c('y', 'z'), c('x', 'z'), c('z')], { lanes: [{ hash: 'x', color: 2 }, null, { hash: 'y', color: 3 }], reserved: false, nextColor: 4 }],
  ['reserved trunk with other lanes', [c('a', 'T'), c('T')], { lanes: [{ hash: 'T', color: 0 }, { hash: 'a', color: 5 }], reserved: true, nextColor: 5 }],
  ['next colour 5 wraps to 1', [c('q', 'r', 's')], { lanes: [], reserved: false, nextColor: 5 }]
]

function compute() {
  const real = parseLog(CAPTURED['log-all']!).map((commit) => ({ hash: commit.hash, parents: commit.parents }))
  const realTrunk = pickTrunk(parseRefs(CAPTURED['refs']!), CAPTURED['origin-head']!.trim())?.hash ?? null
  const cases = [...CASES, ['log-all, trunk from pickTrunk', real, realTrunk] as [string, GraphCommitInput[], string | null], ['log-all without a trunk', real, null] as [string, GraphCommitInput[], string | null]]
  const layout = cases.map(([name, commits, trunk]) => {
    const state = initialLaneState(trunk)
    return { name, commits, state, out: layoutRows(commits, state) }
  })
  const states = STATES.map(([name, commits, state]) => ({ name, commits, state, out: layoutRows(commits, state) }))
  // Two pages from where the first one stopped: the second page starts from the first page's state.
  const pages: Array<{ name: string; commits: GraphCommitInput[]; state: LaneState; out: ReturnType<typeof layoutRows> }> = []
  for (const [name, commits, trunk] of [['incremental', INCREMENTAL, 'M2'], ['log-all', real, realTrunk]] as const) {
    for (const split of name === 'incremental' ? [0, 1, 3, 5, 8] : [4, 13]) {
      const first = layoutRows(commits.slice(0, split), initialLaneState(trunk))
      pages.push({ name: `${name}, page 2 from ${split}`, commits: commits.slice(split), state: first.state, out: layoutRows(commits.slice(split), first.state) })
    }
  }
  return {
    LANE_COLORS,
    initialLaneState: ['m', '', null, undefined].map((trunk) => ({ trunk: trunk ?? null, out: initialLaneState(trunk) })),
    layoutRows: [...layout, ...states, ...pages]
  }
}

describe('git-graph/lanes vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/git-lanes.json is what the TS computes', () => {
    const now = JSON.stringify(withoutRepeatedCases(compute()), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
