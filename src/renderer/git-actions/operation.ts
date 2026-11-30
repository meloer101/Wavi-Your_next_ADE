// 继续 / 中止 of a stopped merge, rebase or cherry-pick (PRD F16), with the question a 中止 that would lose work asks.
import { defineMessages, pick } from '@shared/i18n'
import type { ConfirmOptions } from '@shared/lifecycle'
import type { ShipOperation, ShipOperationRequest, ShipOperationResult } from '@shared/ship'
import { oneLine } from '@shared/ship-chain'

const M = defineMessages({
  zh: {
    filesInAll: (count: number) => `等 ${count} 个文件`,
    abortMessage: (kind: string, count: number) => `中止 ${kind} 会丢掉 ${count} 个文件里已解决或改过的内容`,
    abort: '中止',
    cancel: '取消'
  },
  en: {
    filesInAll: (count: number) => `${count} files in all`,
    abortMessage: (kind: string, count: number) => `Aborting the ${kind} loses what was resolved or edited in ${count === 1 ? '1 file' : `${count} files`}`,
    abort: 'Abort',
    cancel: 'Cancel'
  }
})

/** Files a confirmation names before the rest are counted. */
const CONFIRM_FILES = 8
/** What main accepts as a confirmation's detail (src/main/confirm-spec.ts). */
const CONFIRM_DETAIL_MAX = 500

/** 中止 of a rebase or cherry-pick that would lose these files' resolutions or edits: the native confirmation. Names
 *  come from git: one line each, cut, listed while the detail stays within what main accepts, the rest counted. */
export function abortConfirmation(kind: ShipOperation['kind'], files: readonly string[]): ConfirmOptions {
  const m = pick(M)
  const listed: string[] = []
  for (const file of files.slice(0, CONFIRM_FILES)) {
    const next = [...listed, oneLine(file)]
    const more = next.length < files.length ? `\n${m.filesInAll(files.length)}` : ''
    if (next.join('\n').length + more.length > CONFIRM_DETAIL_MAX) break
    listed.push(next[next.length - 1]!)
  }
  const more = listed.length < files.length ? [m.filesInAll(files.length)] : []
  return {
    message: m.abortMessage(kind, files.length),
    detail: [...listed, ...more].join('\n'),
    confirmLabel: m.abort,
    cancelLabel: m.cancel,
    destructive: true
  }
}

/**
 * 继续 / 中止 in main; a 中止 main refuses with `confirm` is asked about and sent again with `force` and the files the
 * user was shown (main asks again when the abort would now lose another). null: the user kept the operation.
 */
export async function runOperation(
  request: ShipOperationRequest,
  kind: ShipOperation['kind'],
  send: (request: ShipOperationRequest) => Promise<ShipOperationResult>,
  ask: (options: ConfirmOptions) => Promise<boolean>
): Promise<ShipOperationResult | null> {
  let result = await send(request)
  // Asked once per new list: a list that grew while the sheet was open is shown again.
  for (let round = 0; round < 3; round++) {
    if (result.ok || result.reason !== 'confirm' || request.action !== 'abort') return result
    if (!(await ask(abortConfirmation(kind, result.files)))) return null
    result = await send({ ...request, force: true, confirmed: [...result.files] })
  }
  return result
}
