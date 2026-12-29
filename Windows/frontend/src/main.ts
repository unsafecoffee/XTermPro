import '@xterm/xterm/css/xterm.css'
import './style.css'
import './terminal.css'
import './panels.css'
import './preview.css'
import {
  blankHost,
  call,
  errText,
  fileOnly,
  parseQuick,
  shellName,
  type Snapshot,
  type Settings,
  type Host,
  type Connect,
  type Frame,
  type Prompt,
  type Transfer,
} from './api.ts'
import { $, $$, esc, icon, tool, action, toast, attempt, popup, modal, wireIcons, type Glyph } from './ui.ts'
import { background } from './walls.ts'
import { spaces } from './spaces.ts'
import { forwards } from './forwards.ts'
import { Tab } from './terminal.ts'
import { Library, ask } from './library.ts'
import { Desk } from './desk.ts'
import { Preferences, keycaps, shortcuts } from './settings.ts'
import { Composer } from './commands.ts'
import { Panels, type Page } from './tools.ts'
import { scheduleUpdates } from './updates.ts'
import { type Side } from './layout.ts'
import { Workspace, saveLayout, revive, backoff } from './workspace.ts'

const pages: [Page | 'settings', string, Glyph][] = [
  ['sessionView', '终端', 'terminal'],
  ['transfer', '传输', 'folder'],
  ['monitor', '监控', 'activity'],
  ['logs', '日志', 'logs'],
  ['settings', '设置', 'settings'],
]
let data: Snapshot,
  version = '',
  currentPage: Page = 'sessionView',
  custom = '',
  size = 15
let desk: Desk, library: Library, settings: Preferences, composer: Composer, panels: Panels
let prompts = Promise.resolve()
let latest = 0
let inventoryRefresh = 0
const workspace = new Workspace(() => saveLayout(desk.layout, desk.tabs))
const starting = new Set<string>()
const pending: Tab[] = []
function startMore(id = '') {
  starting.delete(id)
  while (pending.length && starting.size < 4) {
    const t = pending.shift()!
    if (!desk.tabs.has(t.id) || t.state !== 'connecting') continue
    starting.add(t.id)
    void t.start().catch((e) => ended(t, errText(e)))
  }
}

async function reload() {
  clearTimeout(inventoryRefresh)
  inventoryRefresh = 0
  const request = ++latest
  const snapshot = await call<Snapshot>('snapshot')
  if (request !== latest) return
  data = snapshot
  library.list()
  if (!desk.tabs.size) welcome()
}
function switchMode(v: Settings, photo: string) {
  size = v.size
  data.settings = v
  custom = photo
  background(v, photo)
  for (const t of desk.all) t.update(v, size)
  $('#theme').innerHTML = icon(v.theme === 'dark' ? 'sun' : 'moon')
  composer.update()
  workspace.configure(v)
  scheduleUpdates(v.checkDaily)
  if (!v.reconnect) for (const tab of desk.all) if (tab.retryTimer) stopRetry(tab)
  status()
}
function zoom(amount: number) {
  const next = amount === 0 ? data.settings.size : Math.max(9, Math.min(40, size + amount))
  if (size === next) return
  size = next
  desk.all.forEach((t) => t.setFont(next))
  status()
}
function status() {
  const t = desk.current
  const state = t?.state === 'ready' ? '已连接' : t?.state === 'connecting' ? '正在连接' : '已断开'
  const jobs = panels?.running || 0
  $('#status').innerHTML = t
    ? `<span class="state ${t.state}"><i class="dot"></i>${t.req.local ? '本地' : t.host.protocol.toUpperCase()}　${esc(t.description)}</span>
     <span class="cwd">${esc(t.cwd)}</span><span class="stretch"></span>${jobs ? `<button data-jobs>${icon('up')}传输中 ${jobs}</button>` : ''}
     <span>${state}</span>${t.term ? `<span>${t.size}</span><span>${t.host.encoding === 'gbk' ? 'GBK' : 'UTF-8'}</span><button data-size title="恢复默认字号">${size} px</button>` : ''}`
    : `<span class="state ready"><i class="dot"></i>就绪</span><span class="stretch"></span><span>${esc(data.hosts.length)} 个会话</span><span>Windows　·　${esc(version)}</span>`
  const job = $('[data-jobs]'),
    reset = $('[data-size]')
  if (job) job.onclick = () => page('transfer')
  if (reset) reset.onclick = () => zoom(0)
}
function changed() {
  workspace.changed()
  library.highlight()
  composer.status()
  status()
  if (!desk.tabs.size) welcome()
}
function welcome() {
  const root = $('#welcome')
  const recent = data.hosts
    .filter((h) => h.last)
    .sort((a, b) => b.last - a.last)
    .slice(0, 4)
  root.innerHTML = `<div class="tab-strip welcome-tab">${tool('side', 'side', '显示或隐藏会话栏')}<div class="start-tab">${icon('grid')}开始</div>
    ${tool('local', 'plus', '新建本地终端')}<span class="stretch"></span>${tool('theme', 'paint', '个性化终端')}</div>
    <div class="start-scroll"><div class="home">
      <div class="hero">
        <div class="platform"><i></i>WINDOWS <span>2.0 PREVIEW</span></div>
        <h1>欢迎使用 XTerm Pro</h1>
        <div>${action('new', 'plus', '新建 SSH 会话', 'primary')}${action('local', 'terminal', '本地终端', 'glass')}</div>
      </div>
      <div class="home-body">
        <div class="start-actions">
          <h3>${recent.length ? '最近连接' : '快速开始'}</h3>
          ${
            recent.length
              ? recent
                  .map(
                    (h) =>
                      `<button data-saved="${h.id}"><i>${icon('server')}</i><span>${esc(h.name)}<small>${esc(h.user + '@' + h.host + ' · ' + h.protocol.toUpperCase())}</small></span>${icon('next')}</button>`,
                  )
                  .join('')
              : [
                  ['files', 'folder', '文件传输', '使用 SFTP、FTP 或显式 FTPS'],
                  ['import', 'up', '导入服务器', '从 CSV 批量添加会话'],
                  ['theme', 'paint', '个性化终端', '选择主题、壁纸和字体大小'],
                ]
                  .map(
                    ([id, g, label, detail]) =>
                      `<button data-action="${id}"><i>${icon(g as Glyph)}</i><span>${label}<small>${detail}</small></span>${icon('next')}</button>`,
                  )
                  .join('')
          }
        </div>
        <div class="start-keys"><div><h3>常用快捷键</h3>${action('keys', 'keyboard', '全部', 'link')}</div>
          ${[0, 1, 2, 3, 8].map((i) => `<div><span>${shortcuts[i][0]}</span><div>${keycaps(shortcuts[i][1])}</div></div>`).join('')}
        </div>
      </div>
    </div></div>`
  root.onclick = (ev) => {
    const button = (ev.target as Element).closest<HTMLButtonElement>('button')
    if (!button) return
    const saved = data.hosts.find((v) => v.id === button.dataset.saved)
    if (saved) {
      openHost(saved)
      return
    }
    switch (button.dataset.action) {
      case 'side':
        sidebar()
        break
      case 'local':
        local()
        break
      case 'new':
        void library.edit()
        break
      case 'files':
        void library.edit(undefined, 'sftp')
        break
      case 'import':
        void attempt(() => library.importHosts())
        break
      case 'theme':
        preferences(2)
        break
      case 'keys':
        preferences(5)
        break
    }
  }
}
function nav() {
  for (const button of $$('#nav button'))
    button.classList.toggle('chosen', button.dataset.action === (settings.open ? 'settings' : currentPage))
}
function page(id: Page) {
  if (id !== 'sessionView') composer.stopSync(true)
  if (settings.open) settings.cancel()
  currentPage = id
  nav()
  for (const [key] of pages) if (key !== 'settings') $('#' + key).hidden = key !== id
  if (id === 'sessionView') {
    desk.current?.focus()
    desk.all.forEach((t) => t.resize())
  }
  panels.show(id)
  status()
}
function sidebar() {
  document.documentElement.classList.toggle('collapsed')
  desk.current?.focus()
}
function preferences(index = 0) {
  if (settings.open) return
  composer.stopSync(true)
  panels.pause()
  settings.show(index)
  nav()
}
function local(shell = data.settings.shell, side?: Side) {
  const h = { ...blankHost(), name: shellName(shell), protocol: 'local' as const }
  openTab({ local: true, shell }, h, side)
}
function openHost(h: Host) {
  openTab({ profile: h.id }, h)
}
function openTab(req: Connect, h: Host, side?: Side) {
  if ($('dialog[open]')) return
  page('sessionView')
  const t = makeTab(req, h)
  desk.add(t, side)
  t.setFont(size)
  void t.start().catch((e) => ended(t, errText(e)))
}
function makeTab(req: Connect, h: Host) {
  const t: Tab = new Tab(
    req,
    { ...h },
    {
      settings: () => data.settings,
      status: () => {
        if (desk.current === t) status()
      },
      activate: () => {
        if (desk.current !== t) desk.select(t.id, false)
      },
      files: () => page('transfer'),
      mirror: (text) => composer.mirror(t, text),
      stopSync: () => composer.stopSync(true),
      zoom,
      key: shortcut,
    },
  )
  return t
}
function duplicate(t: Tab, side?: Side) {
  if (side && desk.layout.panes.length >= 12) {
    toast('最多显示 12 个窗格')
    return
  }
  if (t.req.local) {
    local(t.req.shell, side)
    return
  }
  if (t.state !== 'ready' || !t.isShell) {
    toast('请先连接一个 SSH 终端')
    return
  }
  openTab({ from: t.id, directory: t.cwd }, t.host, side)
}
function reconnect(t: Tab, auto = false) {
  if (!desk.tabs.has(t.id) || t.state !== 'ended') return
  clearTimeout(t.retryTimer)
  t.retryTimer = 0
  const h = t.host
  const req: Connect = t.req.local
    ? t.req
    : h.id
      ? { profile: h.id }
      : { host: h, choice: h.credential || t.req.choice || 'independent' }
  if (auto) {
    req.host = h
    req.recovering = true
  }
  const next = makeTab(req, h)
  if (auto) next.failures = t.failures + 1
  desk.replace(t, next, !auto)
  next.setFont(size)
  pending.push(next)
  startMore()
}
function stopRetry(t: Tab) {
  clearTimeout(t.retryTimer)
  t.retryTimer = 0
  t.end('已停止自动重连', () => reconnect(t))
}
function ended(t: Tab, why: string, retryable = false) {
  startMore(t.id)
  if (!desk.tabs.has(t.id)) return
  const s = data.settings
  const limit = s.retryCount || 3
  if (t.readySince && Date.now() - t.readySince > 60000) t.failures = 0
  const shouldRetry =
    s.reconnect &&
    retryable &&
    (t.state === 'ready' || t.req.recovering) &&
    !t.req.local &&
    ['ssh', 'sftp'].includes(t.host.protocol)
  if (shouldRetry && t.failures < limit) {
    const seconds = backoff(s, t.failures)
    t.end(
      `连接中断，${seconds} 秒后自动重连（${t.failures + 1}/${limit}）`,
      () => reconnect(t),
      () => stopRetry(t),
      '立即重连',
    )
    t.retryTimer = window.setTimeout(
      () => (data.settings.reconnect ? reconnect(t, true) : stopRetry(t)),
      seconds * 1000,
    )
  } else t.end(shouldRetry ? '已达到重试上限 · ' + why : why, () => reconnect(t))
  panels.exited(t.id)
  desk.paint(false)
}
async function closeTab(t: Tab) {
  if (!desk.tabs.has(t.id)) return
  if (t.state === 'ready' && data.settings.confirmClose) {
    const ok = await modal({
      title: '关闭活动会话？',
      icon: 'alert',
      danger: true,
      accept: '断开并关闭',
      body: `<p class="prompt-text">${esc(t.title)} 正在运行的终端任务和文件传输可能中断。</p>
      <label class="checkbox remember"><input type="checkbox" name="remember">记住此选项，下次直接关闭</label>`,
      save: async (f) => {
        if (new FormData(f).has('remember')) {
          const s = { ...data.settings, confirmClose: false }
          await call('preferences', { settings: s })
          data.settings = s
        }
      },
    })
    if (!ok) return
  }
  panels.exited(t.id)
  desk.remove(t)
  startMore(t.id)
}
function shortcut(e: KeyboardEvent): boolean {
  if (e.isComposing || e.altKey || $('dialog[open]')) return false
  if (settings.open) {
    if (e.key === 'Escape') {
      settings.cancel()
      return true
    }
    return false
  }
  if (!e.ctrlKey) return false
  if (e.shiftKey && e.key.toLowerCase() === 'y') {
    composer.stopSync(true)
    return true
  }
  const t = desk.current,
    key = e.key.toLowerCase()
  if (key === 't') {
    local()
    return true
  }
  if (key === 'n') {
    void library.edit()
    return true
  }
  if (key === 'l') {
    $<HTMLInputElement>('#addr').select()
    return true
  }
  if (key === ',') {
    preferences()
    return true
  }
  if (!t || currentPage !== 'sessionView') return false
  if (key === 'e' && e.shiftKey && t.isShell) {
    composer.focus()
    return true
  }
  if (key === 'w') {
    void attempt(() => closeTab(t))
    return true
  }
  if (key === 'tab') {
    const all = desk.layout.tabs
    desk.select(all[(all.indexOf(t.id) + (e.shiftKey ? -1 : 1) + all.length) % all.length])
    return true
  }
  if (key === 'f' && e.shiftKey) {
    t.search()
    return true
  }
  if (key === 'v' && e.shiftKey) {
    void attempt(() => t.paste())
    return true
  }
  if (key === 'c' && e.shiftKey) {
    void attempt(() => t.copy())
    return true
  }
  if (['-', '=', '+', '0'].includes(key)) {
    zoom(key === '0' ? 0 : key === '-' ? -1 : 1)
    return true
  }
  return false
}
async function stream() {
  for (;;) {
    const batch = await window.go.main.Desktop.Poll()
    if (!batch) return
    const draining: Promise<void>[] = []
    for (const frame of batch) {
      try {
        const wait = consume(frame)
        if (wait) draining.push(wait)
      } catch (e) {
        toast(e, true)
      }
    }
    if (draining.length) await Promise.all(draining)
  }
}
function consume(f: Frame) {
  if (f.kind === 'progress') {
    panels.progress(f.meta as Transfer)
    return
  }
  const t = desk.tabs.get(f.id)
  if (!t) return
  switch (f.kind) {
    case 'output':
      if (t.view.hidden && !t.unread) {
        t.unread = true
        $('[data-tab="' + t.id + '"]')?.classList.add('unread')
      }
      return t.output(f.data || '')
    case 'ready':
      t.ready(f.meta as Host)
      if (!t.req.local) panels.connected(t)
      startMore(t.id)
      desk.paint(false)
      if (t.host.id && !inventoryRefresh) inventoryRefresh = window.setTimeout(() => void attempt(reload), 65)
      if (desk.current === t && !settings.open) {
        if (fileOnly(t.host.protocol)) page('transfer')
        else if (
          !$('#sessionView').hidden &&
          !$('dialog[open]') &&
          document.activeElement !== $('#command') &&
          document.activeElement !== $('#addr')
        )
          t.focus()
      }
      break
    case 'prompt':
      composer.stopSync(true)
      prompts = prompts.then(async () => {
        if (!desk.tabs.has(t.id) || t.state === 'ended') return
        try {
          await ask(f.meta as Prompt)
        } catch (e) {
          toast(e, true)
        }
      })
      break
    case 'warning':
      toast(f.data, true)
      break
    case 'end':
      ended(t, f.data || '', !!(f.meta as { retryable?: boolean } | undefined)?.retryable)
      break
  }
}
function waitForConnection(t: Tab, same: boolean) {
  t.placeholder = true
  t.end(
    same ? '已恢复标签，等待连接' : '登录信息已更改，请确认后再连接',
    () => reconnect(t),
    undefined,
    '连接',
  )
}
async function boot() {
  wireIcons()
  const init = await call<{ data: Snapshot; version: string; warning?: string; pending?: Transfer[] }>('init')
  data = init.data
  version = init.version
  size = data.settings.size
  if (data.settings.wallpaper === 'custom')
    custom = await call<string>('image').catch(() => {
      toast('无法打开自定义背景', true)
      return ''
    })
  $('#nav').innerHTML = pages
    .map(
      ([key, label, g]) =>
        `<button data-action="${key}" title="${label}">${icon(g)}<span>${label}</span></button>`,
    )
    .join('')
  $$('#nav button').forEach(
    (b, i) =>
      (b.onclick = () => {
        const key = pages[i][0]
        if (key === 'settings') preferences()
        else page(key)
      }),
  )
  const openForwards = () => void attempt(() => forwards(() => desk.all, desk.current))
  desk = new Desk({
    forwards: openForwards,
    close: (t) => void attempt(() => closeTab(t)),
    duplicate,
    add: () => local(),
    sidebar,
    changed,
    settings: () => preferences(),
    editor: () => void library.edit(),
  })
  $('#spaces').onclick = () =>
    void attempt(() =>
      spaces({
        desk,
        hosts: () => data.hosts,
        make: makeTab,
        wait: waitForConnection,
        before: () => {
          composer.clearScope()
          page('sessionView')
        },
        start: (tabs) => {
          for (const t of desk.all) t.setFont(size)
          pending.push(...tabs)
          startMore()
        },
      }),
    )
  library = new Library({
    forwards: openForwards,
    data: () => data,
    reload,
    connect: openHost,
    connectMany: (hosts) => {
      if (desk.tabs.size + hosts.length > 128) {
        toast('最多同时打开 128 个标签页')
        return
      }
      page('sessionView')
      composer.stopSync(true)
      for (const h of hosts) {
        const t = makeTab({ profile: h.id }, h)
        desk.tabs.set(t.id, t)
        desk.layout.add(t.id)
        t.setFont(size)
        pending.push(t)
      }
      desk.render()
      startMore()
    },
    active: () => desk.current?.host.id || '',
    ids: () => new Set(desk.all.filter((t) => t.state === 'ready').map((t) => t.host.id)),
  })
  panels = new Panels({
    settings: () => data.settings,
    monitorSettings: () => preferences(9),
    logSettings: () => preferences(8),
    tabs: () => desk.all,
    current: () => desk.current,
    page: () => currentPage,
    open: () => void library.edit(),
    terminal: (id) => desk.select(id),
    status,
  })
  for (const job of init.pending || []) panels.progress(job)
  settings = new Preferences({
    flush: () => workspace.flush(),
    exitAfterRestore: () => {
      workspace.suspend()
      window.runtime.Quit()
    },
    data: () => data,
    custom: () => custom,
    version,
    reload,
    updated: switchMode,
    restore: () => {
      nav()
      panels.show(currentPage)
      if (currentPage === 'sessionView') desk.current?.focus()
    },
  })
  composer = new Composer(
    () => desk.all,
    () => desk.current,
    () => data.settings,
    () => preferences(3),
    () =>
      new Set(
        desk.layout.panes.filter((p) => !desk.layout.zoom || p.id === desk.layout.zoom).map((p) => p.current),
      ),
  )
  $('#min').onclick = () => window.runtime.WindowMinimise()
  $('#maximize').onclick = () => window.runtime.WindowToggleMaximise()
  $('#exit').onclick = () => void workspace.flush().then(() => window.runtime.Quit())
  // A per-monitor DPI change need not resize the CSS box. Let xterm refresh
  // its cell metrics first, then fit only visible panes on the next frame.
  function watchResolution() {
    const media = matchMedia(`(resolution: ${window.devicePixelRatio}dppx)`)
    media.addEventListener(
      'change',
      () => {
        watchResolution()
        desk.all.forEach((t) => t.resize())
      },
      { once: true },
    )
  }
  watchResolution()
  window.addEventListener('pagehide', () => void workspace.flush())
  $('#local').onclick = () => local()
  $('#shells').onclick = () =>
    popup(
      $('#shells'),
      ['powershell', 'cmd', 'pwsh'].map((shell) => ({
        label: shellName(shell),
        icon: 'terminal',
        run: () => local(shell),
      })),
    )
  $('#theme').onclick = () =>
    void attempt(async () => {
      const s = { ...data.settings }
      s.theme = s.theme === 'dark' ? 'light' : 'dark'
      await call('preferences', { settings: s })
      switchMode(s, custom)
    })
  $('#quick').onsubmit = (e) => {
    e.preventDefault()
    const addr = $<HTMLInputElement>('#addr')
    if (!addr.value.trim()) {
      addr.focus()
      return
    }
    void attempt(() => {
      const params = parseQuick(addr.value)
      const h = { ...blankHost(), ...params, name: params.host! }
      openTab(
        { host: params, choice: params.protocol?.startsWith('ftp') ? 'independent' : library.choice },
        h,
      )
      addr.value = ''
      library.setChoice('')
    })
  }
  document.addEventListener('keydown', (e) => {
    if (e.defaultPrevented || (e.target instanceof Element && e.target.closest('.xterm'))) return
    if (shortcut(e)) e.preventDefault()
  })
  window.addEventListener(
    'keydown',
    (e) => {
      if (
        e.key === 'F5' ||
        (e.ctrlKey &&
          !e.shiftKey &&
          e.key.toLowerCase() === 'r' &&
          !(e.target as Element)?.closest?.('.xterm'))
      )
        e.preventDefault()
    },
    true,
  )
  switchMode(data.settings, custom)
  const saved = await workspace.read(data.settings)
  if (saved?.root) {
    const skipped = revive(desk.layout, saved, data.hosts, (req, host, same) => {
      const t = makeTab(req, host)
      desk.tabs.set(t.id, t)
      if (data.settings.startup === 'connect' && same) pending.push(t)
      else waitForConnection(t, same)
      return t.id
    })
    if (skipped) toast(`已跳过 ${skipped} 个被删除的会话`)
  }
  library.list()
  desk.render()
  page('sessionView')
  document.body.classList.add('ready')
  if (init.warning) toast(init.warning, true)
  scheduleUpdates(data.settings.checkDaily)
  void stream().catch((e) => toast('连接引擎已停止 · ' + errText(e), true))
  startMore()
}
void boot().catch((e) => {
  const alert = document.createElement('div')
  alert.className = 'fatal'
  alert.textContent = 'XTerm Pro 无法启动 · ' + errText(e)
  document.body.append(alert)
})
