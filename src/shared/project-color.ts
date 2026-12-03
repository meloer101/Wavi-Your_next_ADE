// Project folder colours (PRD F2 v1.270, Figma 126): a palette index per project, drawn with --project-<index + 1>.
import type { Project } from './types'

export const PROJECT_COLOR_COUNT = 8

export const isProjectColor = (value: unknown): value is number =>
  typeof value === 'number' && Number.isInteger(value) && value >= 0 && value < PROJECT_COLOR_COUNT

/** The palette index used by the fewest projects; ties go to the lowest index. */
export function nextProjectColor(projects: readonly Pick<Project, 'color'>[]): number {
  const used = new Array<number>(PROJECT_COLOR_COUNT).fill(0)
  for (const { color } of projects) if (isProjectColor(color)) used[color]! += 1
  return used.indexOf(Math.min(...used))
}

/** Gives every project without a valid colour one, in list order; stored colours are kept and counted first. */
export function withProjectColors(projects: readonly Project[]): Project[] {
  const coloured: Pick<Project, 'color'>[] = projects.filter((p) => isProjectColor(p.color))
  return projects.map((project) => {
    if (isProjectColor(project.color)) return project
    const next = { ...project, color: nextProjectColor(coloured) }
    coloured.push(next)
    return next
  })
}
