import { call, bytes, type Directory, type Entry } from './api.ts'
import { $, attempt, esc, icon, tool, toast, popup, modal, field, textField } from './ui.ts'
import type { Tab } from './terminal.ts'
import { fileGrid, fileName, fileTick } from './filegrid.ts'

type LocalView = Directory & { revision: string; canUp: boolean }
export class LocalBrowser {
  view?: LocalView
  private queue = Promise.resolve()
  private upload?: (items: Entry[], revision: string) => Promise<void>
  mount(upload: (items: Entry[], revision: string) => Promise<void>) {
    this.upload = upload
    const toggle = $('#localToggle')
    toggle.onclick = () => void this.navigate(this.view ? 'close' : 'pick')
    this.render()
    if (this.view) void this.navigate('refresh')
  }
  navigate(kind: string, name = '') {
    const captured = this.view
    this.queue = this.queue
      .then(async () => {
        if (kind !== 'pick' && captured !== this.view && kind !== 'refresh' && kind !== 'close') return
        if (!this.view && kind !== 'pick') return
        const next = await call<LocalView | null>('localPanel', {
          kind,
          revision: this.view?.revision || '',
          name,
        })
        if (!next && kind === 'pick') return
        this.view = next || undefined
        this.render()
      })
      .catch((e) => {
        if (kind === 'refresh' || kind === 'close') {
          this.view = undefined
          this.render()
        }
        toast(e, true)
      })
    return this.queue
  }
  private render() {
    const root = $('#localBrowser')
    if (!root) return
    const v = this.view
    root.hidden = !v
    root.parentElement!.classList.toggle('dual', !!v)
    $('#localToggle').classList.toggle('chosen', !!v)
    $('#localToggle').title = v ? '收起本地面板' : '选择本地目录'
    root.innerHTML = ''
    if (!v) return
    root.innerHTML = `<div class="path-bar">${tool('upLocal', 'back', '本地上级目录')}<span title="${esc(v.path)}">${esc(v.path)}</span>${tool('rootLocal', 'folder', '更换本地目录')}${tool('reloadLocal', 'refresh', '刷新本地目录')}</div>
   <div class="local-grid"><div class="file-head">本地 · ${v.entries.length} 项 <span class="stretch"></span>上传 →</div><div class="local-entries"></div></div>`
    const rows = $('.local-entries', root)
    $('[data-action=rootLocal]', root).onclick = () => void this.navigate('pick')
    const up = $<HTMLButtonElement>('[data-action=upLocal]', root)
    up.disabled = !v.canUp
    up.onclick = () => void this.navigate('up')
    $('[data-action=reloadLocal]', root).onclick = () => void this.navigate('refresh')
    const more = () => {
      if (!v.entries.length) {
        rows.innerHTML = '<div class="empty-folder">空目录 · 可从右侧下载文件</div>'
        return
      }
      let i = rows.childElementCount
      const list = v.entries.slice(i, i + 120)
      rows.insertAdjacentHTML(
        'beforeend',
        list
          .map(
            (e) => `<div class="local-row" draggable="${!e.link}" data-index="${i++}">${fileTick(e)}
       <button type="button" data-action="enter" title="${esc(e.name)}" ${e.link ? 'disabled' : ''}>${icon(e.link ? 'move' : e.dir ? 'folder' : 'file')}${fileName(e.name)}</button>
       <small>${e.dir ? '' : bytes(e.size)}</small>${e.link ? '' : tool('push', 'right', e.dir ? '上传此目录' : '上传此文件')}</div>`,
          )
          .join(''),
      )
    }
    const scroll = $('.local-grid', root)
    fileGrid('local', scroll, rows, v.entries, more, { transfer: (items) => this.upload!(items, v.revision) })
    rows.onclick = (e) => {
      const b = (e.target as Element).closest<HTMLElement>('[data-action]')
      if (!b || this.view !== v) return
      const file = v.entries[Number(b.closest<HTMLElement>('[data-index]')?.dataset.index)]
      if (!file || file.link) return
      if (b.dataset.action === 'push') void attempt(() => this.upload!([file], v.revision))
      else if (file.dir) void this.navigate('enter', file.name)
      else if (e.detail === 2) void attempt(() => this.upload!([file], v.revision))
    }
  }
}
export async function permissions(t: Tab, entry: Entry, dir: string) {
  return modal({
    title: '文件权限',
    icon: 'lock',
    accept: '应用',
    body:
      `<p class="permission-title">${esc(entry.name)}</p><div class="mode-picker">
    ${['', '读取', '写入', '执行', ...['所有者', '用户组', '其他人'].flatMap((row, j) => [row, ...['读', '写', '执行'].map((k, i) => `<input aria-label="${row + k}" type="checkbox" data-bit="${8 - j * 3 - i}">`)])].map((v) => `<span>${v}</span>`).join('')}</div>` +
      field(
        '八进制权限',
        textField(entry.mode || '', 'mode', '例如 644', 'pattern="[0-7]{3}" maxlength="3" required'),
      ),
    init: (f) => {
      const mode = $<HTMLInputElement>('[name=mode]', f)
      const boxes = Array.from(f.querySelectorAll<HTMLInputElement>('[data-bit]'))
      mode.oninput = () => {
        for (const el of boxes) el.checked = !!(parseInt(mode.value, 8) & (1 << Number(el.dataset.bit)))
      }
      mode.dispatchEvent(new Event('input'))
      for (const box of boxes)
        box.onchange = () => {
          mode.value = boxes
            .reduce((n, v) => (v.checked ? n | (1 << Number(v.dataset.bit)) : n), 0)
            .toString(8)
            .padStart(3, '0')
        }
    },
    save: async (f) => {
      await call('fileOp', {
        id: t.id,
        kind: 'chmod',
        name: entry.name,
        text: new FormData(f).get('mode'),
        dir,
      })
    },
  })
}
export class RemoteLocations {
  private recent = new WeakMap<Tab, string[]>()
  remember(t: Tab, dir: string) {
    this.recent.set(t, [dir, ...(this.recent.get(t) || []).filter((p) => p !== dir)].slice(0, 14))
  }
  async show(t: Tab, anchor: HTMLElement, go: (d: string) => void) {
    const dir = t.fileDir
    const list = await call<string[]>('bookmarks', { id: t.id })
    if (!anchor.isConnected) return
    const saved = list.includes(dir)
    const recent = (this.recent.get(t) || []).filter((p) => !list.includes(p) && p !== dir)
    popup(anchor, [
      {
        icon: 'star',
        label: saved ? '取消收藏当前目录' : '收藏当前目录',
        run: async () => {
          if (!dir) throw Error('请先打开一个目录')
          await call('bookmarks', { id: t.id, dir, kind: saved ? 'remove' : 'add' })
          toast(saved ? '已取消收藏' : '已收藏当前目录')
        },
      },
      ...list.map((d, i) => ({
        label: d,
        divider: i === 0,
        icon: 'folder' as const,
        active: d === dir,
        run: () => go(d),
      })),
      ...recent.map((d, i) => ({ label: d, divider: i === 0, icon: 'history' as const, run: () => go(d) })),
    ])
  }
}
