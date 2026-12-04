// The page's client script (loaded by components/Home.astro). The entrances always run. The drawings (the larger part of the
// script) load only when the visitor has not asked for reduced motion; otherwise each section keeps its still image.
import { enter } from './entrances'

enter()
const reduced = matchMedia('(prefers-reduced-motion: reduce)').matches
if (!reduced) void import('./stages').then((m) => m.initStages())
