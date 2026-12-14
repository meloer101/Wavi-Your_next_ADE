import { nativeImage } from 'electron'
import { OLDER_NAMES, SYMBOLS, type SymbolImages, type SymbolName } from '@shared/symbols'

// Rendered at twice the drawn size, so icons stay sharp at every size the app uses (up to 32). The system hands back
// two pixels per point asked for, hence a quarter of the pixel size below.
const POINT_SIZE = 26

let cached: SymbolImages | undefined

const systemSymbol = (name: string) => nativeImage.createFromNamedImage(name, { pointSize: POINT_SIZE, weight: 'medium' })

/** Every icon of the desktop as the system draws it; empty outside macOS. */
export function symbolImages(): SymbolImages {
  if (cached) return cached
  cached = {}
  if (process.platform !== 'darwin') return cached
  for (const [key, name] of Object.entries(SYMBOLS) as [SymbolName, string][]) {
    let image = systemSymbol(name)
    const older = OLDER_NAMES[name]
    if (image.isEmpty() && older) image = systemSymbol(older)
    if (image.isEmpty()) {
      console.warn('[main] no system symbol', name)
      continue
    }
    const { width, height } = image.getSize()
    cached[key] = { url: image.toDataURL(), width: width / 4, height: height / 4 }
  }
  return cached
}
