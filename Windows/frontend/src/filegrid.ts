import { call, uid, type Entry } from './api.ts'
import { $, $$, attempt, esc, icon, modal, textField, tool } from './ui.ts'

type Sort = 'name' | 'size' | 'modified'
type Side = 'local' | 'remote'
type Actions = {
  transfer: (entries: Entry[]) => Promise<void>
  edit?: (entries: Entry[]) => Promise<void>
  search?: () => Promise<void>
  filter?: () => void
  picked?: (items: Entry[]) => void
  dragOut?: (items: Entry[]) => Promise<void>
  path?: (item: Entry) => string
  windowed?: boolean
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

// Leave the identifying end of a long name visible without measuring every row.
// Keep the original text intact for search, screen readers and file operations.
export function fileName(name: string) {
  const tail = name.length > 22 && name.match(/[\p{L}\p{N}_. -]{4,16}$/u)?.[0]
  if (!tail) return `<span class="file-name">${esc(name)}</span>`
  return `<span class="file-name split-name"><span>${esc(name.slice(0, -tail.length))}</span><bdi>${esc(tail)}</bdi></span>`
}

// Drag data contains only a nonce. Full paths and remote locations are
// captured from the same authenticated listing as the click handlers.
export function fileGrid(
  side: Side,
  scroll: HTMLElement,
  list: HTMLElement,
  rows: Entry[],
  draw: () => void | boolean,
  actions: Actions,
) {
  const parent = scroll.parentElement!
  $('.file-actions', parent)?.remove()
  const sorted = side === 'local' ? '本地' : '远端'
  const bar = document.createElement('div')
  bar.className = 'file-actions'
  const directory = side === 'remote' && !actions.path
  const column = (key: Sort, label: string) =>
    `<button type="button" data-column="${key}">${label}${icon('back')}</button>`
  bar.classList.toggle('directory-bar', directory)
  bar.innerHTML = `<input type="checkbox" data-all aria-label="全选${sorted}">
    <select aria-label="${sorted}排序" name="order"><option value="name">名称</option><option value="modified">修改时间</option><option value="size">大小</option></select>
    ${tool('order', 'back', '反向排序')}
    ${directory ? column('name', '名称') : ''}
    <span class="stretch"></span>
    ${actions.edit ? tool('editSet', 'edit', '在多个标签中编辑选中文件') : ''}
    <button data-transfer class="link"></button>
    ${actions.filter ? `<button data-action="filterFiles" aria-expanded="false" title="高级筛选">${icon('filter')}<span>筛选</span></button>` : ''}
    ${actions.search ? tool('searchFiles', 'search', '搜索此目录及子目录') : ''}
    ${directory ? column('size', '大小') + column('modified', '修改时间') + tool('namesOnly', 'grid', '仅名称') : ''}`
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
    list.classList.toggle('has-selection', selection.size > 0)
    all.checked = count > 0 && count === selection.size
    all.disabled = !count
    all.indeterminate = !!selection.size && !all.checked
    send.innerHTML =
      (side === 'local' ? icon('right') + '上传' : icon('down') + '下载') +
      (selection.size ? ' ' + selection.size : '')
    send.disabled = !selection.size
    actions.picked?.([...selection])
    if (edit) edit.disabled = !selection.size || selection.size > 12 || [...selection].some((v) => v.dir)
    paintRows()
  }
  const paintRows = () => {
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
  const columns = $$('[data-column]', bar)
  for (const button of columns)
    button.onclick = () => {
      if (button.dataset.column === sort.value) flip.click()
      else {
        sort.value = button.dataset.column!
        sort.dispatchEvent(new Event('change'))
      }
    }
  const update = () => {
    const key = sort.value as Sort
    flip.classList.toggle('descending', reversed)
    for (const button of columns) {
      const active = button.dataset.column === key
      button.classList.toggle('descending', reversed)
      button.setAttribute('aria-pressed', String(active))
      const nextDescending = active ? !reversed : button.dataset.column !== 'name'
      button.title = '按' + button.textContent + (nextDescending ? '降序' : '升序') + '排列'
    }
    // Native filter results are already ordered by directory. Locale
    // comparisons on tens of thousands of paths belong only to an explicit sort.
    if (!actions.path || key !== 'name' || reversed || sort.dataset.used)
      rows.sort(
        (a, b) =>
          Number(b.dir) - Number(a.dir) ||
          (reversed ? -1 : 1) *
            ((key === 'name' ? 0 : a[key] - b[key]) ||
              cmp.compare(actions.path?.(a) ?? a.name, actions.path?.(b) ?? b.name)),
      )
    anchor = -1
    scroll.scrollTop = 0
    list.replaceChildren()
    draw()
    paint()
  }
  sort.onchange = () => {
    sort.dataset.used = '1'
    reversed = sort.value !== 'name'
    update()
  }
  flip.onclick = () => {
    sort.dataset.used = '1'
    reversed = !reversed
    update()
  }
  all.onchange = () => {
    selection.clear()
    if (all.checked) for (const item of rows) if (!item.link) selection.add(item)
    paint()
  }
  scroll.tabIndex = 0
  scroll.onkeydown = (e) => {
    if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'a') {
      e.preventDefault()
      e.stopPropagation()
      all.checked = true
      all.dispatchEvent(new Event('change'))
    }
  }
  if (actions.filter) $('[data-action=filterFiles]', bar).onclick = actions.filter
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
        (!(e.target as Element).matches('.select-file') &&
          !e.ctrlKey &&
          !e.metaKey &&
          !e.shiftKey &&
          (!actions.path || !!(e.target as Element).closest('[data-action]')))
      )
        return
      e.stopImmediatePropagation()
      if (
        actions.path &&
        !e.shiftKey &&
        !e.metaKey &&
        !e.ctrlKey &&
        !(e.target as Element).matches('.select-file')
      )
        selection.clear()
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
  // In WebView2 a normal HTML drag cannot supply remote file streams to
  // Explorer. Capture file drags, keep panel-to-panel moves local, and hand
  // off to the native drag loop as soon as the pointer leaves the app.
  if (actions.dragOut && navigator.platform.startsWith('Win')) {
    list.addEventListener('pointerdown', (e) => {
      const el = (e.target as HTMLElement).closest<HTMLElement>('[data-index]')
      const row = rows[index(e)]
      if (
        !el ||
        e.button !== 0 ||
        e.pointerType !== 'mouse' ||
        !row ||
        row.dir ||
        row.link ||
        (e.target as HTMLElement).closest('input,[data-action]:not([data-action=open])')
      )
        return
      el.draggable = false
      const ctl = new AbortController()
      let moved = false
      const items = () => (selection.has(row) ? selected() : [row])
      const local = $('#localBrowser')
      const finish = () => {
        ctl.abort()
        if (el.hasPointerCapture(e.pointerId)) el.releasePointerCapture(e.pointerId)
        el.draggable = true
        document.body.classList.remove('drag-files')
        local?.classList.remove('file-target')
        if (moved) {
          const block = (event: MouseEvent) => {
            event.stopImmediatePropagation()
            event.preventDefault()
          }
          list.addEventListener('click', block, { capture: true, once: true })
          setTimeout(() => list.removeEventListener('click', block, true), 0)
        }
      }
      const move = (event: PointerEvent) => {
        if (event.pointerId !== e.pointerId) return
        if (!bar.isConnected || !(event.buttons & 1)) {
          finish()
          return
        }
        if (!moved && Math.hypot(event.clientX - e.clientX, event.clientY - e.clientY) < 6) return
        if (!moved) {
          moved = true
          el.setPointerCapture(e.pointerId)
          document.body.classList.add('drag-files')
        }
        local?.classList.toggle(
          'file-target',
          !!local?.contains(document.elementFromPoint(event.clientX, event.clientY)),
        )
        if (
          !local ||
          local.hidden ||
          event.clientX < 4 ||
          event.clientY < 4 ||
          event.clientX >= innerWidth - 4 ||
          event.clientY >= innerHeight - 4
        ) {
          const files = items()
          finish()
          void attempt(() => actions.dragOut!(files))
        }
      }
      const options = { signal: ctl.signal, capture: true }
      window.addEventListener('pointermove', move, options)
      window.addEventListener(
        'pointerup',
        (event) => {
          if (moved && bar.isConnected && local?.classList.contains('file-target')) {
            const files = items()
            void attempt(() => actions.transfer(files))
          }
          finish()
        },
        options,
      )
      window.addEventListener('pointercancel', finish, options)
      window.addEventListener('blur', finish, options)
    })
  }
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
    if (actions.windowed) {
      if (draw()) paintRows()
      return
    }
    if (
      scroll.scrollTop + scroll.clientHeight > scroll.scrollHeight - 190 &&
      list.childElementCount < rows.length
    )
      more()
  }
  update()
  // A wide grid can fit a whole batch with no scrollbar. Recheck after a
  // resize, view change or sort, and add at most one local batch per frame.
  // Only the normal directory is paged this way. Filter results are virtual.
  let observer: ResizeObserver | undefined
  let pending = 0
  if (directory && list.childElementCount < rows.length) {
    observer = new ResizeObserver(() => {
      if (pending || list.childElementCount >= rows.length) return
      pending = requestAnimationFrame(() => {
        pending = 0
        if (list.isConnected && list.childElementCount < rows.length &&
            scroll.clientHeight > 0 && scroll.scrollHeight <= scroll.clientHeight + 1) more()
      })
    })
    observer.observe(scroll)
    observer.observe(list)
  }
  return {
    bar,
    selected,
    dispose: () => {
      observer?.disconnect()
      cancelAnimationFrame(pending)
    },
    clear: () => {
      selection.clear()
      anchor = -1
      paint()
    },
  }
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
