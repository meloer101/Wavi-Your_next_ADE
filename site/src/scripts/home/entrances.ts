/* Page-level entrances: headings rise line by line, the copy and stages fade up, section rules draw across, and the hero's W
   comes together. The hidden states are CSS under html.js; a browser without IntersectionObserver shows everything at once. */
export function enter(): void {
  const mark = document.querySelector('.hero-mark')
  requestAnimationFrame(() => requestAnimationFrame(() => mark?.classList.add('in')))
  const targets = [...document.querySelectorAll('.rv, h2.lines, section.band')]
  if (!('IntersectionObserver' in window)) {
    for (const el of targets) el.classList.add('in', 'in-line')
    return
  }
  const io = new IntersectionObserver(
    (entries) => {
      for (const e of entries) {
        if (!e.isIntersecting) continue
        e.target.classList.add('in')
        if (e.target.matches('section')) e.target.classList.add('in-line')
        io.unobserve(e.target)
      }
    },
    { threshold: 0.18, rootMargin: '0px 0px -8% 0px' }
  )
  for (const el of targets) io.observe(el)
}
