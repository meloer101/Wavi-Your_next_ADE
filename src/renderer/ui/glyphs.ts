// The glyph behind each of the iPhone app's icons (PRD v1.289): Hugeicons stroke-rounded (@hugeicons/core-free-icons,
// MIT), rendered into ios/ by src/main/remote/phone-assets.test.ts. The desktop draws SF Symbols instead (shared/symbols.ts,
// PRD v1.322). Keys are the shape the app means (Check, ChevronDown, Trash2); Hugeicons' own lucide-style names are not
// always that shape (its ArrowDown is a chevron), so every key names its glyph explicitly.
import {
  Alert02Icon,
  ArrowDown01Icon,
  ArrowLeft01Icon,
  ArrowLeft02Icon,
  ArrowRight01Icon,
  ArrowRight02Icon,
  ArrowUp02Icon,
  Brain02Icon,
  BubbleChatIcon,
  Camera01Icon,
  Cancel01Icon,
  CheckListIcon,
  CheckmarkSquare02Icon,
  CircleDotIcon,
  CircleIcon,
  CommandLineIcon,
  Copy01Icon,
  Delete02Icon,
  File01Icon,
  File02Icon,
  FileAddIcon,
  FolderSearch01Icon,
  GitBranchIcon,
  GitPullRequestDraftIcon,
  GitPullRequestIcon,
  Globe02Icon,
  Image01Icon,
  LayoutListIcon,
  LinkSquare02Icon,
  MagicWand01Icon,
  PencilEdit02Icon,
  PlusSignIcon,
  Robot01Icon,
  Search01Icon,
  SmartPhone01Icon,
  SquareIcon,
  SquareTerminalIcon,
  StopIcon,
  TaskEdit01Icon,
  Tick02Icon,
  ToggleOnIcon,
  UserIcon,
  Wrench01Icon
} from '@hugeicons/core-free-icons'

/** Hugeicons' data: each element is a tag and its attributes (`fill="currentColor"` where the shape is solid). */
type IconData = readonly (readonly [string, Readonly<Record<string, string | number>>])[]

export const GLYPHS = {
  ArrowLeft: ArrowLeft02Icon,
  ArrowRight: ArrowRight02Icon,
  ArrowUp: ArrowUp02Icon,
  Bot: Robot01Icon,
  Brain: Brain02Icon,
  Check: Tick02Icon,
  ChevronDown: ArrowDown01Icon,
  ChevronLeft: ArrowLeft01Icon,
  ChevronRight: ArrowRight01Icon,
  Circle: CircleIcon,
  CircleDot: CircleDotIcon,
  ClipboardList: TaskEdit01Icon,
  Copy: Copy01Icon,
  ExternalLink: LinkSquare02Icon,
  File: File01Icon,
  FilePlus: FileAddIcon,
  FileText: File02Icon,
  FolderSearch: FolderSearch01Icon,
  GitBranch: GitBranchIcon,
  GitPullRequest: GitPullRequestIcon,
  GitPullRequestDraft: GitPullRequestDraftIcon,
  Globe: Globe02Icon,
  LayoutList: LayoutListIcon,
  ListTodo: CheckListIcon,
  MessageSquare: BubbleChatIcon,
  Pencil: PencilEdit02Icon,
  Plus: PlusSignIcon,
  Search: Search01Icon,
  Smartphone: SmartPhone01Icon,
  Sparkles: MagicWand01Icon,
  Square: StopIcon,
  SquareTerminal: SquareTerminalIcon,
  Terminal: CommandLineIcon,
  ToggleLeft: ToggleOnIcon,
  Trash2: Delete02Icon,
  Wrench: Wrench01Icon,
  X: Cancel01Icon,
  Camera: Camera01Icon,
  Image: Image01Icon,
  SquareCheck: CheckmarkSquare02Icon,
  SquareOutline: SquareIcon,
  TriangleAlert: Alert02Icon,
  UserRound: UserIcon,
} as const satisfies Record<string, IconData>

export type GlyphName = keyof typeof GLYPHS

export const GLYPH_VIEW_BOX = '0 0 24 24'
/** Hugeicons draws at 1.5; Wavi's icons are 2 (PRD v1.290). */
export const GLYPH_STROKE_WIDTH = 2

export type GlyphElement = { tag: 'path' | 'circle' | 'rect' | 'ellipse' | 'line' | 'polygon' | 'polyline'; attrs: Record<string, string> }

const KINDS = new Set(['path', 'circle', 'rect', 'ellipse', 'line', 'polygon', 'polyline'])

/**
 * The SVG children of a glyph, ready for an `<svg viewBox={GLYPH_VIEW_BOX} fill="none" stroke="currentColor"
 * strokeWidth={GLYPH_STROKE_WIDTH} strokeLinecap="round" strokeLinejoin="round">`: React keys and per-element stroke
 * widths are dropped so the one width wins.
 */
export function glyphElements(name: GlyphName): GlyphElement[] {
  return (GLYPHS[name] as IconData).map(([tag, raw]) => {
    if (!KINDS.has(tag)) throw new Error(`glyph ${name} has an element of kind ${tag}`)
    const attrs: Record<string, string> = {}
    for (const [key, value] of Object.entries(raw)) if (key !== 'key' && key !== 'strokeWidth') attrs[key] = String(value)
    return { tag: tag as GlyphElement['tag'], attrs }
  })
}
