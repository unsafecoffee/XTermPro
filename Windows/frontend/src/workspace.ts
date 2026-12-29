import { blankHost, call, shellName, type Connect, type Host, type Settings } from './api.ts'
import type { Branch, Layout } from './layout.ts'
import type { Tab } from './terminal.ts'
import { toast } from './ui.ts'

type WindowTab = Partial<Pick<Host, 'host' | 'protocol' | 'port' | 'user' | 'credential'>> & {
  alias?: string
  pinned?: boolean
  tagColor?: string
  profile?: string
  shell?: string
}
type Node = { axis: 'x' | 'y'; ratio: number; a: Node; b: Node } | { tabs: number[]; current: number }
export type SavedLayout = { tabs: WindowTab[]; root: Node | null; active: number }
export function saveLayout(
  layout: Layout,
  tabs: Map<string, Pick<Tab, 'req' | 'host'> & Partial<Pick<Tab, 'badge' | 'detached'>>>,
): SavedLayout {
  const list: WindowTab[] = []
  const indexes = new Map<string, number>()
  const add = (id: string) => {
    const { req, host: h, badge } = tabs.get(id)!
    indexes.set(id, list.length)
    return (
      list.push(
        req.local
          ? { ...badge, shell: req.shell || 'powershell' }
          : {
              ...badge,
              profile: h.id || req.profile || '',
              host: h.host,
              user: h.user,
              port: h.port,
              protocol: h.protocol,
              credential: h.credential || '',
            },
      ) - 1
    )
  }
  const node = (v: Branch): Node =>
    v.type === 'split'
      ? { axis: v.axis, ratio: v.ratio, a: node(v.a), b: node(v.b) }
      : { tabs: v.tabs.map(add), current: indexes.get(v.current)! }
  let root = layout.root && node(layout.root)
  // Separate windows are restored as ordinary tabs, even when all tabs are out.
  for (const [id, t] of tabs)
    if (t.detached && !indexes.has(id)) {
      const index = add(id)
      if (!root) root = { tabs: [index], current: index }
      else {
        let first: Node = root
        while ('axis' in first) first = first.a
        first.tabs.push(index)
      }
    }
  return { root, tabs: list, active: indexes.get(layout.active) ?? 0 }
}

// Rebuild a fresh tree; a deleted profile must neither reappear as a quick
// connection nor leave a blank pane. Session IDs are always new.
export function revive(
  layout: Layout,
  w: SavedLayout,
  hosts: Host[],
  make: (r: Connect, h: Host, allow: boolean, saved: WindowTab) => string,
) {
  const profiles = new Map(hosts.map((h) => [h.id, h]))
  const ids = w.tabs.map((saved) => {
    if (saved.shell)
      return make(
        { local: true, shell: saved.shell },
        { ...blankHost(), name: shellName(saved.shell), protocol: 'local' },
        true,
        saved,
      )
    if (saved.profile) {
      const h = profiles.get(saved.profile)
      if (!h) return ''
      const same =
        h.host === saved.host &&
        h.user === (saved.user || '') &&
        h.port === saved.port &&
        h.protocol === saved.protocol &&
        h.credential === (saved.credential || '')
      return make({ profile: h.id }, h, same, saved)
    }
    const h = {
      ...blankHost(),
      host: saved.host!,
      user: saved.user || '',
      port: saved.port!,
      protocol: saved.protocol!,
      name: saved.host!,
      credential: saved.credential || '',
    }
    return make({ host: h, choice: h.credential || 'independent' }, h, true, saved)
  })
  let n = 0
  const build = (v: Node): Branch | null => {
    const id = 'restored-' + ++n
    if ('axis' in v) {
      const a = build(v.a),
        b = build(v.b)
      return a && b ? { id, type: 'split', axis: v.axis, ratio: v.ratio, a, b } : a || b
    }
    const tabs = v.tabs.map((i) => ids[i]).filter(Boolean)
    return tabs.length ? { type: 'leaf', id, tabs, current: ids[v.current] || tabs[0] } : null
  }
  layout.root = w.root && build(w.root)
  layout.active = ids[w.active] || layout.panes[0]?.current || ''
  layout.zoom = ''
  return ids.filter((id) => !id).length
}

export class Workspace {
  private timer = 0
  private previous = ''
  private queue = Promise.resolve()
  private enabled = false
  private loaded = false
  constructor(private get: () => SavedLayout) {}
  async read(s: Settings) {
    this.enabled = s.startup === 'layout' || s.startup === 'connect'
    try {
      return this.enabled ? await call<SavedLayout | null>('loadLayout') : null
    } catch (e) {
      toast(e, true)
      return null
    } finally {
      this.loaded = true
    }
  }
  configure(s: Settings) {
    if (!this.loaded) return
    const enabled = s.startup === 'layout' || s.startup === 'connect'
    if (!enabled && this.enabled) this.persist({ tabs: [], root: null, active: 0 })
    this.enabled = enabled
    if (enabled) this.changed(true)
  }
  changed(now = false) {
    if (!this.loaded || !this.enabled) return
    clearTimeout(this.timer)
    if (now) this.persist(this.get())
    else this.timer = window.setTimeout(() => this.persist(this.get()), 240)
  }
  private persist(layout: SavedLayout) {
    clearTimeout(this.timer)
    const json = JSON.stringify(layout)
    if (this.previous === json) return
    this.previous = json
    this.queue = this.queue
      .then(() => call('saveLayout', { layout }))
      .catch((e) => {
        this.previous = ''
        toast(e, true)
      })
  }
  flush() {
    this.changed(true)
    return this.queue
  }
  suspend() {
    clearTimeout(this.timer)
    this.enabled = false
  }
}

export function backoff(s: Settings, attempt: number) {
  return Math.min(300, (s.retrySeconds || 5) * 2 ** Math.min(attempt, 5))
}
