import { call, uid, type Entry } from './api.ts'
import { $, $$, attempt, esc, icon, modal, textField, tool } from './ui.ts'

type Sort = 'name' | 'size' | 'modified'
type Side = 'local' | 'remote'
type Actions = {
  transfer: (entries: Entry[]) => Promise<void>
  edit?: (entries: Entry[]) => Promise<void>
  search?: () => Promise<void>
}
const mime = 'application/x-xtp-selection'
let dragging: { side: Side; token: string; from: HTMLElement; send: () => Promise<void> } | undefined
const cmp = new Intl.Collator('zh-CN', { numeric: true, sensitivity: 'base' })
const reset = () => {
  dragging = undefined
  $$('.file-target').forEach((el) => el.classList.remove('file-target'))
}
export function fileTick(item: Entry) {
  return `<input type="checkbox" aria-label="选择 ${esc(item.name)}" class="select-file" ${item.link ? 'disabled' : ''}>`
}

// Drag data contains only a nonce. Full paths and remote locations are
// captured from the same authenticated listing as the click handlers.
export function fileGrid(
  side: Side,
  scroll: HTMLElement,
  list: HTMLElement,
  rows: Entry[],
  draw: () => void,
  actions: Actions,
) {
  const parent = scroll.parentElement!
  $('.file-actions', parent)?.remove()
  const sorted = side === 'local' ? '本地' : '远端'
  const bar = document.createElement('div')
  bar.className = 'file-actions'
  bar.innerHTML = `<input type="checkbox" data-all aria-label="全选${sorted}"><select aria-label="${sorted}排序" name="order"><option value="name">名称</option><option value="modified">修改时间</option><option value="size">大小</option></select>${tool('order', 'back', '反向排序')}<span class="stretch"></span>${actions.search ? tool('searchFiles', 'search', '搜索此目录及子目录') : ''}${actions.edit ? tool('editSet', 'edit', '在多个标签中编辑选中文件') : ''}<button data-transfer class="link"></button>`
  parent.insertBefore(bar, scroll)
  const selection = new Set<Entry>()
  const all = $<HTMLInputElement>('[data-all]', bar)
  const send = $<HTMLButtonElement>('[data-transfer]', bar)
  const edit = $<HTMLButtonElement>('[data-action=editSet]', bar)
  let anchor = -1
  let reversed = false
  const count = rows.reduce((n, v) => n + Number(!v.link), 0)
  const selected = () => rows.filter((e) => selection.has(e))
  const paint = () => {
    all.checked = count > 0 && count === selection.size
    all.disabled = !count
    all.indeterminate = !!selection.size && !all.checked
    send.innerHTML =
      (side === 'local' ? icon('right') + '上传' : icon('down') + '下载') +
      (selection.size ? ' ' + selection.size : '')
    send.disabled = !selection.size
    if (edit) edit.disabled = !selection.size || selection.size > 12 || [...selection].some((v) => v.dir)
    for (const el of $$('[data-index]', list)) {
      const yes = selection.has(rows[Number(el.dataset.index)])
      el.classList.toggle('picked', yes)
      $<HTMLInputElement>('.select-file', el).checked = yes
    }
  }
  const more = () => {
    const start = list.childElementCount
    draw()
    if (!selection.size) return
    for (let i = start; i < list.childElementCount; i++) {
      const el = list.children[i] as HTMLElement
      const yes = selection.has(rows[Number(el.dataset.index)])
      el.classList.toggle('picked', yes)
      $<HTMLInputElement>('.select-file', el).checked = yes
    }
  }
  const sort = $<HTMLSelectElement>('[name=order]', bar)
  const flip = $('[data-action=order]', bar)
  const update = () => {
    const key = sort.value as Sort
    flip.classList.toggle('descending', reversed)
    rows.sort(
      (a, b) =>
        Number(b.dir) - Number(a.dir) ||
        (reversed ? -1 : 1) * ((key === 'name' ? 0 : a[key] - b[key]) || cmp.compare(a.name, b.name)),
    )
    anchor = -1
    scroll.scrollTop = 0
    list.replaceChildren()
    draw()
    paint()
  }
  sort.onchange = () => {
    reversed = sort.value !== 'name'
    update()
  }
  flip.onclick = () => {
    reversed = !reversed
    update()
  }
  all.onchange = () => {
    selection.clear()
    if (all.checked) for (const item of rows) if (!item.link) selection.add(item)
    paint()
  }
  send.onclick = () => void attempt(() => actions.transfer(selected()))
  if (actions.search) $('[data-action=searchFiles]', bar).onclick = () => void attempt(actions.search!)
  if (actions.edit) edit.onclick = () => void attempt(() => actions.edit!(selected()))
  const index = (e: Event) =>
    Number((e.target as Element).closest<HTMLElement>('[data-index]')?.dataset.index)
  list.addEventListener(
    'click',
    (e) => {
      const i = index(e)
      if (
        !rows[i] ||
        rows[i].link ||
        (!(e.target as Element).matches('.select-file') && !e.ctrlKey && !e.metaKey && !e.shiftKey)
      )
        return
      e.stopImmediatePropagation()
      if (e.shiftKey && anchor !== -1) {
        for (const item of rows.slice(Math.min(i, anchor), Math.max(i, anchor) + 1))
          if (!item.link) selection.add(item)
      } else if (selection.has(rows[i])) selection.delete(rows[i])
      else selection.add(rows[i])
      anchor = i
      paint()
    },
    true,
  )
  list.ondragstart = (e) => {
    const row = rows[index(e)]
    if (!e.dataTransfer || !row || row.link) {
      e.preventDefault()
      return
    }
    const items = selection.has(row) ? selected() : [row]
    const token = uid()
    dragging = { token, side, from: bar, send: () => actions.transfer(items) }
    e.dataTransfer.effectAllowed = 'copy'
    e.dataTransfer.setData(mime, token)
  }
  list.ondragend = reset
  const accept = (e: DragEvent) =>
    dragging?.from.isConnected && dragging.side !== side && e.dataTransfer?.types.includes(mime)
  parent.ondragover = (e) => {
    if (accept(e)) {
      e.preventDefault()
      e.dataTransfer!.dropEffect = 'copy'
      parent.classList.add('file-target')
    }
  }
  parent.ondragleave = (e) => {
    if (!parent.contains(e.relatedTarget as Node)) parent.classList.remove('file-target')
  }
  parent.ondrop = (e) => {
    if (!accept(e) || !dragging || !bar.isConnected || e.dataTransfer?.getData(mime) !== dragging.token)
      return
    e.preventDefault()
    e.stopPropagation()
    const task = dragging.send
    reset()
    void attempt(task)
  }
  scroll.onscroll = () => {
    if (
      scroll.scrollTop + scroll.clientHeight > scroll.scrollHeight - 190 &&
      list.childElementCount < rows.length
    )
      more()
  }
  update()
}

type Match = Entry & { parent: string }
type SearchResult = { items: Match[]; scanned: number; limited: boolean; skipped: number }
export async function searchFiles(id: string, dir: string, go: (path: string, name: string) => void) {
  await modal({
    title: '搜索远端文件',
    icon: 'search',
    width: 680,
    accept: '搜索',
    cancel: '关闭',
    body: `<div class="file-find"><p title="${esc(dir)}">${esc(dir)}　·　含子目录，跳过链接</p>${textField('', 'needle', '输入部分文件名或目录名', 'required maxlength="128"')}<div data-stats>最多检查 10,000 项，显示前 500 个结果</div><div data-matches></div></div>`,
    save: async (f) => {
      const out = $('[data-matches]', f),
        info = $('[data-stats]', f)
      out.replaceChildren()
      info.textContent = '正在搜索…'
      try {
        const v = await call<SearchResult>('searchFiles', { id, dir, name: new FormData(f).get('needle') })
        info.textContent = `找到 ${v.items.length} 项，已检查 ${v.scanned} 项${v.limited ? ' · 已达上限，请缩小范围' : ''}${v.skipped ? ' · 跳过 ' + v.skipped + ' 个不可读目录' : ''}`
        out.innerHTML = v.items
          .map(
            (m) =>
              `<button type="button" title="${esc(m.dir ? '打开目录' : '在所在目录中显示')}">${icon(m.dir ? 'folder' : 'file')}<span>${esc(m.name)}<small>${esc(m.parent)}</small></span>${icon('right')}</button>`,
          )
          .join('')
        $$('button', out).forEach(
          (b, i) =>
            (b.onclick = () => {
              const m = v.items[i]
              $('header [data-action=dismiss]', f).click()
              go(m.dir ? m.parent.replace(/\/$/, '') + '/' + m.name : m.parent, m.dir ? '' : m.name)
            }),
        )
      } catch (e) {
        info.textContent = '未完成搜索'
        throw e
      }
      return false as const
    },
  })
}
