// The tree owns layout only. Moving a tab never replaces its process, xterm
// buffer or clipboard selection. Each ID occurs in exactly one leaf.
export type Side = 'left' | 'right' | 'top' | 'bottom'
export type Drop = Side | 'center'
export interface Leaf {
  type: 'leaf'
  id: string
  tabs: string[]
  current: string
}
export interface Split {
  type: 'split'
  id: string
  axis: 'x' | 'y'
  ratio: number
  a: Branch
  b: Branch
}
export type Branch = Leaf | Split
let serial = 0
function leaf(tab: string): Leaf {
  return { type: 'leaf', id: 'pane-' + ++serial, tabs: [tab], current: tab }
}
export function leaves(root: Branch | null): Leaf[] {
  return !root ? [] : root.type === 'leaf' ? [root] : [...leaves(root.a), ...leaves(root.b)]
}
function replace(root: Branch, match: Leaf, node: Branch | null): Branch | null {
  if (root === match) return node
  if (root.type === 'leaf') return root
  const a = replace(root.a, match, node)
  const b = replace(root.b, match, node)
  if (!a) return b
  if (!b) return a
  root.a = a
  root.b = b
  return root
}
export class Layout {
  root: Branch | null = null
  active = ''
  zoom = ''
  get panes() {
    return leaves(this.root)
  }
  get tabs() {
    return this.panes.flatMap((p) => p.tabs)
  }
  find(tab: string) {
    return this.panes.find((p) => p.tabs.includes(tab))
  }
  get current() {
    return this.find(this.active)
  }
  focus(tab: string) {
    const p = this.find(tab)
    if (!p) return
    if (this.zoom && p.id !== this.zoom) this.zoom = ''
    p.current = tab
    this.active = tab
  }
  add(tab: string, to?: Leaf, side?: Side) {
    if (this.find(tab)) throw Error('重复的标签')
    const target = to || this.current || this.panes[0]
    if (!this.root || !target) this.root = leaf(tab)
    else if (side) this.dock(tab, target, side)
    else {
      const index = target.tabs.indexOf(target.current)
      target.tabs.splice(index + 1, 0, tab)
    }
    this.focus(tab)
  }
  private dock(tab: string, dest: Leaf, side: Side) {
    const next = leaf(tab)
    const before = side === 'left' || side === 'top'
    const split: Split = {
      type: 'split',
      id: 'split-' + ++serial,
      axis: side === 'left' || side === 'right' ? 'x' : 'y',
      ratio: 0.5,
      a: before ? next : dest,
      b: before ? dest : next,
    }
    this.root = replace(this.root!, dest, split)
    this.zoom = ''
  }
  remove(tab: string) {
    const p = this.find(tab)
    if (!p || !this.root) return
    const index = p.tabs.indexOf(tab)
    p.tabs.splice(index, 1)
    if (!p.tabs.length) {
      this.root = replace(this.root, p, null)
      if (this.zoom === p.id) this.zoom = ''
    } else if (p.current === tab) p.current = p.tabs[Math.min(index, p.tabs.length - 1)]
    if (this.active === tab) this.active = p.tabs.length ? p.current : this.panes[0]?.current || ''
  }
  move(tab: string, destID: string, side: Drop = 'center', at?: number) {
    const src = this.find(tab),
      dest = this.panes.find((p) => p.id === destID)
    if (!src || !dest) return
    if (src === dest && side === 'center') {
      const i = src.tabs.indexOf(tab)
      src.tabs.splice(i, 1)
      src.tabs.splice(at === undefined ? src.tabs.length : Math.max(0, at - (at > i ? 1 : 0)), 0, tab)
    } else {
      if (src === dest && src.tabs.length === 1) return
      this.remove(tab)
      if (side === 'center') dest.tabs.splice(at ?? dest.tabs.length, 0, tab)
      else this.dock(tab, dest, side)
    }
    this.focus(tab)
  }
  merge() {
    const tabs = this.tabs
    if (!tabs.length) return
    this.root = leaf(this.active)
    this.root.tabs = tabs
    this.zoom = ''
  }
}
export function dropZone(x: number, y: number): Drop {
  const least = Math.min(x, y, 1 - x, 1 - y)
  if (least > 0.245) return 'center'
  return least === x ? 'left' : least === y ? 'top' : least === 1 - x ? 'right' : 'bottom'
}
