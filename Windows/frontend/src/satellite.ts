import { call, uid, blankHost, type Frame, type Settings, type Host } from './api.ts'
import { $, attempt, esc, icon, popup, toast, tool } from './ui.ts'
import type { Desk } from './desk.ts'
import { Tab } from './terminal.ts'
import { background } from './walls.ts'
import { keyAction } from './keys.ts'

type Init = {
  title: string
  palette: Host['palette']
  wallpaper?: string
  color?: string
  settings: Settings
  custom?: string
  screen: string
  cols: number
  rows: number
}
export class OutWindows {
  private opening = new Map<string, string>()
  constructor(
    private desk: Desk,
    private settings: () => Settings,
    private release: () => void,
  ) {
    $('#outTabs').onclick = () =>
      popup(
        $('#outTabs'),
        [...desk.tabs.values()]
          .filter((t) => t.detached)
          .map((t) => ({
            label: '收回 ' + t.title,
            icon: 'left',
            run: () => this.close(t),
          })),
      )
  }
  async open(t: Tab) {
    if (!t.isShell || !t.term || t.state !== 'ready') throw Error('请先连接一个终端')
    if (this.opening.has(t.id)) return
    const token = uid()
    this.opening.set(t.id, token)
    try {
      await call('windowOpen', { id: t.id, revision: token })
    } catch (e) {
      this.opening.delete(t.id)
      throw e
    }
  }
  private counter() {
    const count = [...this.desk.tabs.values()].filter((t) => t.detached).length
    $('#outTabs').hidden = !count
    $('#outTabs').innerHTML = icon('monitor') + ' ' + count
  }
  close(t: Tab, x?: number, y?: number) {
    const revision = this.opening.get(t.id)
    if (!revision) return
    this.opening.delete(t.id)
    void call('windowClose', { id: t.id, revision }).catch(() => {})
    this.desk.dock(t, x, y)
    this.counter()
  }
  event(t: Tab, f: Frame) {
    if (!f.data || this.opening.get(t.id) !== f.data) return
    const { action, x, y } = f.meta as unknown as { action: string; x: number; y: number }
    if (action === 'open') {
      this.release()
      // Enqueue capture before returning to the frame loop. The driver
      // buffers only bytes following this exact point for the child.
      const shot = t.capture()
      this.desk.detach(t)
      this.counter()
      const s = this.settings()
      const settings = { ...s, size: t.term?.options.fontSize || s.size, commands: [] }
      void attempt(async () => {
        try {
          const init: Init = {
            ...(await shot),
            settings,
            title: t.title,
            palette: t.host.palette,
            wallpaper: t.host.wallpaper,
            color: t.tagColor || t.host.labelColor,
          }
          if (this.opening.get(t.id) !== f.data) return
          await call('windowInit', {
            id: t.id,
            revision: f.data,
            kind: !t.host.wallpaper && s.wallpaper === 'custom' ? 'custom' : '',
            text: JSON.stringify(init),
          })
        } catch (e) {
          if (this.opening.get(t.id) === f.data) {
            this.close(t)
            throw e
          }
        }
      })
    } else if (action === 'resize') t.mirrorSize(x, y)
    else if (action === 'dock') this.close(t, x, y)
    else if (action === 'return') {
      if (!t.detached) toast('独立窗口未能启动，已保留原标签', true)
      this.close(t)
    }
  }
}

export async function satellite() {
  const bridge = window.go.main.Satellite!
  let rules: Settings['rules']
  window.go.main.Desktop = {
    Poll: () => bridge.Poll(),
    Call: (op, raw) =>
      bridge.Call(
        op,
        op === 'highlights' ? JSON.stringify({ ...JSON.parse(raw), settings: { rules } }) : raw,
      ),
  }
  $('#app').innerHTML =
    `<div class="aux-bar"><div id="auxGrip" title="将此标签拖回主窗口">${icon('terminal')}<span>正在接入终端…</span></div><span class="stretch"></span>${tool('search', 'search', '查找内容')}<button id="auxReturn" title="收回主窗口，保持终端连接">${icon('left')}收回</button></div>
      <div id="sessionView" class="pane-body"></div><div hidden id="settings"></div>`
  document.body.classList.add('ready', 'aux')
  let tab: Tab | undefined
  const dock = () => call('dock')
  const grip = $('#auxGrip')
  $('#auxReturn').onclick = () => void attempt(dock)
  $('[data-action=search]').onclick = () => tab?.search()
  grip.onpointerdown = (e) => {
    if (e.button !== 0) return
    grip.setPointerCapture(e.pointerId)
    grip.onpointerup = (end) => {
      if (Math.hypot(end.clientX - e.clientX, end.clientY - e.clientY) > 6) void attempt(() => call('drop'))
    }
  }
  const mount = async (init: Init) => {
    const s = init.settings
    rules = s.rules
    background(s, init.custom || '')
    $('span', grip).textContent = init.title
    if (init.color) grip.style.borderColor = init.color
    let size = s.size
    const zoom = (n: number) => {
      size = n ? Math.max(9, Math.min(40, size + n)) : s.size
      tab?.setFont(size)
    }
    const noop = () => {}
    tab = new Tab(
      {},
      { ...blankHost(), name: init.title, palette: init.palette, wallpaper: init.wallpaper },
      {
        settings: () => s,
        activate: noop,
        status: noop,
        files: noop,
        mirror: noop,
        stopSync: noop,
        zoom,
        key: (e) => {
          if (!e.ctrlKey || e.altKey || e.isComposing) return false
          const k = keyAction(s, e)
          if (k === 'close') void attempt(dock)
          else if (k === 'find') tab?.search()
          else if (k === 'paste') void attempt(() => tab!.paste())
          else if (k === 'copy') void attempt(() => tab!.copy())
          else if (k === 'zoomIn' || k === 'zoomOut' || k === 'reset')
            zoom(k === 'reset' ? 0 : k === 'zoomOut' ? -1 : 1)
          else return false
          return true
        },
      },
    )
    tab.view.hidden = true
    tab.mount($('#sessionView'))
    const term = tab.term!
    term.resize(init.cols, init.rows)
    await new Promise<void>((done) => term.write(init.screen, done))
    tab.view.hidden = false
    tab.fit?.fit()
    tab.ready(tab.host)
    tab.resize()
    tab.focus()
  }
  await call('online')
  for (;;) {
    const batch = await bridge.Poll()
    if (!batch) {
      window.runtime.Quit()
      return
    }
    for (const f of batch) {
      if (f.kind === 'init') await mount(JSON.parse(f.data!))
      if (f.kind === 'output') await tab?.output(f.data!)
      if (f.kind === 'warning') toast(f.data, true)
    }
  }
}
