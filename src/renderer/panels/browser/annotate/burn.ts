// 标注: the screenshot with the numbered frames burned in, as PNG bytes. The same black and white frames and dots as
// the overlay (Figma 132A–132D), drawn at the screenshot's own scale (device pixels per CSS px).
import { MAX_ANNOTATED_PNG_BYTES } from '@shared/browser'
import { dotPosition, type Annotation } from './model'

const BLACK = '#0a0a0a'
const WHITE = '#ffffff'

function loadImage(src: string): Promise<HTMLImageElement> {
  return new Promise((resolve, reject) => {
    const image = new Image()
    image.onload = () => resolve(image)
    image.onerror = () => reject(new Error('The page screenshot could not be read.'))
    image.src = src
  })
}

/** `cssWidth`: the width in CSS px the page had when it was captured, to know the screenshot's scale. */
export async function burnAnnotations(snapshot: string, cssWidth: number, items: readonly Annotation[]): Promise<Uint8Array> {
  const image = await loadImage(snapshot)
  const scale = cssWidth > 0 ? image.naturalWidth / cssWidth : 1
  const canvas = document.createElement('canvas')
  canvas.width = image.naturalWidth
  canvas.height = image.naturalHeight
  const ctx = canvas.getContext('2d')
  if (!ctx) throw new Error('The screenshot could not be drawn.')
  ctx.drawImage(image, 0, 0)
  items.forEach((a, i) => {
    const x = a.box.x * scale
    const y = a.box.y * scale
    const w = a.box.width * scale
    const h = a.box.height * scale
    const r = 4 * scale
    const path = () => {
      ctx.beginPath()
      ctx.roundRect(x, y, w, h, r)
    }
    ctx.setLineDash([])
    path()
    ctx.fillStyle = 'rgba(10, 10, 10, 0.06)'
    ctx.fill()
    // White outer line, black inner line (the double line of the overlay).
    ctx.lineWidth = 3 * scale
    ctx.strokeStyle = WHITE
    path()
    ctx.stroke()
    ctx.lineWidth = 1.5 * scale
    ctx.strokeStyle = BLACK
    ctx.setLineDash(a.kind === 'region' ? [5 * scale, 3 * scale] : [])
    path()
    ctx.stroke()
    ctx.setLineDash([])
    // The number: a black dot at the frame's top-left corner.
    const d = 10 * scale
    const dot = dotPosition(a.box)
    const cx = (dot.left + 10) * scale
    const cy = (dot.top + 10) * scale
    ctx.beginPath()
    ctx.arc(cx, cy, d, 0, Math.PI * 2)
    ctx.fillStyle = BLACK
    ctx.fill()
    ctx.lineWidth = 1.5 * scale
    ctx.strokeStyle = WHITE
    ctx.stroke()
    ctx.fillStyle = WHITE
    ctx.font = `600 ${11 * scale}px -apple-system, BlinkMacSystemFont, sans-serif`
    ctx.textAlign = 'center'
    ctx.textBaseline = 'middle'
    ctx.fillText(String(i + 1), cx, cy + 0.5 * scale)
  })
  const blob = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, 'image/png'))
  if (!blob) throw new Error('The screenshot could not be saved.')
  if (blob.size > MAX_ANNOTATED_PNG_BYTES) throw new Error('The screenshot is too large to send.')
  return new Uint8Array(await blob.arrayBuffer())
}
