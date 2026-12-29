import { call, bytes, errText, type Directory, type Transfer } from './api.ts'
import { action, esc, icon, toast, tool, $, $$, modal, field, textField, selected, attempt } from './ui.ts'
import type { Tab } from './terminal.ts'
import { conflictMenu, distribute, editRemote, peer, jobContent } from './transfers.ts'
import { confirmBox } from './ui.ts'
import { recordings } from './recordings.ts'

export type Page = 'sessionView' | 'transfer' | 'monitor' | 'logs'
type ToolHooks = {
  tabs: () => Tab[]
  current: () => Tab | undefined
  page: () => Page
  open: () => void
  terminal: (id: string) => void
  status: () => void
  logSettings: () => void
}

export class Panels {
  activeFile = ''
  monitorID = ''
  transfers = new Map<string, Transfer>()
  private refreshID = 0
  private statsID = 0
  private ticker = 0
  private cpu = new Map<string, number[]>()
  private fileList?: Directory
  private conflict = 'rename'
  private refreshJobs = 0
  constructor(private hooks: ToolHooks) {
    window.runtime.OnFileDrop((x, y, paths) => {
      if ($('dialog[open]') || !$('#settings').hidden) return
      const el = document.elementFromPoint(x, y)
      const tab = el?.closest<HTMLElement>('.tab-view')
      if (!tab && !el?.closest('#transfer')) return
      const t = this.hooks.tabs().find((t) => t.id === (tab?.dataset.id || this.activeFile))
      if (t) void attempt(() => this.upload(t, paths, !!tab))
    }, true)
  }
  get running() {
    return [...this.transfers.values()].filter((job) => job.status === 'running').length
  }
  private remotes() {
    return this.hooks.tabs().filter((t) => !t.req.local && t.state === 'ready')
  }
  private tab(id: string) {
    return this.hooks.tabs().find((t) => t.id === id)
  }
  private picker(tabs: Tab[], choice: string) {
    return `<select class="target-list" aria-label="目标会话">${tabs.map((t) => `<option value="${t.id}" ${selected(t.id === choice)}>${esc(t.title + ' · ' + t.description)}</option>`).join('')}</select>`
  }
  private empty(base: HTMLElement, title: string, detail: string) {
    base.innerHTML = `<div class="center-empty">${icon('server')}<h2>${esc(title)}</h2><p>${esc(detail)}</p>${action('new', 'plus', '新建会话', 'primary')}</div>`
    $('button', base).onclick = this.hooks.open
  }
  pause() {
    clearTimeout(this.ticker)
    ++this.statsID
    ++this.refreshID
  }
  show(page: Page) {
    this.pause()
    if (page === 'transfer') {
      const t = this.hooks.current()
      if (t && !t.req.local && t.state === 'ready') this.activeFile = t.id
      this.files()
    }
    if (page === 'monitor') {
      const t = this.hooks.current()
      if (t?.host.protocol === 'ssh' && t.state === 'ready') this.monitorID = t.id
      this.monitor()
    }
    if (page === 'logs') this.logs()
  }
  exited(id: string) {
    this.cpu.delete(id)
    if (this.hooks.page() === 'transfer' && this.activeFile === id) this.files()
    if (this.hooks.page() === 'monitor' && this.monitorID === id) this.monitor()
  }
  connected(t: Tab) {
    if (
      this.hooks.page() === 'transfer' &&
      (!this.tab(this.activeFile) || this.tab(this.activeFile)?.state !== 'ready')
    ) {
      this.activeFile = t.id
      this.files()
    }
  }
  private files() {
    const page = $('#transfer')
    const tabs = this.remotes()
    const t = tabs.find((t) => t.id === this.activeFile) || tabs[0]
    this.fileList = undefined
    if (!t) {
      this.empty(page, '文件传输', '选择已连接的 SSH 会话，或新建 SFTP、FTP、FTPS 连接。')
      page.insertAdjacentHTML('beforeend', '<div id="jobs"></div>')
      this.jobs()
      return
    }
    this.activeFile = t.id
    const proto = t.host.protocol === 'ssh' ? 'sftp' : t.host.protocol
    page.innerHTML = `<div class="page-head"><h2>文件传输</h2><em>${proto.toUpperCase()}</em>${this.picker(tabs, t.id)}
      <span class="stretch"></span>${action('distribute', 'send', '多机分发')}${action('uploadFolder', 'folderUp', '上传目录')}${action('upload', 'upload', '上传文件', 'primary')}</div>
      <form class="path-bar">${tool('up', 'back', '上级目录')}${tool('home', 'closed', '登录目录')}
        <input id="path" aria-label="远端目录" spellcheck="false" autocomplete="off" placeholder="输入绝对路径后按 Enter">
        ${tool('cwd', 'terminal', '跟随终端目录')}${tool('refresh', 'refresh', '刷新')}${tool('folder', 'addFolder', '新建目录')}</form>
      <div class="remote-grid"></div>
      <div class="transfer-status"><span id="fileCount"></span><span>双击编辑文本 · 支持拖入目录</span>${conflictMenu(this.conflict)}</div><div id="jobs"></div>`
    const conflict = $<HTMLSelectElement>('select[name=conflict]', page)
    conflict.onchange = () => {
      this.conflict = conflict.value
    }
    $<HTMLSelectElement>('select', page).onchange = (e) => {
      this.activeFile = (e.target as HTMLSelectElement).value
      this.files()
    }
    const path = $<HTMLInputElement>('#path')
    const go = (d: string) => void this.list(t, d)
    $('form', page).onsubmit = (e) => {
      e.preventDefault()
      go(path.value)
    }
    $('[data-action=up]', page).onclick = () => go((t.fileDir || '/').replace(/\/[^/]*$/, '') || '/')
    $('[data-action=home]', page).onclick = () => go('')
    const follow = $('[data-action=cwd]', page)
    follow.hidden = t.host.protocol !== 'ssh'
    follow.onclick = () => void this.list(t, '', 'follow')
    $('[data-action=refresh]', page).onclick = () => go(t.fileDir)
    $('[data-action=upload]', page).onclick = () => void attempt(() => this.upload(t))
    $('[data-action=uploadFolder]', page).onclick = () =>
      void attempt(() => this.upload(t, undefined, false, 'folder'))
    $('[data-action=distribute]', page).onclick = () =>
      void attempt(() => distribute(this.remotes(), t, this.conflict))
    $('[data-action=folder]', page).onclick = () => void attempt(() => this.change(t))
    this.jobs()
    void this.list(t, t.fileDir, !t.fileDir && t.host.protocol === 'ssh' ? 'initial' : 'explicit')
  }
  private async list(t: Tab, dir: string, mode: 'initial' | 'follow' | 'explicit' = 'explicit') {
    const k = ++this.refreshID
    const root = $('.remote-grid'),
      path = $<HTMLInputElement>('#path')
    this.fileList = undefined
    path.value = dir
    root.innerHTML = '<div class="loading">正在读取远端目录…</div>'
    try {
      if (mode !== 'explicit') {
        dir = await call<string>('cwd', { id: t.id, dir: t.cwd })
        if (k !== this.refreshID) return
        if (!dir && mode === 'follow') {
          toast('此终端未报告工作目录，请在地址栏中选择路径。')
          dir = t.fileDir
        }
        path.value = dir
      }
      const value = await call<Directory>('list', { id: t.id, dir })
      if (k !== this.refreshID) return
      this.fileList = value
      t.fileDir = path.value = value.path
      root.innerHTML = `<div class="file-head file-line"><span>名称</span><span>大小</span><span>修改时间</span><span></span></div><div id="entries"></div>`
      const entries = $('#entries', root)
      const rows = value.entries
      let index = 0
      const more = () => {
        const stop = Math.min(index + 150, rows.length)
        let html = ''
        while (index < stop) {
          const i = index++,
            entry = rows[i]
          html += `<div class="file-line file-row" data-index="${i}">
          <button data-action="open" title="${esc(entry.name)}">${icon(entry.dir ? 'folder' : entry.link ? 'move' : 'file')}<span>${esc(entry.name)}</span></button>
          <span>${entry.dir ? '—' : bytes(entry.size)}</span><span>${entry.modified > 0 ? new Date(entry.modified).toLocaleString('zh-CN', { hour12: false }) : '—'}</span>
          <div>${tool('rename', 'move', '重命名')}${entry.link ? '' : (entry.dir ? tool('open', 'open', '打开目录') : tool('edit', 'edit', '编辑文本')) + tool('download', 'down', entry.dir ? '下载整个目录' : '下载到本机')}</div></div>`
        }
        entries.insertAdjacentHTML('beforeend', html)
      }
      if (!rows.length)
        entries.innerHTML = `<div class="empty-folder">${icon('folder')}空目录 · 可将文件拖到这里上传</div>`
      else more()
      root.onscroll = () => {
        if (root.scrollTop + root.clientHeight > root.scrollHeight - 220 && index < rows.length) more()
      }
      const edit = async (name: string) => {
        if ((await editRemote(t, name)) && k === this.refreshID) await this.list(t, dir || value.path)
      }
      entries.ondblclick = (e) => {
        const el = (e.target as HTMLElement).closest<HTMLElement>('button[data-action=open]')
        if (!el) return
        const file = rows[Number(el.closest<HTMLElement>('[data-index]')!.dataset.index)]
        if (!file.dir && !file.link) void attempt(() => edit(file.name))
      }
      entries.onclick = (e) => {
        const el = (e.target as HTMLElement).closest<HTMLElement>('[data-action]')
        if (!el) return
        const file = rows[Number(el.closest<HTMLElement>('[data-index]')!.dataset.index)]
        if (el.dataset.action === 'rename') void attempt(() => this.change(t, file.name))
        else if (file.link) toast('链接不会被自动跟随，请使用实际路径')
        else if (el.dataset.action === 'download')
          void attempt(async () => {
            if (
              this.conflict === 'replace' &&
              !(await confirmBox(
                '覆盖本地同名文件？',
                '下载结束并通过校验后会替换同名文件。目录中的其他文件会保留。',
                '继续',
                true,
              ))
            )
              return
            await call('download', {
              id: t.id,
              dir: value.path,
              name: file.name,
              kind: file.dir ? 'folder' : 'file',
              conflict: this.conflict,
            })
          })
        else if (file.dir) void this.list(t, (t.fileDir === '/' ? '' : t.fileDir) + '/' + file.name)
        else if (el.dataset.action === 'edit' || e.detail === 0) void attempt(() => edit(file.name))
      }
      $('#fileCount').textContent = `${rows.length} 项`
    } catch (e) {
      if (k !== this.refreshID) return
      root.textContent = ''
      root.innerHTML = `<div class="loading red">${esc(errText(e))}</div>`
      $('#fileCount').textContent = '目录不可用，请检查路径和访问权限。'
    }
  }
  private async change(t: Tab, name = '') {
    if (!this.fileList) throw Error('请先打开一个可用目录')
    const dir = t.fileDir
    if (
      await modal({
        title: name ? '重命名' : '新建目录',
        icon: name ? 'edit' : 'addFolder',
        body: field('名称', textField(name, 'name', '', 'required')),
        save: async (f) => {
          const text = String(new FormData(f).get('name') || '')
          await call('fileOp', { id: t.id, kind: name ? 'rename' : 'mkdir', dir, name: name || text, text })
        },
      })
    )
      await this.list(t, dir)
  }
  private async upload(t: Tab, paths?: string[], onTerm = false, kind = 'files') {
    if (t.req.local || t.state !== 'ready') throw Error('请先打开一个远程会话')
    if (!onTerm && !this.fileList) throw Error('请先打开一个可用目录')
    let dir = t.fileDir
    if (onTerm && t.host.protocol === 'ssh') {
      dir = await call<string>('cwd', { id: t.id, dir: t.cwd })
    }
    if (!dir) dir = (await call<Directory>('list', { id: t.id, dir: '' })).path
    // Dropped files are confirmed once, by the native host dialog.
    await call('upload', { id: t.id, dir, paths, kind, conflict: onTerm ? 'rename' : this.conflict })
  }
  progress(j: Transfer) {
    const before = this.transfers.get(j.id)
    this.transfers.set(j.id, j)
    if (!before || before.status !== j.status) this.hooks.status()
    if (j.status === 'failed') toast(j.name + ' · ' + j.error, true)
    if (j.status === 'done' && j.skipped === 0 && this.running === 0)
      toast(j.name + ' 已' + (j.direction === 'up' ? '上传' : '下载') + '并校验')
    if (this.transfers.size > 100) {
      const first = [...this.transfers.values()].find((v) => v.status === 'done' || v.status === 'cancelled')
      if (first) {
        this.transfers.delete(first.id)
        $('#jobs [data-job="' + first.id + '"]')?.remove()
      }
    }
    if (this.hooks.page() !== 'transfer') return
    this.jobs(j)
    const t = this.tab(j.session)
    if (t && t.id === this.activeFile && j.status === 'done' && j.direction === 'up') {
      clearTimeout(this.refreshJobs)
      this.refreshJobs = window.setTimeout(() => {
        if (this.hooks.page() === 'transfer' && this.activeFile === t.id && $('#path') && t.state === 'ready')
          void this.list(t, t.fileDir)
      }, 100)
    }
  }
  private jobs(update?: Transfer) {
    const panel = $('#jobs')
    if (!panel) return
    panel.hidden = !this.transfers.size
    if (!update) panel.innerHTML = ''
    for (const job of update ? [update] : this.transfers.values()) {
      let row = $('[data-job="' + job.id + '"]', panel)
      if (!row) {
        row = document.createElement('div')
        row.className = 'job'
        row.dataset.job = job.id
        panel.prepend(row)
      }
      if (row.dataset.state === job.status && job.status === 'running') {
        const next = document.createElement('div')
        next.innerHTML = jobContent(job)
        const pieces = Array.from(next.children)
        for (const i of [1, 2, 3]) row.children[i].replaceWith(pieces[i])
      } else {
        row.innerHTML = jobContent(job)
        row.dataset.state = job.status
      }
    }
    panel.onclick = (e) => {
      const btn = (e.target as HTMLElement).closest<HTMLElement>('button[data-action]')
      const id = btn?.closest<HTMLElement>('[data-job]')?.dataset.job
      if (!btn || !id) return
      const job = this.transfers.get(id)
      if (!job) return
      void attempt(async () => {
        const op = btn.dataset.action!
        const session = this.remotes().find((t) => peer(t) === job.peer)
        if (op !== 'hide') await call(op, { id, name: session?.id || '' })
        if (op === 'hide' || op === 'discardJob') {
          this.transfers.delete(id)
          this.jobs()
        }
      })
    }
  }
  private monitor() {
    const page = $('#monitor'),
      tabs = this.remotes().filter((t) => t.host.protocol === 'ssh')
    const t = tabs.find((t) => t.id === this.monitorID) || tabs[0]
    this.pause()
    if (!t) {
      this.empty(page, '服务器监控', '连接 Linux SSH 终端后可以查看 CPU、内存和磁盘使用情况。')
      return
    }
    this.monitorID = t.id
    page.innerHTML = `<div class="page-head"><h2>服务器监控</h2>${this.picker(tabs, t.id)}<span class="stretch"></span>${tool('refresh', 'refresh', '刷新')}</div>
      <div class="stats-grid"></div><div class="stats-note">正在获取 Linux 系统指标…</div>`
    $<HTMLSelectElement>('select', page).onchange = (e) => {
      this.monitorID = (e.target as HTMLSelectElement).value
      this.monitor()
    }
    const k = this.statsID
    let busy = false
    const tick = async () => {
      if (busy || k !== this.statsID) return
      clearTimeout(this.ticker)
      busy = true
      try {
        const stats = await call<Record<string, number[]>>('stats', { id: t.id })
        if (k !== this.statsID) return
        const cpu = stats.CPU || [],
          prev = this.cpu.get(t.id)
        const diff = prev ? cpu[0] - prev[0] : 0
        this.cpu.set(t.id, cpu)
        const usage = prev && diff > 0 ? 100 * (1 - (cpu[1] - prev[1]) / diff) : NaN
        const disk = stats.DISK || [],
          mem = stats.MEM || []
        const metric = (g: 'cpu' | 'ram' | 'disk', name: string, n: number, detail: string) => {
          const p = Math.max(0, Math.min(100, n))
          return `<div class="card metric">${icon(g)} ${name}<strong>${Number.isFinite(p) ? p.toFixed(1) + '%' : '—'}</strong><progress value="${p || 0}" max="100"></progress><small>${esc(detail)}</small></div>`
        }
        $('.stats-grid', page).innerHTML =
          metric('cpu', 'CPU 使用率', usage, '负载 ' + (stats.LOAD || []).join('  ')) +
          metric(
            'ram',
            '内存占用',
            (100 * mem[1]) / mem[0],
            bytes(mem[1] * 1024) + ' / ' + bytes(mem[0] * 1024),
          ) +
          metric(
            'disk',
            '根目录磁盘',
            (100 * disk[1]) / disk[0],
            disk.length ? bytes(disk[1] * 1024) + ' / ' + bytes(disk[0] * 1024) : '暂无数据',
          )
        $('.stats-note', page).textContent =
          '上次刷新 ' + new Date().toLocaleTimeString('zh-CN') + '    ·    此页面打开时每 5 秒刷新'
        this.ticker = window.setTimeout(tick, prev ? 5000 : 1300)
      } catch (e) {
        if (k === this.statsID) $('.stats-note', page).textContent = errText(e)
      } finally {
        busy = false
      }
    }
    $('button', page).onclick = tick
    void tick()
  }
  logs(live = false) {
    const page = $('#logs'),
      tabs = this.hooks.tabs().filter((t) => t.isShell)
    let t = tabs.find((t) => t === this.hooks.current()) || tabs[0]
    const history = () => recordings(page, () => this.logs(true), this.hooks.logSettings)
    if (!t && !live) {
      history()
      return
    }
    if (!t) {
      this.empty(page, '终端日志', '打开一个终端后，可以查看、搜索和导出当前滚动缓冲区。')
      $('.center-empty', page).insertAdjacentHTML(
        'beforeend',
        action('archive', 'history', '历史日志', 'secondary'),
      )
      $('[data-action=archive]', page).onclick = history
      return
    }
    page.innerHTML = `<div class="page-head"><h2>终端日志</h2>${this.picker(tabs, t.id)}<span class="stretch"></span>
      ${action('archive', 'history', '历史日志')}${tool('refresh', 'refresh', '重新读取终端')}${action('export', 'down', '导出文本', 'secondary')}</div>
      <label class="search">${icon('search')}<input type="search" placeholder="筛选缓冲区中的行" aria-label="筛选日志"></label>
      <pre class="log-text"></pre><div class="stats-note">来自本次会话的终端滚动缓冲区，关闭标签后清除。导出前请检查敏感内容。</div>`
    $('[data-action=archive]', page).onclick = history
    const text = $('.log-text', page)
    let value = t.snapshot()
    const filter = () => {
      const q = $<HTMLInputElement>('input', page).value.toLowerCase()
      text.textContent = q
        ? value
            .split('\n')
            .filter((line) => line.toLowerCase().includes(q))
            .join('\n')
        : value
      text.scrollTop = text.scrollHeight
    }
    const sync = () => {
      value = t.snapshot()
      filter()
    }
    $<HTMLSelectElement>('select', page).onchange = (e) => {
      t = this.tab((e.target as HTMLSelectElement).value)!
      sync()
    }
    $('input', page).oninput = filter
    $('[data-action=refresh]', page).onclick = sync
    $('[data-action=export]', page).onclick = () =>
      void attempt(async () => {
        if (await call<boolean>('saveText', { text: text.textContent || '' })) toast('日志已导出')
      })
    filter()
  }
}
