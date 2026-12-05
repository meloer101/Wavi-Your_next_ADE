import { useId } from 'react'
import { SquareTerminal } from './icons'
import { agentName } from '@shared/agents'
import type { AgentKind } from '@shared/types'
import { AGENT_ICON_SVG } from '@shared/agent-icon-svg'
import styles from './AgentIcon.module.css'

interface Props {
  kind: AgentKind
  /** Square edge in px. 16 is the smallest: below it the chrome highlight is lost (PRD v1.277). 20 and larger are fine. */
  size?: number
  /** From the caller's CSS module: margins that keep the text around the mark where it is (PRD v1.277). */
  className?: string
}

/**
 * Chrome plating for a mark in a 24 × 24 viewBox: a slanted silver gradient for the face, then specular and diffuse
 * lighting from the top left on a blurred copy of its outline, and a small drop shadow. Same in both themes.
 */
function chromeDefs(id: string): string {
  return (
    `<defs><linearGradient id="${id}f" gradientUnits="userSpaceOnUse" x1="4" y1="0" x2="20" y2="24">` +
    '<stop offset="0" stop-color="#ffffff"/><stop offset=".26" stop-color="#d4d7dc"/><stop offset=".44" stop-color="#7b7f86"/>' +
    '<stop offset=".5" stop-color="#34363b"/><stop offset=".58" stop-color="#9ea2a9"/><stop offset=".76" stop-color="#f1f2f4"/>' +
    '<stop offset="1" stop-color="#8a8e95"/></linearGradient>' +
    `<filter id="${id}c" x="-25%" y="-25%" width="150%" height="150%" color-interpolation-filters="sRGB">` +
    '<feGaussianBlur in="SourceAlpha" stdDeviation="0.6" result="b"/>' +
    '<feSpecularLighting in="b" surfaceScale="5" specularConstant="1.15" specularExponent="24" lighting-color="#fff" result="s"><feDistantLight azimuth="235" elevation="40"/></feSpecularLighting>' +
    '<feComposite in="s" in2="SourceAlpha" operator="in" result="sIn"/>' +
    '<feDiffuseLighting in="b" surfaceScale="5" diffuseConstant="1.05" lighting-color="#fff" result="d"><feDistantLight azimuth="235" elevation="58"/></feDiffuseLighting>' +
    '<feComposite in="d" in2="SourceAlpha" operator="in" result="dIn"/>' +
    '<feBlend in="SourceGraphic" in2="dIn" mode="multiply" result="lit"/>' +
    '<feComposite in="sIn" in2="lit" operator="arithmetic" k2="0.85" k3="1" result="shine"/>' +
    '<feGaussianBlur in="SourceAlpha" stdDeviation="0.55" result="sh"/><feOffset in="sh" dy="0.6" result="sho"/>' +
    '<feFlood flood-color="#000" flood-opacity="0.3"/><feComposite in2="sho" operator="in" result="shadow"/>' +
    '<feMerge><feMergeNode in="shadow"/><feMergeNode in="shine"/></feMerge></filter></defs>'
  )
}

/** The pack's mark (`<svg fill="currentColor" …>paths</svg>`) with its paths drawn in chrome. */
function chromeMark(svg: string, id: string): string {
  return svg.replace(
    /^(<svg[^>]*>)([\s\S]*)<\/svg>$/,
    (_, open: string, inner: string) =>
      `${open.replace('fill="currentColor"', '')}${chromeDefs(id)}<g filter="url(#${id}c)" fill="url(#${id}f)">${inner}</g></svg>`
  )
}

/** The first letter, for CLIs with no logo to bundle, in the same chrome. */
function chromeLetter(letter: string, id: string): string {
  const text = letter.replace(/[^A-Za-z0-9]/g, '')
  return (
    `<svg viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg">${chromeDefs(id)}` +
    `<text x="12" y="21" text-anchor="middle" font-size="25" font-weight="800" filter="url(#${id}c)" fill="url(#${id}f)">${text}</text></svg>`
  )
}

/**
 * The mark of the agent that runs in a session, chrome-plated (PRD v1.273, replaces the black-and-white marks of 34K):
 * the CLI's own logo, the first letter for the few CLIs that have no logo to bundle, the terminal glyph for a plain
 * shell. Decorative: the name sits in the row's tooltip.
 */
export function AgentIcon({ kind, size = 16, className = '' }: Props) {
  // Ids for this mark's gradient and filter; useId's punctuation is not valid in url(#…).
  const id = `am${useId().replace(/[^A-Za-z0-9_-]/g, '')}`
  if (kind === 'shell') return <SquareTerminal className={`${styles.shell} ${className}`} size={size} aria-hidden />
  const svg = AGENT_ICON_SVG[kind]
  // The markup is bundled from the MIT icon pack (agent-icon-svg.ts) or a letter of a fixed name, never user input.
  const html = svg === undefined ? chromeLetter(agentName(kind).slice(0, 1), id) : chromeMark(svg, id)
  return <span className={`${styles.mark} ${className}`} style={{ width: size, height: size }} aria-hidden dangerouslySetInnerHTML={{ __html: html }} />
}
