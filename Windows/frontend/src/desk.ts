import { Layout, dropZone, type Branch, type Drop, type Leaf, type Side } from './layout.ts'
import { Tab } from './terminal.ts'
import { $, $$, esc, icon, tool, popup, toast, type Item } from './ui.ts'

type Hooks = {
  forwards: () => void
  close: (tab: Tab) => void
  duplicate: (tab: Tab, side?: Side) => void
  add: () => void
  changed: () => void
  sidebar: () => void
  settings: () => void
  editor: () => void
}
type Target = { leaf: Leaf; zone: Drop; index?: number; box: DOMRect }
const halves: Record<Side, [number, number, number, number]> = {
  left: [0, 0, 0.5, 1],
  right: [0.5, 0, 0.5, 1],
  top: [0, 0, 1, 0.5],
  bottom: [0, 0.5, 1, 0.5],
}

export class Desk {
  layout = new Layout()
  tabs = new Map<string, Tab>()
  root = $('#desk')
  constructor(private hooks: Hooks) {}
  get current() {
    return this.tabs.get(this.layout.active)
  }
  get all() {
    return this.layout.tabs.map((id) => this.tabs.get(id)!)
  }
  add(tab: Tab, side?: Side) {
    this.tabs.set(tab.id, tab)
    this.layout.add(tab.id, undefined, side)
    this.render()
  }
  remove(tab: Tab) {
    this.layout.remove(tab.id)
    this.tabs.delete(tab.id)
    tab.dispose()
    this.render()
  }
  select(id: string, focus = true) {
    if (!this.tabs.has(id)) return
    const zoom = this.layout.zoom
    this.layout.focus(id)
    if (zoom !== this.layout.zoom) {
      this.render()
      return
    }
    this.paint(focus)
  }
  replace(old: Tab, next: Tab, focus: boolean) {
    const p = this.layout.find(old.id)
    if (!p) return
    p.tabs[p.tabs.indexOf(old.id)] = next.id
    if (p.current === old.id) p.current = next.id
    if (this.layout.active === old.id) this.layout.active = next.id
    this.tabs.delete(old.id)
    old.dispose()
    this.tabs.set(next.id, next)
    this.render(focus)
  }
  render(focus = true) {
    const { layout, root } = this
    const empty = !layout.root
    $('#welcome').hidden = !empty
    root.hidden = empty
    $('#commandbar').hidden = empty
    root.replaceChildren()
    if (layout.root) {
      const zoom = layout.panes.find((p) => p.id === layout.zoom)
      const node = this.branch(zoom || layout.root)
      root.append(node)
      for (const body of $$('[data-body]', root)) {
        const leaf = layout.panes.find((p) => p.id === body.dataset.body)!
        for (const id of leaf.tabs) {
          const t = this.tabs.get(id)!
          t.view.hidden = leaf.current !== id
          t.mount(body)
        }
      }
    }
    this.paint(focus)
  }
  paint(focus = true) {
    const { layout } = this
    for (const el of $$<HTMLDivElement>('[data-pane]', this.root)) {
      const p = layout.panes.find((v) => v.id === el.dataset.pane)!
      const active = p.current === layout.active
      el.classList.toggle('focused', active)
      for (const item of $$('[data-tab]', el)) {
        const id = item.dataset.tab!,
          t = this.tabs.get(id)!
        const visible = p.current === id
        if (visible) t.unread = false
        item.classList.toggle('selected', visible)
        item.setAttribute('aria-selected', String(visible))
        item.classList.toggle('unread', t.unread)
        item.dataset.state = t.state
        item.title = t.description
        const label = $('.tab-label', item)
        if (label.textContent !== t.title) label.textContent = t.title
        t.view.hidden = !visible
        if (visible) {
          t.resize()
          if (active) item.scrollIntoView({ block: 'nearest', inline: 'nearest' })
        }
      }
    }
    this.hooks.changed()
    if (focus && !$('dialog[open]') && !$('#sessionView').hidden && $('#settings').hidden)
      this.current?.focus()
  }
  private branch(node: Branch): HTMLElement {
    if (node.type === 'leaf') return this.pane(node)
    const row = document.createElement('div')
    row.className = 'split axis-' + node.axis
    const grip = document.createElement('div')
    grip.className = 'divider'
    grip.title = '拖动调整大小，双击恢复均分'
    const split = () => row.style.setProperty('--ratio', node.ratio * 100 + '%')
    split()
    grip.ondblclick = () => {
      node.ratio = 0.5
      split()
      this.hooks.changed()
    }
    grip.onpointerdown = (e) => {
      if (e.button !== 0) return
      e.preventDefault()
      grip.setPointerCapture(e.pointerId)
      grip.classList.add('pressed')
      const { left, top, width, height } = row.getBoundingClientRect()
      const horizontal = node.axis === 'x'
      const extent = horizontal ? width : height
      const limit = Math.min(0.44, (horizontal ? 185 : 105) / extent)
      let update = 0
      grip.onpointermove = (ev) => {
        const pos = horizontal ? ev.clientX - left : ev.clientY - top
        node.ratio = Math.min(1 - limit, Math.max(limit, pos / extent))
        if (!update)
          update = requestAnimationFrame(() => {
            update = 0
            split()
          })
      }
      grip.onlostpointercapture = () => {
        if (update) {
          cancelAnimationFrame(update)
          split()
        }
        grip.onpointermove = null
        grip.classList.remove('pressed')
        this.hooks.changed()
      }
    }
    row.append(this.branch(node.a), grip, this.branch(node.b))
    return row
  }
  private pane(p: Leaf) {
    const el = document.createElement('div')
    el.className = 'pane'
    el.dataset.pane = p.id
    const left = this.layout.panes[0] === p || this.layout.zoom === p.id
    const multi = this.layout.panes.length > 1
    el.innerHTML = `<div class="tab-strip">${left ? tool('sidebar', 'side', '显示或隐藏会话栏') : ''}
      <div class="tab-list" role="tablist">${p.tabs
        .map((id) => {
          const tab = this.tabs.get(id)!
          return `<div data-tab="${id}" role="tab" tabindex="0"><i class="dot"></i><span class="tab-label">${esc(tab.title)}</span><i class="unread-dot"></i>${tool('close', 'x', '关闭标签')}</div>`
        })
        .join('')}</div>
      <div class="tab-tools">${tool('new', 'plus', '打开本地终端')}${multi ? tool('zoom', 'expand', this.layout.zoom ? '还原分屏' : '最大化此窗格') : ''}
      <button data-action="split" title="分屏与标签布局">${icon('columns')}<b>分屏</b>${icon('chevron')}</button></div>
    </div><div class="pane-body" data-body="${p.id}"></div>`
    const list = $('.tab-list', el)
    list.onwheel = (e) => {
      if (Math.abs(e.deltaY) > Math.abs(e.deltaX)) {
        list.scrollLeft += e.deltaY
        e.preventDefault()
      }
    }
    const sidebar = $('[data-action=sidebar]', el)
    if (sidebar) sidebar.onclick = this.hooks.sidebar
    $('[data-action=new]', el).onclick = () => {
      this.select(p.current, false)
      this.hooks.add()
    }
    const zoom = $('[data-action=zoom]', el)
    if (zoom)
      zoom.onclick = () => {
        this.layout.focus(p.current)
        this.layout.zoom = this.layout.zoom ? '' : p.id
        this.render()
      }
    const split = $('[data-action=split]', el)
    split.onclick = () => {
      this.select(p.current, false)
      popup(split, this.splitMenu(this.current!))
    }
    for (const tab of $$('[data-tab]', list)) {
      const t = this.tabs.get(tab.dataset.tab!)!
      $('[data-action=close]', tab).onclick = (e) => {
        e.stopPropagation()
        this.hooks.close(t)
      }
      tab.onpointerdown = (e) => {
        if ((e.target as Element).closest('button') || e.button !== 0) return
        e.preventDefault()
        this.select(t.id)
        this.drag(e, t)
      }
      tab.ondblclick = (e) => {
        if (!(e.target as Element).closest('button')) this.hooks.duplicate(t)
      }
      tab.onkeydown = (e) => {
        if (e.key === 'Enter') this.select(t.id)
      }
      tab.onauxclick = (e) => {
        if (e.button === 1) this.hooks.close(t)
      }
      tab.oncontextmenu = (e) => {
        e.preventDefault()
        this.select(t.id, false)
        popup(e, [
          { label: '复制标签', icon: 'copy', run: () => this.hooks.duplicate(t) },
          ...this.splitMenu(t),
          ...(t.host.protocol === 'ssh'
            ? [{ label: 'SSH 端口转发', icon: 'connect' as const, run: this.hooks.forwards }]
            : []),
          { label: '查找终端内容', icon: 'search', run: () => t.search(), divider: true },
          { label: '关闭此标签', icon: 'x', danger: true, run: () => this.hooks.close(t) },
        ])
      }
    }
    return el
  }
  private splitMenu(t: Tab): Item[] {
    const options: Item[] = [
      { label: '向右分屏', icon: 'columns', run: () => this.hooks.duplicate(t, 'right') },
      { label: '向下分屏', icon: 'rows', run: () => this.hooks.duplicate(t, 'bottom') },
    ]
    if (this.layout.panes.length > 1)
      options.push({
        label: '合并所有窗格',
        icon: 'layers',
        run: () => {
          this.layout.merge()
          this.render()
        },
      })
    options.push({ label: '新建远程会话', icon: 'server', divider: true, run: this.hooks.editor })
    return options
  }
  private at(x: number, y: number): Target | undefined {
    const hit = document.elementFromPoint(x, y)
    const parent = hit?.closest<HTMLElement>('[data-pane]')
    const leaf = this.layout.panes.find((p) => p.id === parent?.dataset.pane)
    if (!parent || !leaf) return
    const strip = hit?.closest('.tab-strip')
    if (strip) {
      const list = $('.tab-list', strip)
      const bounds = list.getBoundingClientRect()
      if (x < bounds.left + 18) list.scrollLeft -= 16
      if (x > bounds.right - 18) list.scrollLeft += 16
      const tabs = $$('[data-tab]', list).map((el) => el.getBoundingClientRect())
      const pos = tabs.findIndex((r) => x < r.left + r.width / 2)
      const index = pos === -1 ? tabs.length : pos
      const left = Math.max(
        bounds.left,
        Math.min(bounds.right - 2, tabs[index]?.left ?? tabs[tabs.length - 1].right),
      )
      return { leaf, zone: 'center', index, box: new DOMRect(left, bounds.top + 3, 3, bounds.height - 6) }
    }
    const b = $('.pane-body', parent).getBoundingClientRect()
    const zone = dropZone((x - b.x) / b.width, (y - b.y) / b.height)
    const [fx, fy, fw, fh] = zone === 'center' ? [0, 0, 1, 1] : halves[zone]
    return {
      leaf,
      zone,
      box: new DOMRect(b.x + fx * b.width, b.y + fy * b.height, b.width * fw, b.height * fh),
    }
  }
  private drag(down: PointerEvent, tab: Tab) {
    const abort = new AbortController(),
      opts = { signal: abort.signal }
    let dragging = false
    let preview = 0
    let lastX = 0,
      lastY = 0
    const guide = document.createElement('div'),
      tag = document.createElement('div')
    guide.className = 'drop-guide'
    tag.className = 'drag-title'
    tag.textContent = tab.title
    const finish = (e?: PointerEvent) => {
      abort.abort()
      cancelAnimationFrame(preview)
      tag.remove()
      guide.remove()
      document.body.classList.remove('moving')
      if (!e || !dragging) return
      const target = this.at(e.clientX, e.clientY)
      if (!target) return
      if (target.zone !== 'center' && this.layout.panes.length >= 12) {
        toast('最多同时显示 12 个窗格')
        return
      }
      this.layout.move(tab.id, target.leaf.id, target.zone, target.index)
      this.render()
    }
    window.addEventListener(
      'pointermove',
      (e) => {
        if (e.pointerId !== down.pointerId) return
        if (!e.buttons) {
          finish()
          return
        }
        if (!dragging) {
          if (Math.hypot(e.clientX - down.clientX, e.clientY - down.clientY) < 6) return
          dragging = true
          document.body.append(guide, tag)
          document.body.classList.add('moving')
        }
        lastX = e.clientX
        lastY = e.clientY
        if (preview) return
        preview = requestAnimationFrame(() => {
          preview = 0
          const target = this.at(lastX, lastY)
          tag.style.transform = `translate3d(${lastX + 14}px,${lastY + 12}px,0)`
          guide.hidden = !target
          if (!target) return
          const { box } = target
          guide.classList.toggle('insert', target.index !== undefined)
          Object.assign(guide.style, {
            left: box.x + 'px',
            top: box.y + 'px',
            width: box.width + 'px',
            height: box.height + 'px',
          })
        })
      },
      opts,
    )
    window.addEventListener('pointerup', (e) => finish(e), opts)
    window.addEventListener('pointercancel', () => finish(), opts)
    window.addEventListener('blur', () => finish(), opts)
    window.addEventListener(
      'keydown',
      (e) => {
        if (e.key === 'Escape') finish()
      },
      opts,
    )
  }
}
