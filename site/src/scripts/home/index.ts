// The page's client script (loaded by components/Home.astro). The entrances always run. The drawings (the larger part of the
// script) load only when the visitor has not asked for reduced motion; otherwise each section keeps its still image. Turning
// reduced motion on later stops the drawings and brings the stills back; turning it off starts them.
import { enter } from './entrances'

// Base.astro takes the `js` class off again if this mark is missing 2.5 s after load (the script failed to start).
document.documentElement.dataset.entered = '1'
enter()
const query = matchMedia('(prefers-reduced-motion: reduce)')
let stages: Promise<typeof import('./stages')> | null = null
const sync = (): void => {
  if (query.matches && !stages) return // reduced motion from the start: the drawings are never loaded
  stages ??= import('./stages')
  void stages.then((m) => (query.matches ? m.stopStages() : m.initStages()))
}
sync()
query.addEventListener('change', sync)
