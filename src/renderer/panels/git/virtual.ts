// The viewport of a windowed list (the commit graph): which part of it is on screen.
import { useLayoutEffect, useState, type RefObject } from 'react'

/** The scroller's scroll position and height, kept current on scroll and resize. */
export function useViewport(scroller: RefObject<HTMLElement | null>, ready: boolean): { top: number; height: number } {
  const [viewport, setViewport] = useState({ top: 0, height: 0 })
  useLayoutEffect(() => {
    const element = scroller.current
    if (!element) return
    const measure = () => setViewport({ top: element.scrollTop, height: element.clientHeight })
    measure()
    const observer = new ResizeObserver(measure)
    observer.observe(element)
    element.addEventListener('scroll', measure, { passive: true })
    return () => {
      observer.disconnect()
      element.removeEventListener('scroll', measure)
    }
  }, [scroller, ready])
  return viewport
}
