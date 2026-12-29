import '@xterm/xterm/css/xterm.css'
import './style.css'
import './terminal.css'
import './panels.css'
import './preview.css'
import './preview5.css'
import './filterfiles.css'
import './compact.css'
import './directory.css'
import { ExecutionPanel } from './execution.ts'
import { OutWindows, satellite } from './satellite.ts'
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
import { $, $$, esc, icon, action, toast, attempt, popup, modal, wireIcons, type Glyph } from './ui.ts'
import { background } from './walls.ts'
import { spaces } from './spaces.ts'
import { forwards } from './forwards.ts'
import { Tab } from './terminal.ts'
import { Library, ask } from './library.ts'
import { SessionSidebar } from './sidebar.ts'
import { Desk } from './desk.ts'
import { Preferences } from './settings.ts'
import { binding, keyAction, quickKeys } from './keys.ts'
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
  bundledVersion = '',
  currentPage: Page = 'sessionView',
  custom = '',
  size: number,
  savedSize: number
let desk: Desk, library: Library, settings: Preferences, composer: Composer, panels: Panels
let sidebar: SessionSidebar
let prompts = Promise.resolve()
let checks: ExecutionPanel
let outWindows: OutWindows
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
  const profiles = new Map(data.hosts.map((h) => [h.id, h]))
  for (const t of desk.tabs.values()) {
    const h = profiles.get(t.host.id)
    if (
      h &&
      (t.host.palette !== h.palette || t.host.wallpaper !== h.wallpaper || t.host.labelColor !== h.labelColor)
    ) {
      Object.assign(t.host, { palette: h.palette, wallpaper: h.wallpaper, labelColor: h.labelColor })
      t.update(data.settings, size)
    }
  }
  desk.paint(false)
  library.list()
}
function switchMode(v: Settings, photo: string) {
  if (v.size !== savedSize) size = savedSize = v.size
  data.settings = v
  custom = photo
  background(v, photo)
  for (const t of desk.tabs.values()) t.update(v, size)
  $('#theme').innerHTML = icon(v.theme === 'dark' ? 'sun' : 'moon')
  $('#local kbd').textContent = binding(v, 'local')
  $('#syncInput').title =
    '同步键盘输入' + (binding(v, 'unsync') ? ' · ' + binding(v, 'unsync') + ' 停止' : '')
  $('#command').title =
    (binding(v, 'composer') ? binding(v, 'composer') + ' 聚焦 · ' : '') +
    'PageUp 按开头查找，Shift + Enter 换行。仅记录本次运行从输入栏发送的单行命令，行首空格跳过记录'
  if (!desk.layout.root) welcome()
  composer.update()
  workspace.configure(v)
  scheduleUpdates(!bundledVersion && v.checkDaily)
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
  panels?.meter()
}
function changed() {
  panels?.activate()
  workspace.changed()
  library.highlight()
  composer.status()
  status()
  if (!desk.layout.root) welcome()
}
function welcome() {
  const root = $('#welcome')
  const recent = data.hosts
    .filter((h) => h.last)
    .sort((a, b) => b.last - a.last)
    .slice(0, 4)
  const saved = recent.length ? recent : data.hosts.slice(0, 4)
  root.innerHTML = `<div class="start-scroll"><div class="home">
    <div class="start-actions">
      <h2>快速开始</h2>
      ${action('new', 'plus', '新建 SSH 会话', 'primary')}
      ${action('local', 'terminal', '本地终端')}
      ${action('files', 'folder', '文件传输')}
      ${action('import', 'up', '导入会话')}
      ${action('spaces', 'layers', '打开工作区')}
    </div>
    ${saved.length ? `<div class="start-recent">
      <div><h2>${recent.length ? '最近连接' : '已保存的会话'}</h2>${action('sessions', 'side', '全部会话', 'link')}</div>
      ${saved.map((h) => {
        const detail = (h.user ? h.user + '@' : '') + h.host + ' · ' + h.protocol.toUpperCase()
        return `<button data-saved="${esc(h.id)}" title="${esc(h.name + ' · ' + detail)}">
          ${icon('server')}<span>${esc(h.name)}<small>${esc(detail)}</small></span>${icon('next')}
        </button>`
      }).join('')}
    </div>` : `<div class="start-keys"><h2>常用快捷键</h2>${quickKeys(data.settings)}</div>`}
    <footer>${action('theme', 'paint', '主题与壁纸', 'link')}${action('keys', 'keyboard', '全部快捷键', 'link')}</footer>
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
      case 'sessions':
        if ($<HTMLInputElement>('#query').value || library.filter !== 'all') {
          $<HTMLInputElement>('#query').value = ''
          $('#all').click()
        }
        sidebar.show()
        break
      case 'spaces':
        $('#spaces').click()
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
  $<HTMLButtonElement>('#toggleSidebar').disabled = settings.open
  for (const button of $$('#nav button'))
    button.classList.toggle('chosen', button.dataset.action === (settings.open ? 'settings' : currentPage))
}
function windowControls() {
  const maximize = $('#maximize')
  $('#titlebar').ondblclick = (event) => {
    if (event.button === 0 && !(event.target as Element).closest('button, #quick, #nav, .caption'))
      window.runtime.WindowToggleMaximise()
  }
  $('#min').onclick = () => window.runtime.WindowMinimise()
  maximize.onclick = () => window.runtime.WindowToggleMaximise()
  $('#exit').onclick = () => void workspace.flush().then(() => window.runtime.Quit())

  // Also follow native window snapping, keyboard shortcuts and title-bar
  // double-clicks. Query once after a resize burst rather than on every drag.
  let delay = 0
  const refresh = async () => {
    const maximized = await window.runtime.WindowIsMaximised().catch(() => undefined)
    if (maximized === undefined) return
    maximize.title = maximized ? '还原' : '最大化'
    maximize.innerHTML = icon(maximized ? 'copy' : 'square')
  }
  window.addEventListener('resize', () => {
    clearTimeout(delay)
    delay = window.setTimeout(refresh, 140)
  })
  void refresh()
}
function page(id: Page) {
  sidebar.dismiss()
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
function preferences(index = 0) {
  if (settings.open) return
  sidebar.dismiss()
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
function openTab(req: Connect, h: Host, side?: Side, badge?: Tab['badge']) {
  if ($('dialog[open]')) return
  if (desk.tabs.size >= 128) {
    toast('最多同时打开 128 个标签页')
    return
  }
  page('sessionView')
  const t = makeTab(req, h)
  if (badge) t.restoreBadge(badge)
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
  next.restoreBadge(t.badge)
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
  outWindows.close(t)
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
const recentClosed: { host: Host; shell?: string; badge: Tab['badge'] }[] = []
function undoClose() {
  if (desk.tabs.size >= 128) return toast('最多同时打开 128 个标签页')
  const item = recentClosed.pop()
  if (!item) return toast('暂无可重新打开的标签')
  const h = item.host
  if (item.shell) return openTab({ local: true, shell: item.shell }, h, undefined, item.badge)
  const saved = h.id ? data.hosts.find((x) => x.id === h.id) : h
  if (
    !saved ||
    saved.user !== h.user ||
    saved.host !== h.host ||
    saved.port !== h.port ||
    saved.protocol !== h.protocol ||
    saved.credential !== h.credential
  )
    return toast('会话已删除或登录信息已改变，请从会话栏重新打开')
  openTab(
    h.id ? { profile: h.id } : { host: h, choice: h.credential || 'independent' },
    saved,
    undefined,
    item.badge,
  )
}
async function closeTab(t: Tab) {
  if (t.pinned) return toast('请先取消固定，再关闭标签')
  return closeSet([t])
}
async function closeSet(tabs: Tab[]) {
  tabs = tabs.filter((t) => !t.pinned && desk.layout.find(t.id))
  if (!tabs.length) return
  const active = tabs.filter((t) => t.state === 'ready')
  if (active.length && data.settings.confirmClose) {
    const ok = await modal({
      title: tabs.length > 1 ? `关闭 ${tabs.length} 个标签？` : '关闭活动会话？',
      icon: 'alert',
      danger: true,
      accept: '断开并关闭',
      body: `<p class="prompt-text">${esc(tabs.length === 1 ? tabs[0].title : active.length + ' 个活动会话中')} 正在运行的终端任务和文件传输可能中断。</p>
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
  const alive = tabs.filter((t) => desk.layout.find(t.id))
  for (const t of alive) {
    outWindows.close(t)
    recentClosed.push({
      host: { ...t.host },
      shell: t.req.local ? t.req.shell || 'powershell' : undefined,
      badge: t.badge,
    })
    if (recentClosed.length > 20) recentClosed.shift()
  }
  desk.removeSet(alive)
  panels.exited(...alive.map((t) => t.id))
  for (const t of alive) startMore(t.id)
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
  const op = keyAction(data.settings, e)
  if (!op) return false
  const t = desk.current
  switch (op) {
    case 'quick':
      sidebar.dismiss()
      $<HTMLInputElement>('#addr').select()
      break
    case 'local':
      local()
      break
    case 'new':
      void library.edit()
      break
    case 'settings':
      preferences()
      break
    case 'undo':
      undoClose()
      break
    case 'unsync':
      composer.stopSync(true)
      break
    case 'files':
      page('transfer')
      break
    default: {
      if (!t || currentPage !== 'sessionView') return false
      switch (op) {
        case 'composer':
          if (t.isShell) composer.focus()
          break
        case 'close':
          void attempt(() => closeTab(t))
          break
        case 'prev':
        case 'next': {
          const all = desk.layout.tabs
          desk.select(all[(all.indexOf(t.id) + (op === 'prev' ? -1 : 1) + all.length) % all.length])
          break
        }
        case 'duplicate':
          duplicate(t)
          break
        case 'right':
        case 'down':
          duplicate(t, op === 'right' ? 'right' : 'bottom')
          break
        case 'find':
          t.search()
          break
        case 'paste':
          void attempt(() => t.paste())
          break
        case 'copy':
          void attempt(() => t.copy())
          break
        case 'zoomIn':
        case 'zoomOut':
        case 'reset':
          zoom(op === 'zoomIn' ? 1 : op === 'reset' ? 0 : -1)
          break
      }
    }
  }
  return true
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
  if (f.kind === 'result' || f.kind === 'runDone') {
    checks.event(f)
    return
  }
  if (f.kind === 'progress') {
    panels.progress(f.meta as Transfer)
    return
  }
  const t = desk.tabs.get(f.id)
  if (!t) return
  switch (f.kind) {
    case 'window':
      outWindows.event(t, f)
      break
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
          !$('#sidebar').contains(document.activeElement) &&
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
  const init = await call<{ data: Snapshot; version: string; bundledVersion?: string; warning?: string; pending?: Transfer[] }>('init')
  data = init.data
  version = init.version
  bundledVersion = init.bundledVersion || ''
  size = savedSize = data.settings.size
  if (data.settings.wallpaper === 'custom')
    custom = await call<string>('image').catch(() => {
      toast('无法打开自定义背景', true)
      return ''
    })
  $('#nav').innerHTML = pages
    .map(
      ([key, label, g]) =>
        `<button data-action="${key}" title="${label}" aria-label="${label}">${icon(g)}<span>${label}</span></button>`,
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
    closeSet: (tabs) => void attempt(() => closeSet(tabs)),
    detach: (t) => void attempt(() => outWindows.open(t)),
    undo: undoClose,
    forwards: openForwards,
    close: (t) => void attempt(() => closeTab(t)),
    duplicate,
    add: () => local(),
    changed,
    settings: () => preferences(),
    editor: () => void library.edit(),
  })
  outWindows = new OutWindows(
    desk,
    () => data.settings,
    () => composer.clearScope(),
  )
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
    ids: () => new Set([...desk.tabs.values()].filter((t) => t.state === 'ready').map((t) => t.host.id)),
  })
  sidebar = new SessionSidebar(
    () => {
      if (settings?.open || $('dialog[open]')) return
      if (currentPage === 'sessionView' && desk.current?.isShell) desk.current.focus()
      else $('#toggleSidebar').focus()
    },
    () => library.reveal(),
  )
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
    bundledVersion,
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
  windowControls()
  checks = new ExecutionPanel(
    () => desk.all,
    () => composer.stopSync(true),
  )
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
          (settings.open || $('dialog[open]') || !keyAction(data.settings, e)) &&
          !(e.target as Element)?.closest?.('.xterm'))
      )
        e.preventDefault()
    },
    true,
  )
  switchMode(data.settings, custom)
  const saved = await workspace.read(data.settings)
  if (saved?.root) {
    const skipped = revive(desk.layout, saved, data.hosts, (req, host, same, props) => {
      const t = makeTab(req, host)
      t.restoreBadge(props)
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
  scheduleUpdates(!bundledVersion && data.settings.checkDaily)
  void stream().catch((e) => toast('连接引擎已停止 · ' + errText(e), true))
  startMore()
}
void (window.go.main.Satellite ? satellite() : boot()).catch((e) => {
  const alert = document.createElement('div')
  alert.className = 'fatal'
  alert.textContent = 'XTerm Pro 无法启动 · ' + errText(e)
  document.body.append(alert)
})
