import { call, bytes, type Transfer } from './api.ts'
import {
  esc,
  icon,
  tool,
  $,
  $$,
  modal,
  field,
  textField,
  selected,
  confirmBox,
  toast,
  checked,
} from './ui.ts'
import type { Tab } from './terminal.ts'

export const conflictMenu = (value: string) => `<select aria-label="同名文件" name="conflict">
<option value="rename" ${selected(value === 'rename')}>同名自动改名</option>
<option value="skip" ${selected(value === 'skip')}>跳过同名文件</option>
<option value="replace" ${selected(value === 'replace')}>覆盖同名文件</option></select>`
export function peer(t: Tab) {
  const h = t.host
  return (
    h.protocol +
    ' · ' +
    h.user +
    '@' +
    (h.host.includes(':') ? '[' + h.host.toLowerCase() + ']' : h.host.toLowerCase()) +
    ':' +
    h.port
  )
}
export function distribute(tabs: Tab[], current: Tab, conflict: string) {
  const unique = [...new Map([current, ...tabs].map((t) => [peer(t), t])).values()]
  const groups = [...new Set(unique.map((t) => t.host.group).filter(Boolean))]
  return modal({
    title: '分发到多台服务器',
    icon: 'send',
    width: 565,
    accept: '选择本地内容…',
    body: `<div class="form-grid">
  ${field('远端目录 · 所有目标使用同一路径', textField(current.fileDir, 'dir', '/home', 'required pattern="/.*"'), true)}
  ${field('本地内容', '<select name="kind"><option value="files">一个或多个文件</option><option value="folder">整个目录</option></select>')}
  ${field('遇到同名文件', conflictMenu(conflict))}
  <div class="wide target-head"><strong id="destCount"></strong>
  <select aria-label="按组选择" name="group"><option value="">手动选择</option><option value="all">全部已连接</option>${groups.map((g, i) => `<option value="${i}">${esc(g)}</option>`).join('')}</select></div>
  <div class="wide destinations">${unique.map((t) => `<label><input type="checkbox" name="dest" value="${esc(t.id)}" ${checked(peer(t) === peer(current))}><span>${esc(t.title)}<small>${esc(peer(t))}</small></span></label>`).join('')}</div></div>`,
    init: (f) => {
      const group = $<HTMLSelectElement>('select[name=group]', f)
      const boxes = $$<HTMLInputElement>('[name=dest]', f)
      const update = () =>
        ($('#destCount', f).textContent =
          `已选 ${boxes.filter((b) => b.checked).length} / ${boxes.length} 台`)
      group.onchange = () => {
        if (group.value === '') return
        boxes.forEach(
          (b, i) =>
            (b.checked = group.value === 'all' || unique[i].host.group === groups[Number(group.value)]),
        )
        update()
      }
      boxes.forEach(
        (b) =>
          (b.onchange = () => {
            group.value = ''
            update()
          }),
      )
      update()
    },
    save: async (f) => {
      const d = new FormData(f)
      const targets = d.getAll('dest')
      if (!targets.length) throw Error('请勾选要接收文件的服务器')
      await call('upload', { targets, dir: d.get('dir'), kind: d.get('kind'), conflict: d.get('conflict') })
    },
  })
}
type TextFile = { text: string; revision: string; ending: string; bom: boolean }
export async function editRemote(t: Tab, name: string) {
  const req = { id: t.id, dir: t.fileDir, name }
  const doc = await call<TextFile>('readText', req)
  const readOnly = doc.ending === 'mixed'
  let field!: HTMLTextAreaElement
  const ok = await modal({
    title: name,
    icon: 'edit',
    width: 920,
    only: readOnly,
    accept: readOnly ? '关闭' : '保存到远端',
    cancel: '取消',
    body: `<div class="editor-path" title="${esc(t.description)}">${esc(t.description)} · ${esc(req.dir.replace(/\/$/, '') + '/' + name)}</div>
  <textarea id="editor" aria-label="远程文本" wrap="off" autocapitalize="off" autocomplete="off" spellcheck="false" ${readOnly ? 'readonly' : ''}></textarea>
  <div class="editor-info"><span>UTF-8${doc.bom ? ' BOM' : ''} · ${readOnly ? '混合换行，已只读打开' : doc.ending}</span><span>${readOnly ? '请下载后编辑' : 'Ctrl + S 保存并关闭 · 远端有改动时停止覆盖'}</span></div>`,
    init: (f) => {
      field = $<HTMLTextAreaElement>('#editor', f)
      field.value = doc.text
      field.setSelectionRange(0, 0)
      field.onkeydown = (e) => {
        if (e.ctrlKey && e.key.toLowerCase() === 's') {
          e.preventDefault()
          f.requestSubmit()
        }
        if (!readOnly && e.key === 'Tab' && !e.shiftKey) {
          e.preventDefault()
          field.setRangeText('\t', field.selectionStart, field.selectionEnd, 'end')
        }
      }
      field.focus()
    },
    canDismiss: async () =>
      readOnly ||
      field.value === doc.text ||
      (await confirmBox('放弃未保存的修改？', '关闭后将丢失此次编辑，远端原件不会改变。', '放弃修改', true)),
    save: async () => {
      if (readOnly || field.value === doc.text) return
      field.readOnly = true
      try {
        await call('saveRemoteText', { ...req, revision: doc.revision, text: field.value })
      } finally {
        field.readOnly = false
      }
    },
  })
  if (ok && !readOnly && doc.text !== field.value) {
    toast('已保存并校验 ' + name)
    return true
  }
  return false
}
export function jobContent(j: Transfer) {
  const active = j.status === 'running'
  const paused = j.status === 'paused'
  const failed = j.status === 'failed'
  const pct = j.total ? Math.min(100, Math.floor((100 * j.done) / j.total)) : 0
  const left = j.rate ? Math.ceil((j.total - j.done) / j.rate) : 0
  const clock = left >= 60 ? Math.ceil(left / 60) + ' 分钟' : left + ' 秒'
  const status = active
    ? j.phase
    : paused
      ? '已暂停'
      : failed
        ? '失败'
        : j.status === 'cancelled'
          ? '已取消'
          : j.skipped
            ? '跳过 ' + j.skipped + ' 项'
            : '已校验'
  const rate =
    active && j.rate && j.phase !== '校验中'
      ? bytes(j.rate) + '/s' + (left > 0 ? ' · 约 ' + clock : '')
      : j.error ||
        (j.resumed
          ? '续传 ' + bytes(j.resumed)
          : j.count > 1
            ? '完成 ' + j.files + ' / ' + j.count + ' 个文件'
            : '')
  return `${icon(j.direction === 'up' ? 'up' : 'down')}<div title="${esc(j.peer)}"><span>${esc(j.name)}</span><small>${esc(j.peer)}</small></div>
 <div class="job-meter"><progress max="100" value="${j.status === 'done' ? 100 : pct}"></progress><small>${bytes(j.done)} / ${bytes(j.total)}</small></div>
 <div title="${esc(rate)}"><span class="${failed ? 'red' : ''}">${esc(status)}${active && j.total ? ' · ' + pct + '%' : ''}</span>${rate ? `<small>${esc(rate)}</small>` : ''}</div>
 <div class="job-tools">${active ? tool('pause', 'pause', '暂停') + tool('cancel', 'x', '取消传输') : paused || failed ? tool('retry', paused ? 'play' : 'refresh', paused ? '继续传输' : '重试') + tool('discardJob', 'trash', '移除任务和临时文件') : tool('hide', 'x', '移除记录')}</div>`
}
