import {
  Activity,
  ArrowDownToLine,
  ArrowLeft,
  ArrowRight,
  ArrowUp,
  ArrowUpFromLine,
  BookOpen,
  Cable,
  Check,
  ChevronDown,
  ChevronRight,
  CircleAlert,
  CircleCheck,
  Clock3,
  Columns2,
  Copy,
  CornerDownLeft,
  Cpu,
  Download,
  Ellipsis,
  Eye,
  EyeOff,
  File,
  FileClock,
  FileKey2,
  FileText,
  Files,
  Folder,
  FolderClosed,
  FolderOpen,
  FolderPlus,
  FolderUp,
  Globe,
  HardDrive,
  History,
  Image,
  Info,
  KeyRound,
  Keyboard,
  Laptop,
  Layers3,
  LayoutGrid,
  ListFilter,
  LockKeyhole,
  Maximize2,
  MemoryStick,
  Minus,
  Monitor,
  Moon,
  MoveRight,
  PanelLeft,
  Pause,
  Play,
  Pencil,
  Pin,
  Plus,
  RefreshCw,
  RotateCcw,
  Rows2,
  Search,
  Send,
  Server,
  Settings2,
  Settings,
  ShieldCheck,
  SlidersHorizontal,
  Sparkles,
  Square,
  SquareTerminal,
  Star,
  Sun,
  Terminal,
  Trash2,
  Upload,
  Users,
  X,
  Zap,
  createElement,
} from 'lucide'
import { errText } from './api.ts'
const glyphs = {
  pause: Pause,
  play: Play,
  zap: Zap,
  enter: CornerDownLeft,
  minus: Minus,
  square: Square,
  x: X,
  search: Search,
  terminal: SquareTerminal,
  chevron: ChevronDown,
  next: ChevronRight,
  star: Star,
  history: History,
  more: Ellipsis,
  plus: Plus,
  key: KeyRound,
  sun: Sun,
  moon: Moon,
  sliders: SlidersHorizontal,
  send: Send,
  activity: Activity,
  folder: Folder,
  logs: FileText,
  settings: Settings,
  server: Server,
  side: PanelLeft,
  rows: Rows2,
  columns: Columns2,
  expand: Maximize2,
  grid: LayoutGrid,
  addFolder: FolderPlus,
  open: FolderOpen,
  closed: FolderClosed,
  laptop: Laptop,
  connect: Cable,
  copy: Copy,
  check: Check,
  edit: Pencil,
  trash: Trash2,
  save: Download,
  down: ArrowDownToLine,
  up: ArrowUpFromLine,
  upload: Upload,
  right: ArrowRight,
  left: ArrowLeft,
  back: ArrowUp,
  move: MoveRight,
  clock: Clock3,
  files: Files,
  folderUp: FolderUp,
  file: File,
  eye: Eye,
  hide: EyeOff,
  private: FileKey2,
  pin: Pin,
  world: Globe,
  layers: Layers3,
  lock: LockKeyhole,
  info: Info,
  ok: CircleCheck,
  alert: CircleAlert,
  monitor: Monitor,
  cpu: Cpu,
  ram: MemoryStick,
  disk: HardDrive,
  keyboard: Keyboard,
  shell: Terminal,
  adjust: Settings2,
  paint: Image,
  refresh: RefreshCw,
  shield: ShieldCheck,
  group: Users,
  filter: ListFilter,
  reset: RotateCcw,
  book: BookOpen,
  log: FileClock,
  spark: Sparkles,
}
export type Glyph = keyof typeof glyphs
const cache = new Map<Glyph, string>()
export function icon(name: Glyph): string {
  if (!cache.has(name)) {
    const el = createElement(glyphs[name], {
      width: 17,
      height: 17,
      'stroke-width': 1.75,
      'aria-hidden': 'true',
    })
    cache.set(name, el.outerHTML)
  }
  return cache.get(name)!
}
export const $ = <T extends HTMLElement = HTMLElement>(q: string, base: ParentNode = document) =>
  base.querySelector<T>(q)!
export const $$ = <T extends HTMLElement = HTMLElement>(q: string, base: ParentNode = document) =>
  Array.from(base.querySelectorAll<T>(q))
export const esc = (value: unknown) =>
  String(value ?? '')
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;')
export const checked = (yes: boolean) => (yes ? 'checked' : '')
export const selected = (yes: boolean) => (yes ? 'selected' : '')
export const action = (id: string, g: Glyph, text: string, cls = '') =>
  `<button type="button" data-action="${esc(id)}" class="${cls}">${icon(g)}${esc(text)}</button>`
export const tool = (id: string, g: Glyph, title: string, cls = '') =>
  `<button type="button" data-action="${esc(id)}" title="${esc(title)}" aria-label="${esc(title)}" class="icon ${cls}">${icon(g)}</button>`
export const textField = (value: string, name: string, placeholder = '', extra = '') =>
  `<input autocomplete="off" name="${name}" value="${esc(value)}" placeholder="${esc(placeholder)}" spellcheck="false" ${extra}>`
export const toggle = (name: string, title: string, on: boolean, hint = '') =>
  `<label class="setting"><span>${esc(title)}${hint ? `<small>${esc(hint)}</small>` : ''}</span><input type="checkbox" name="${name}" class="switch" ${checked(on)}></label>`
export const field = (label: string, html: string, wide = false) =>
  `<label class="field ${wide ? 'wide' : ''}"><span>${esc(label)}</span>${html}</label>`
export const note = (text: string) => `<div class="note">${icon('info')}<span>${esc(text)}</span></div>`
export function toast(msg: unknown, error = false) {
  const e = document.createElement('div')
  e.className = 'toast' + (error ? ' error' : '')
  e.innerHTML = icon(error ? 'alert' : 'check') + `<span>${esc(errText(msg).slice(0, 700))}</span>`
  const holder = $('#alerts')
  if (holder.childElementCount > 3) holder.firstElementChild?.remove()
  holder.append(e)
  e.onclick = () => e.remove()
  setTimeout(() => e.remove(), error ? 6500 : 3200)
}
export function attempt<T>(task: () => T | Promise<T>) {
  const dialog = document.activeElement?.closest<HTMLDialogElement>('dialog[open]')
  const error = dialog?.querySelector<HTMLElement>('.form-error')
  if (error) error.hidden = true
  return Promise.resolve()
    .then(task)
    .catch((e) => {
      if (error && dialog?.open) {
        error.textContent = errText(e).slice(0, 700)
        error.hidden = false
        error.scrollIntoView({ block: 'nearest' })
      } else toast(e, true)
      return undefined
    })
}
type ModalOptions = {
  title: string
  icon: Glyph
  body: string
  width?: number
  accept?: string
  cancel?: string
  danger?: boolean
  only?: boolean
  canDismiss?: () => Promise<boolean>
  init?: (form: HTMLFormElement, finish: (ok: boolean) => void) => void
  save?: (form: HTMLFormElement) => Promise<void | false> | void | false
}
export function modal(opts: ModalOptions): Promise<boolean> {
  dismissMenu()
  const el = document.createElement('dialog')
  el.style.width = (opts.width || 455) + 'px'
  el.innerHTML = `<form autocomplete="off">
  <header>${icon(opts.icon)}<h2>${esc(opts.title)}</h2>${tool('dismiss', 'x', '关闭')}</header>
  <div class="modal-body">${opts.body}<div class="form-error" hidden role="alert"></div></div>
  <footer>${opts.only ? '' : `<button type="button" class="secondary" data-action="dismiss">${esc(opts.cancel || '取消')}</button>`}
  <button class="${opts.danger ? 'danger' : 'primary'}" type="submit">${esc(opts.accept || '确定')}</button></footer>
  </form>`
  const form = $<HTMLFormElement>('form', el)
  document.body.append(el)
  return new Promise((resolve) => {
    let pending = false
    const complete = (ok: boolean) => {
      if (pending || !el.isConnected) return
      el.close()
      el.remove()
      resolve(ok)
    }
    const dismiss = async () => {
      if (!pending && (!opts.canDismiss || (await opts.canDismiss()))) complete(false)
    }
    el.oncancel = (e) => {
      e.preventDefault()
      void dismiss()
    }
    for (const button of $$('[data-action=dismiss]', el)) button.onclick = () => void dismiss()
    form.onsubmit = async (ev) => {
      ev.preventDefault()
      if (pending) return
      pending = true
      const err = $('.form-error', form)
      const submit = $<HTMLButtonElement>('[type=submit]', form)
      submit.disabled = true
      try {
        const saved = await opts.save?.(form)
        pending = false
        if (saved === false) {
          submit.disabled = false
          return
        }
        complete(true)
      } catch (e) {
        err.hidden = false
        err.textContent = errText(e)
        pending = false
        submit.disabled = false
      }
    }
    el.showModal()
    opts.init?.(form, complete)
    const focus =
      $<HTMLElement>('[autofocus]', form) ||
      $$<HTMLElement>('input:not([type=checkbox]):not([readonly]),textarea', form).find(
        (x) => x.getClientRects().length,
      )
    if (focus) focus.focus()
    else if (!opts.danger) $<HTMLButtonElement>('[type=submit]', form).focus()
    else $<HTMLButtonElement>('footer [data-action=dismiss]', form)?.focus()
  })
}
export const confirmBox = (title: string, description: string, accept: string, danger = false) =>
  modal({
    title,
    icon: danger ? 'alert' : 'info',
    body: `<p class="prompt-text">${esc(description)}</p>`,
    accept,
    danger,
  })
export type Item = {
  label: string
  icon: Glyph
  run: () => unknown
  danger?: boolean
  divider?: boolean
  active?: boolean
}
let menu: HTMLElement | null = null
export function dismissMenu() {
  menu?.remove()
  menu = null
}
export function popup(anchor: HTMLElement | MouseEvent, items: Item[]) {
  dismissMenu()
  const box = document.createElement('div')
  box.className = 'popup'
  box.setAttribute('role', 'menu')
  box.innerHTML = items
    .map(
      ({ label, icon: g, active, danger, divider }) =>
        (divider ? '<hr>' : '') +
        `<button role="menuitem" class="${danger ? 'red' : ''}">${icon(g)}<span>${esc(label)}</span>${active ? icon('check') : ''}</button>`,
    )
    .join('')
  $$('button', box).forEach(
    (btn, i) =>
      (btn.onclick = () => {
        dismissMenu()
        void attempt(items[i].run)
      }),
  )
  const rect =
    anchor instanceof MouseEvent
      ? { left: anchor.clientX, bottom: anchor.clientY, top: anchor.clientY }
      : anchor.getBoundingClientRect()
  document.body.append(box)
  menu = box
  box.style.left = Math.max(6, Math.min(rect.left, innerWidth - box.offsetWidth - 6)) + 'px'
  box.style.top =
    Math.max(
      6,
      rect.bottom + box.offsetHeight + 6 > innerHeight ? rect.top - box.offsetHeight - 4 : rect.bottom + 4,
    ) + 'px'
  const list = $$('button', box)
  box.onkeydown = (e) => {
    const index = list.indexOf(document.activeElement as HTMLElement)
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      e.preventDefault()
      list[(index + (e.key === 'ArrowDown' ? 1 : -1) + list.length) % list.length].focus()
    }
    if (e.key === 'Escape') {
      e.stopPropagation()
      dismissMenu()
    }
  }
  list[0]?.focus({ preventScroll: true })
}
document.addEventListener(
  'pointerdown',
  (e) => {
    if (menu && !menu.contains(e.target as Node)) dismissMenu()
  },
  true,
)
window.addEventListener('resize', dismissMenu)
export function wireIcons() {
  document.querySelectorAll<HTMLElement>('[data-icon]').forEach((el) => {
    el.outerHTML = icon(el.dataset.icon as Glyph)
  })
}
