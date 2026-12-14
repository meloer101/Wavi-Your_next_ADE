// Wavi's icons (PRD v1.322): the desktop draws the SF Symbols named in shared/symbols.ts, rendered by the system and
// handed over by the preload. Every icon comes from here, so the set is swapped in one place. Each symbol is one alpha
// mask in a hidden <svg> at the end of each window's body; an icon is a rectangle in the colour of the text around it seen through
// that mask. Call sites pass `size={16}` (CLAUDE.md): the symbol is drawn at 13pt in a 16 box and may overhang it, as
// the design's Symbol slot does.
import type { ComponentType, SVGProps } from 'react'
import type { SymbolImages, SymbolName } from '@shared/symbols'

export type IconProps = Omit<SVGProps<SVGSVGElement>, 'ref' | 'children' | 'strokeWidth'> & { size?: number }
/** Any icon from this module (a tool row's, a menu item's, a nav entry's). */
export type IconComponent = ComponentType<IconProps>

const SVG_NS = 'http://www.w3.org/2000/svg'
/** The icon's own box, and the mask's: wide enough for the widest symbol (21pt) around the box's centre. */
const BOX = 16
const BLEED = { x: -4, y: -4, width: 24, height: 24 }

const maskId = (name: SymbolName): string => `sf-${name}`

const images = typeof window === 'undefined' ? undefined : window.tr?.app?.symbols

/** Puts the masks into a window's document: `url(#…)` only finds them in the document the icon is in. */
export function mountIconMasks(document: Document): void {
  if (!images) return
  const sprite = document.createElementNS(SVG_NS, 'svg')
  sprite.setAttribute('aria-hidden', 'true')
  // Not display:none, under which Chromium drops the masks.
  sprite.setAttribute('style', 'position:absolute;width:0;height:0;overflow:hidden')
  for (const [name, image] of Object.entries(images) as [SymbolName, NonNullable<SymbolImages[SymbolName]>][]) {
    const mask = document.createElementNS(SVG_NS, 'mask')
    mask.id = maskId(name)
    mask.setAttribute('maskUnits', 'userSpaceOnUse')
    for (const [key, value] of Object.entries(BLEED)) mask.setAttribute(key, String(value))
    mask.style.maskType = 'alpha'
    const picture = document.createElementNS(SVG_NS, 'image')
    picture.setAttribute('href', image.url)
    picture.setAttribute('x', String((BOX - image.width) / 2))
    picture.setAttribute('y', String((BOX - image.height) / 2))
    picture.setAttribute('width', String(image.width))
    picture.setAttribute('height', String(image.height))
    mask.appendChild(picture)
    sprite.appendChild(mask)
  }
  document.body.appendChild(sprite)
}

if (typeof document !== 'undefined') mountIconMasks(document)

function icon(name: SymbolName): IconComponent {
  const Icon = ({ size = 24, ...props }: IconProps) => (
    <svg xmlns={SVG_NS} width={size} height={size} viewBox={`0 0 ${BOX} ${BOX}`} overflow="visible" data-symbol={name} {...props}>
      <rect {...BLEED} fill="currentColor" stroke="none" mask={`url(#${maskId(name)})`} />
    </svg>
  )
  Icon.displayName = name
  return Icon
}

export const AlertCircle = icon('AlertCircle')
export const AlertTriangleFill = icon('AlertTriangleFill')
export const Archive = icon('Archive')
export const ArrowsCircle = icon('ArrowsCircle')
export const ArchiveRestore = icon('ArchiveRestore')
export const ArrowDown = icon('ArrowDown')
export const ArrowLeft = icon('ArrowLeft')
export const ArrowRight = icon('ArrowRight')
export const ArrowUp = icon('ArrowUp')
export const AtSign = icon('AtSign')
export const Bold = icon('Bold')
export const BookOpen = icon('BookOpen')
export const Bot = icon('Bot')
export const Contrast = icon('Contrast')
export const Cpu = icon('Cpu')
export const Brain = icon('Brain')
export const CaseSensitive = icon('CaseSensitive')
export const Check = icon('Check')
export const CheckCircleFill = icon('CheckCircleFill')
export const ChevronDown = icon('ChevronDown')
export const ChevronLeft = icon('ChevronLeft')
export const ChevronRight = icon('ChevronRight')
export const ChevronUp = icon('ChevronUp')
export const ChevronsUpDown = icon('ChevronsUpDown')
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
export const Compass = icon('Compass')
export const Compose = icon('Compose')
export const Copy = icon('Copy')
export const Cursor = icon('Cursor')
export const CursorSelect = icon('CursorSelect')
export const Ellipsis = icon('Ellipsis')
export const ExclamationCircleFill = icon('ExclamationCircleFill')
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
export const Gear = icon('Gear')
export const GitBranch = icon('GitBranch')
export const GitCommitHorizontal = icon('GitCommitHorizontal')
export const GitFork = icon('GitFork')
export const GitMerge = icon('GitMerge')
export const GitPullRequest = icon('GitPullRequest')
export const GitPullRequestDraft = icon('GitPullRequestDraft')
export const Globe = icon('Globe')
export const Image = icon('Image')
export const Inbox = icon('Inbox')
export const Italic = icon('Italic')
export const LayoutGrid = icon('LayoutGrid')
export const LayoutList = icon('LayoutList')
export const List = icon('List')
export const ListOrdered = icon('ListOrdered')
export const ListTodo = icon('ListTodo')
export const MacWindowPlus = icon('MacWindowPlus')
export const MessageSquare = icon('MessageSquare')
export const Minus = icon('Minus')
export const OctagonAlert = icon('OctagonAlert')
export const PanelLeft = icon('PanelLeft')
export const PanelRight = icon('PanelRight')
export const Paperclip = icon('Paperclip')
export const Pencil = icon('Pencil')
export const PencilRectangle = icon('PencilRectangle')
export const PersonFill = icon('PersonFill')
export const Play = icon('Play')
export const Plus = icon('Plus')
export const Progress = icon('Progress')
export const Rectangle = icon('Rectangle')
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
export const Team = icon('Team')
export const Workflow = icon('Workflow')
export const Wrench = icon('Wrench')
export const X = icon('X')
export const XCircleFill = icon('XCircleFill')
export const Zap = icon('Zap')
export const ZapOutline = icon('ZapOutline')
