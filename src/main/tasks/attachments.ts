// The files a card was pasted with (PRD F9 v1.275): main copies each into the card's own folder,
// `<userData>/task-attachments/<taskId>/`, and the card keeps the copies' paths, so the original may go. A removed
// card's folder stays while its delete can be undone and goes at the next start. No Electron imports: unit-tested.
import { constants, readdirSync, rmSync } from 'node:fs'
import { copyFile, mkdir, stat } from 'node:fs/promises'
import { basename, dirname, extname, isAbsolute, join, resolve } from 'node:path'
import { TASK_LIMITS } from '@shared/task-board'

export const attachmentsRoot = (userData: string): string => join(userData, 'task-attachments')

/** Whether `dir` is one card's folder: directly under the root. What a leader's `--add-dir` may name. */
export const isCardFolder = (userData: string, dir: string): boolean => isAbsolute(dir) && resolve(dir) === dir && dirname(dir) === attachmentsRoot(userData)

/** `name`, or `name-2`, `name-3` … before its extension while taken (the disk is case-insensitive). */
function freeName(name: string, taken: Set<string>): string {
  const extension = extname(name)
  const stem = name.slice(0, name.length - extension.length)
  let free = name
  for (let n = 2; taken.has(free.toLowerCase()); n++) free = `${stem}-${n}${extension}`
  taken.add(free.toLowerCase())
  return free
}

export class TaskAttachments {
  constructor(private readonly root: string) {}

  /** A card id is main's own UUID; anything else (an undone card's id comes from the page) names no folder. */
  private folder(taskId: string): string | null {
    return /^[A-Za-z0-9_-]{1,128}$/.test(taskId) ? join(this.root, taskId) : null
  }

  /**
   * Copies the files into the card's folder and returns the copies, in order; null, with nothing left behind, when one
   * is not an absolute path to a regular file of at most 20 MB or cannot be copied.
   */
  async copy(taskId: string, paths: readonly string[]): Promise<string[] | null> {
    const folder = this.folder(taskId)
    if (!folder || paths.length > TASK_LIMITS.attachments) return null
    try {
      for (const path of paths) {
        if (!isAbsolute(path)) return null
        const found = await stat(path)
        if (!found.isFile() || found.size > TASK_LIMITS.attachmentBytes) return null
      }
      await mkdir(folder, { recursive: true })
      const taken = new Set<string>()
      const copies: string[] = []
      for (const path of paths) {
        const copy = join(folder, freeName(basename(path), taken))
        // A clone where the disk can (APFS), a full copy elsewhere (another volume): off the main thread either way.
        await copyFile(path, copy, constants.COPYFILE_FICLONE)
        copies.push(copy)
      }
      return copies
    } catch (error) {
      console.error('[tasks] could not copy the attachments', error)
      this.discard(taskId)
      return null
    }
  }

  /** Whether `path` is a file directly in the card's folder. */
  owns(taskId: string, path: string): boolean {
    const folder = this.folder(taskId)
    return folder !== null && resolve(path) === path && dirname(path) === folder
  }

  discard(taskId: string): void {
    const folder = this.folder(taskId)
    if (!folder) return
    try {
      rmSync(folder, { recursive: true, force: true })
    } catch (error) {
      console.error('[tasks] could not remove an attachment folder', error)
    }
  }

  /** Removes the folders of cards that no longer exist. */
  collect(keep: ReadonlySet<string>): void {
    let folders: string[]
    try {
      folders = readdirSync(this.root, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? [e.name] : []))
    } catch {
      return
    }
    for (const id of folders) if (!keep.has(id)) this.discard(id)
  }
}
