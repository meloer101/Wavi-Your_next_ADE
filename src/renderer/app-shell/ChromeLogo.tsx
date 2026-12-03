// The chrome W or WAVI (wavi-logo.ts) as an inline SVG. Decorative: hidden from assistive tech.
import { useId, useMemo, type SVGProps } from 'react'
import { chromeSvg, edgeFor, WORD } from './wavi-logo'

interface Props extends Omit<SVGProps<SVGSVGElement>, 'viewBox' | 'dangerouslySetInnerHTML'> {
  letters: 'W' | 'WAVI'
  /** The height it is drawn at (px), so the coloured edges stay at least a pixel wide. */
  height: number
}

export function ChromeLogo({ letters, height, ...rest }: Props) {
  const id = `wl${useId().replace(/[^a-zA-Z0-9]/g, '')}`
  const svg = useMemo(() => chromeSvg(letters, id, edgeFor((height * WORD.height) / chromeSvg('W', id).height)), [letters, id, height])
  // The markup is wavi-logo.ts's own constant, not user content.
  return <svg {...rest} viewBox={svg.viewBox} aria-hidden dangerouslySetInnerHTML={{ __html: svg.inner }} />
}
