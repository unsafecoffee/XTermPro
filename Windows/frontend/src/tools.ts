import { call, bytes, errText, uid, type Directory, type Entry, type Transfer } from './api.ts'
import { action, esc, icon, toast, tool, $, $$, modal, field, textField, selected, attempt } from './ui.ts'
import type { Tab } from './terminal.ts'
import { conflictMenu, distribute, editRemote, peer, jobContent } from './transfers.ts'
import { confirmBox, popup, type Item } from './ui.ts'
import { recordings } from './recordings.ts'

import { LocalBrowser, RemoteLocations, permissions } from './browse.ts'
import { fileGrid, fileName, fileTick, searchFiles } from './filegrid.ts'
import { FileFilter } from './filterfiles.ts'
import { Monitor } from './monitor.ts'
import type { Settings } from './api.ts'
export type Page = 'sessionView' | 'transfer' | 'monitor' | 'logs'
type ToolHooks = {
  settings: () => Settings
  monitorSettings: () => void
  tabs: () => Tab[]
  current: () => Tab | undefined
  page: () => Page
  open: () => void
  terminal: (id: string) => void
  status: () => void
  logSettings: () => void
}

export class Panels {
  private filter?: FileFilter
  private disposeGrid?: () => void
  private listing = ''
  private local = new LocalBrowser()
  private locations = new RemoteLocations()
  activeFile = ''
  private metrics: Monitor
  transfers = new Map<string, Transfer>()
  private refreshID = 0

  private fileList?: Directory
  private conflict = 'rename'
  private namesOnly = false
  private refreshJobs = 0
  private refreshDownloads = 0
  constructor(private hooks: ToolHooks) {
    this.metrics = new Monitor({ ...hooks, configure: hooks.monitorSettings })
    window.runtime.OnFileDrop((x, y, paths) => {
      if ($('dialog[open]') || !$('#settings').hidden) return
      const el = document.elementFromPoint(x, y)
      const tab = el?.closest<HTMLElement>('.tab-view')
      if ((!tab && !el?.closest('#transfer')) || el?.closest('#localBrowser')) return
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
    const label = (t: Tab) => t.title === t.host.host ? t.description : t.title + ' · ' + t.description
    return `<select class="target-list" aria-label="目标会话">${tabs.map((t) => `<option value="${t.id}" ${selected(t.id === choice)}>${esc(label(t))}</option>`).join('')}</select>`
  }
  private empty(base: HTMLElement, title: string, detail: string) {
    base.innerHTML = `<div class="center-empty">${icon('server')}<h2>${esc(title)}</h2><p>${esc(detail)}</p>${action('new', 'plus', '新建会话', 'primary')}</div>`
    $('button', base).onclick = this.hooks.open
  }
  private releaseListing() {
    this.filter?.dispose()
    this.filter = undefined
    this.disposeGrid?.()
    this.disposeGrid = undefined
    if (this.listing) {
      void call('cancelFilter', { kind: 'directory', token: this.listing }).catch(() => {})
      this.listing = ''
    }
    this.fileList = undefined
  }
  pause() {
    this.releaseListing()
    this.metrics.show(false)
    ++this.refreshID
  }
  meter() {
    this.metrics.drawMeter()
  }
  private previousTab = ''
  activate() {
    const id = this.hooks.current()?.id || ''
    if (id === this.previousTab) return
    this.previousTab = id
    this.metrics.refresh()
  }
  show(page: Page) {
    if (page !== 'transfer') this.releaseListing()
    this.metrics.show(page === 'monitor', page === 'sessionView')
    ++this.refreshID
    if (page === 'transfer') {
      const t = this.hooks.current()
      if (t && !t.req.local && t.state === 'ready') this.activeFile = t.id
      this.files()
    }
    if (page === 'logs') this.logs()
  }
  exited(...ids: string[]) {
    this.metrics.refresh()
    if (this.hooks.page() === 'transfer' && ids.includes(this.activeFile)) this.files()
  }
  connected(t: Tab) {
    this.metrics.refresh()
    if (
      this.hooks.page() === 'transfer' &&
      (!this.tab(this.activeFile) || this.tab(this.activeFile)?.state !== 'ready')
    ) {
      this.activeFile = t.id
      this.files()
    }
  }
  private files() {
    this.releaseListing()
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
      <span class="stretch"></span><button id="localToggle">${icon('laptop')}本地</button>${action('distribute', 'send', '多机分发')}${action('uploadFolder', 'folderUp', '上传目录')}${action('upload', 'upload', '上传文件', 'primary')}</div>
      <div class="file-browser"><section id="localBrowser" hidden></section><section class="remote-side"><form class="path-bar">${tool('up', 'back', '上级目录')}${tool('home', 'closed', '登录目录')}
        <input id="path" aria-label="远端目录" spellcheck="false" autocomplete="off" placeholder="输入绝对路径后按 Enter">
        ${tool('places', 'star', '目录收藏和最近访问')}${tool('cwd', 'terminal', '跟随终端目录')}${tool('refresh', 'refresh', '刷新')}${tool('folder', 'addFolder', '新建目录')}</form>
      <div class="remote-grid"></div></section></div>
      <div class="transfer-status"><span id="fileCount"></span><span id="fileTip">双击编辑文本 · 支持拖入目录</span>${conflictMenu(this.conflict)}</div><div id="jobs"></div>`
    this.local.mount(async (items, revision) => {
      if (!this.fileList || this.activeFile !== t.id) throw Error('请先打开远端目录')
      await call('panelUp', {
        id: t.id,
        items,
        revision,
        dir: this.fileList.path,
        conflict: this.conflict,
      })
    })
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
    $('[data-action=places]', page).onclick = () =>
      void attempt(() => this.locations.show(t, $('[data-action=places]', page), go))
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
  private async list(t: Tab, dir: string, mode: 'initial' | 'follow' | 'explicit' = 'explicit', reveal = '') {
    this.releaseListing()
    const k = ++this.refreshID
    const root = $('.remote-grid'),
      path = $<HTMLInputElement>('#path')
    $('.file-actions', root.parentElement!)?.remove()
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
      this.listing = uid()
      const value = await call<Directory>('list', { id: t.id, dir, token: this.listing })
      if (k !== this.refreshID) return
      this.listing = ''
      this.fileList = value
      this.locations.remember(t, value.path)
      t.fileDir = path.value = value.path
      root.innerHTML = '<div id="entries"></div>'
      const modified = new Intl.DateTimeFormat('sv-SE', {
        year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit',
        minute: '2-digit', second: '2-digit', hourCycle: 'h23',
      })
      const entries = $('#entries', root)
      const rows = value.entries
      const more = () => {
        if (!rows.length) {
          entries.innerHTML = `<div class="empty-folder">${icon('folder')}空目录 · 可将文件拖到这里上传</div>`
          return
        }
        let index = entries.childElementCount
        const stop = Math.min(index + 150, rows.length)
        let html = ''
        while (index < stop) {
          const i = index++,
            entry = rows[i]
          const stamp = entry.modified > 0 ? modified.format(entry.modified) : '—'
          const hint = entry.name + ' · ' + stamp + (entry.mode ? ' · ' + entry.mode : '')
          html += `<div class="file-line file-row${entry.dir ? ' folder-entry' : ''}" draggable="${!entry.link}" data-index="${i}">
          <button data-action="open" title="${esc(hint)}" aria-label="${esc(entry.name)}">${icon(entry.dir ? 'folder' : entry.link ? 'move' : 'file')}${fileName(entry.name)}</button>
          <span class="file-size">${entry.dir ? '' : bytes(entry.size)}</span><span class="file-date">${esc(stamp)}</span>
          <div class="row-tools">${entry.link ? '' : tool('download', 'down', entry.dir ? '下载整个目录' : '下载到本机')}${tool('fileMenu', 'more', '更多操作')}</div>${fileTick(entry)}</div>`
        }
        entries.insertAdjacentHTML('beforeend', html)
      }
      const grid = fileGrid('remote', root, entries, rows, more, {
        filter: () => {
          if (this.filter) this.filter.toggle()
          else
            this.filter = new FileFilter({
              id: t.id,
              dir: value.path,
              original: root,
              grid,
              peers: () => this.remotes(),
              revision: () => this.local.view?.revision || '',
              live: () => k === this.refreshID && this.activeFile === t.id,
            })
        },
        dragOut: async (items) => {
          if (k !== this.refreshID || this.activeFile !== t.id) throw Error('目录已改变，请重新选择')
          await call('transferFiltered', { id: t.id, dir: value.path, kind: 'drag', items })
        },
        search: () =>
          searchFiles(t.id, value.path, (path, name) => {
            if (k === this.refreshID) void this.list(t, path, 'explicit', name)
          }),
        edit: async (items) => {
          if (
            (await editRemote(
              t,
              items.map((v) => v.name),
            )) &&
            k === this.refreshID
          )
            await this.list(t, value.path)
        },
        transfer: async (items) => {
          if (k !== this.refreshID || this.activeFile !== t.id) throw Error('远端目录已改变，请重新选择')
          const revision = this.local.view?.revision || '',
            conflict = this.conflict
          if (
            conflict === 'replace' &&
            !(await confirmBox(
              '覆盖本地同名文件？',
              '将下载 ' + items.length + ' 项。目录中的其他文件会保留。',
              '继续',
              true,
            ))
          )
            return
          await call('panelDown', { id: t.id, items, dir: value.path, revision, conflict })
        },
      })
      this.disposeGrid = grid.dispose
      const view = $('[data-action=namesOnly]', grid.bar)
      view.setAttribute('aria-controls', 'entries')
      const applyView = () => {
        root.parentElement!.classList.toggle('names-only', this.namesOnly)
        view.setAttribute('aria-pressed', String(this.namesOnly))
        view.title = this.namesOnly ? '显示大小和修改时间' : '仅名称，按窗口宽度分栏'
        view.innerHTML = icon(this.namesOnly ? 'rows' : 'grid')
      }
      view.onclick = () => {
        // Reflow the existing rows. No directory request, re-sort or loss of selection.
        const top = root.getBoundingClientRect().top
        const first = document.elementFromPoint(root.getBoundingClientRect().left + 16, top + 2)
          ?.closest<HTMLElement>('#entries [data-index]')
        this.namesOnly = !this.namesOnly
        applyView()
        if (first) root.scrollTop += first.getBoundingClientRect().top - top
      }
      applyView()
      if (reveal) {
        const at = rows.findIndex((item) => item.name === reveal)
        if (at > 149) {
          const row = rows.splice(at, 1)[0]
          rows.unshift(row)
          entries.replaceChildren()
          more()
        }
        const hit = entries.children[at > 149 ? 0 : at]
        hit?.classList.add('picked')
        hit?.scrollIntoView({ block: 'center' })
      }
      const edit = async (name: string) => {
        if ((await editRemote(t, name)) && k === this.refreshID) await this.list(t, dir || value.path)
      }
      const download = async (file: Entry) => {
        if (this.conflict === 'replace' && !(await confirmBox(
          '覆盖本地同名文件？',
          '下载结束并通过校验后会替换同名文件。目录中的其他文件会保留。',
          '继续',
          true,
        ))) return
        if (k !== this.refreshID) return
        await call('download', {
          revision: this.local.view?.revision || '',
          id: t.id,
          dir: value.path,
          name: file.name,
          kind: file.dir ? 'folder' : 'file',
          conflict: this.conflict,
        })
      }
      const open = (file: Entry) => {
        if (file.link) return toast('链接不会被自动跟随，请使用实际路径')
        if (file.dir) return this.list(t, (value.path === '/' ? '' : value.path) + '/' + file.name)
        return edit(file.name)
      }
      const fileAt = (el: Element) => rows[Number(el.closest<HTMLElement>('[data-index]')?.dataset.index)]
      const menu = (anchor: HTMLElement | MouseEvent, file: Entry) => {
        const items: Item[] = []
        if (!file.link) {
          items.push(
            { label: file.dir ? '打开目录' : '编辑文本', icon: file.dir ? 'open' : 'edit', run: () => open(file) },
            { label: file.dir ? '下载整个目录' : '下载到本机', icon: 'down', run: () => download(file) },
          )
        }
        items.push({ label: '重命名', icon: 'move', run: () => this.change(t, file.name) })
        if (file.mode && !file.link)
          items.push({ label: '修改权限 · ' + file.mode, icon: 'lock', run: async () => {
            if ((await permissions(t, file, value.path)) && k === this.refreshID)
              await this.list(t, value.path)
          } })
        items.push({ label: '复制名称', icon: 'copy', divider: true, run: () => window.runtime.ClipboardSetText(file.name) })
        popup(anchor, items.map((item) => ({
          ...item, run: () => {
            if (k !== this.refreshID || this.activeFile !== t.id) throw Error('目录已改变，请重新选择')
            return item.run()
          },
        })))
      }
      entries.oncontextmenu = (e) => {
        const file = fileAt(e.target as Element)
        if (!file) return
        e.preventDefault()
        menu(e, file)
      }
      entries.ondblclick = (e) => {
        const el = (e.target as Element).closest<HTMLElement>('button[data-action=open]')
        if (!el) return
        const file = fileAt(el)
        if (!file.dir && !file.link) void attempt(() => edit(file.name))
      }
      entries.onclick = (e) => {
        const el = (e.target as Element).closest<HTMLElement>('[data-action]')
        if (!el) return
        const file = fileAt(el)
        if (el.dataset.action === 'fileMenu') menu(el, file)
        else if (el.dataset.action === 'download') void attempt(() => download(file))
        else if (file.dir || file.link || e.detail === 0) void attempt(() => open(file))
      }
      $('#fileCount').textContent = `${rows.length} 项`
    } catch (e) {
      if (k !== this.refreshID) return
      this.listing = ''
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
    if (j.direction === 'down' && j.status === 'done' && this.local.view) {
      clearTimeout(this.refreshDownloads)
      this.refreshDownloads = window.setTimeout(() => {
        if (this.hooks.page() === 'transfer' && this.local.view) void this.local.navigate('refresh')
      }, 100)
    }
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
        if (op === 'retry' && !session) throw Error('请先连接原服务器 · ' + job.peer)
        if (
          op === 'retry' &&
          !job.session &&
          !(await confirmBox(
            '继续上次的传输？',
            [job.name, job.peer, '继续使用原来的路径和同名处理方式。'].join(' · '),
            '继续传输',
          ))
        )
          return
        if (op !== 'hide') await call(op, { id, name: session?.id || '' })
        if (op === 'hide' || op === 'discardJob') {
          this.transfers.delete(id)
          this.jobs()
        }
      })
    }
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
