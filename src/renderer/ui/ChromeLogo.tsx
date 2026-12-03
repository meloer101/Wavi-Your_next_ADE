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
  const svg = useMemo(() => {
    const box = chromeSvg(letters, id)
    return chromeSvg(letters, id, edgeFor((height * WORD.height) / box.height))
  }, [letters, id, height])
  // The markup is wavi-logo.ts's own constant, not user content. Sized from the viewBox, so its proportions follow it.
  return (
    <svg
      {...rest}
      width={(height * svg.width) / svg.height}
      height={height}
      viewBox={svg.viewBox}
      aria-hidden
      dangerouslySetInnerHTML={{ __html: svg.inner }}
    />
  )
}
