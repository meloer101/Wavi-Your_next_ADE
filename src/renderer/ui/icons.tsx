// Wavi's icons (PRD v1.289): every icon the renderer draws comes from here, drawn from the glyphs chosen in
// ui/glyphs.ts, so the set is swapped in one place. Lint keeps @hugeicons/* out of every other file. Icons take the
// colour of the text around them; call sites pass `size={16}` (CLAUDE.md).
import type { ComponentType, SVGProps } from 'react'
import { GLYPH_STROKE_WIDTH, GLYPH_VIEW_BOX, glyphElements, type GlyphName } from './glyphs'

/** No `strokeWidth`: every icon draws at the one width in ui/glyphs.ts. */
export type IconProps = Omit<SVGProps<SVGSVGElement>, 'ref' | 'children' | 'strokeWidth'> & { size?: number }
/** Any icon from this module (a tool row's, a menu item's, a nav entry's). */
export type IconComponent = ComponentType<IconProps>

function icon(name: GlyphName): IconComponent {
  const elements = glyphElements(name).map(({ tag: Tag, attrs }, i) => <Tag key={i} {...attrs} />)
  const Icon = ({ size = 24, ...props }: IconProps) => (
    <svg
      xmlns="http://www.w3.org/2000/svg"
      width={size}
      height={size}
      viewBox={GLYPH_VIEW_BOX}
      fill="none"
      stroke="currentColor"
      strokeWidth={GLYPH_STROKE_WIDTH}
      strokeLinecap="round"
      strokeLinejoin="round"
      {...props}
    >
      {elements}
    </svg>
  )
  Icon.displayName = name
  return Icon
}

export const AlertCircle = icon('AlertCircle')
export const ArchiveRestore = icon('ArchiveRestore')
export const ArrowDown = icon('ArrowDown')
export const ArrowLeft = icon('ArrowLeft')
export const ArrowRight = icon('ArrowRight')
export const ArrowUp = icon('ArrowUp')
export const AtSign = icon('AtSign')
export const Bold = icon('Bold')
export const BookOpen = icon('BookOpen')
export const Bot = icon('Bot')
export const Brain = icon('Brain')
export const CaseSensitive = icon('CaseSensitive')
export const Check = icon('Check')
export const ChevronDown = icon('ChevronDown')
export const ChevronLeft = icon('ChevronLeft')
export const ChevronRight = icon('ChevronRight')
export const ChevronsUpDown = icon('ChevronsUpDown')
export const ChevronUp = icon('ChevronUp')
export const Circle = icon('Circle')
export const CircleArrowUp = icon('CircleArrowUp')
export const CircleDashed = icon('CircleDashed')
export const CircleDot = icon('CircleDot')
export const CircleHelp = icon('CircleHelp')
export const CircleX = icon('CircleX')
export const ClipboardList = icon('ClipboardList')
export const Clock = icon('Clock')
export const Code = icon('Code')
export const Columns2 = icon('Columns2')
export const Command = icon('Command')
export const Copy = icon('Copy')
export const Ellipsis = icon('Ellipsis')
export const ExternalLink = icon('ExternalLink')
export const File = icon('File')
export const FileCode = icon('FileCode')
export const FilePlus = icon('FilePlus')
export const FileText = icon('FileText')
export const Folder = icon('Folder')
export const FolderOpen = icon('FolderOpen')
export const FolderPlus = icon('FolderPlus')
export const FolderSearch = icon('FolderSearch')
export const Gauge = icon('Gauge')
export const GitBranch = icon('GitBranch')
export const GitCommitHorizontal = icon('GitCommitHorizontal')
export const GitFork = icon('GitFork')
export const GitMerge = icon('GitMerge')
export const GitPullRequest = icon('GitPullRequest')
export const GitPullRequestDraft = icon('GitPullRequestDraft')
export const Cursor = icon('Cursor')
export const CursorSelect = icon('CursorSelect')
export const Globe = icon('Globe')
export const Image = icon('Image')
export const Inbox = icon('Inbox')
export const Italic = icon('Italic')
export const LayoutList = icon('LayoutList')
export const LayoutGrid = icon('LayoutGrid')
export const Gear = icon('Gear')
export const Compose = icon('Compose')
export const List = icon('List')
export const ListOrdered = icon('ListOrdered')
export const ListTodo = icon('ListTodo')
export const ListTree = icon('ListTree')
export const MessageSquare = icon('MessageSquare')
export const Minus = icon('Minus')
export const OctagonAlert = icon('OctagonAlert')
export const Palette = icon('Palette')
export const PanelLeft = icon('PanelLeft')
export const PanelRight = icon('PanelRight')
export const Paperclip = icon('Paperclip')
export const Pencil = icon('Pencil')
export const Play = icon('Play')
export const Plus = icon('Plus')
export const RefreshCw = icon('RefreshCw')
export const RotateCw = icon('RotateCw')
export const Search = icon('Search')
export const Shield = icon('Shield')
export const ShieldAlert = icon('ShieldAlert')
export const ShieldCheck = icon('ShieldCheck')
export const Smartphone = icon('Smartphone')
export const Sparkles = icon('Sparkles')
export const Split = icon('Split')
export const Square = icon('Square')
export const SquareCode = icon('SquareCode')
export const SquareOutline = icon('SquareOutline')
export const SquareTerminal = icon('SquareTerminal')
export const Strikethrough = icon('Strikethrough')
export const Terminal = icon('Terminal')
export const TextQuote = icon('TextQuote')
export const ToggleLeft = icon('ToggleLeft')
export const Trash2 = icon('Trash2')
export const Undo2 = icon('Undo2')
export const Users = icon('Users')
export const Workflow = icon('Workflow')
export const Wrench = icon('Wrench')
export const X = icon('X')
export const Zap = icon('Zap')
export const ZapOutline = icon('ZapOutline')
