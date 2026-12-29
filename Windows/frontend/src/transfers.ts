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
  attempt,
  toast,
  checked,
} from './ui.ts'
import { editorHtml, bindEditor, previewChanges } from './editor.ts'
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
type Draft = {
  name: string
  doc: TextFile
  value: string
  top: number
  start: number
  end: number
  outside: string
  externalBase: string
}
export async function editRemote(t: Tab, selected: string | string[]) {
  const dir = t.fileDir,
    id = t.id
  const names = typeof selected === 'string' ? [selected] : selected
  if (!names.length || names.length > 12) throw Error('一次可以编辑 1 到 12 个文本文件')
  const docs: Draft[] = []
  // Read sequentially: one SFTP subsystem at a time even on large selections.
  for (const name of names) {
    const doc = await call<TextFile>('readText', { id, dir, name })
    docs.push({ name, doc, value: doc.text, top: 0, start: 0, end: 0, outside: '', externalBase: '' })
  }
  let current = docs[0],
    changed = false,
    locking = false
  let binding: ReturnType<typeof bindEditor>
  const remember = () => {
    if (!binding) return
    const field = binding.field
    Object.assign(current, {
      value: field.value,
      top: field.scrollTop,
      start: field.selectionStart,
      end: field.selectionEnd,
    })
  }
  const dirty = (d: Draft) => d.doc.ending !== 'mixed' && d.value !== d.doc.text
  const close = async (d: Draft) => {
    if (d.outside) await call('dropOutside', { id: d.outside })
    d.outside = ''
  }
  const multi = docs.length > 1
  try {
    await modal({
      title: multi ? '编辑远端文件' : current.name,
      icon: 'edit',
      width: 930,
      accept: multi ? '保存当前文件' : current.doc.ending === 'mixed' ? '关闭' : '保存到远端',
      cancel: multi ? '关闭' : '取消',
      only: !multi && current.doc.ending === 'mixed',
      body: `<div class="doc-tabs" ${multi ? '' : 'hidden'}></div><div id="editorPanel"></div>`,
      init: (f) => {
        const host = $('#editorPanel', f)
        const bar = $('.doc-tabs', f)
        const submit = $<HTMLButtonElement>('[type=submit]', f)
        const tabs = () => {
          bar.innerHTML = docs
            .map(
              (d) =>
                `<button type="button" class="${current === d ? 'chosen' : ''}" title="${esc(d.name)}">${icon('file')}<span>${esc(d.name)}</span><b>${dirty(d) ? '●' : ''}</b></button>`,
            )
            .join('')
          $$('button', bar).forEach(
            (btn, i) =>
              (btn.onclick = () => {
                if (locking || submit.disabled) return
                remember()
                current = docs[i]
                show()
              }),
          )
          $('.chosen', bar)?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
        }
        const show = () => {
          binding?.dispose()
          const d = current,
            doc = d.doc
          const ro = doc.ending === 'mixed'
          $('.form-error', f).hidden = true
          host.innerHTML = `<div class="p5-row doc-path"><span class="editor-path" title="${esc(t.description)}">${esc(t.description)} · ${esc(dir.replace(/\/$/, '') + '/' + d.name)}</span><div class="stretch"></div>${ro ? '' : `<button class="link" type="button" data-outside>${icon(d.outside ? 'refresh' : 'edit')}${d.outside ? '读取外部修改' : '外部编辑…'}</button>`}</div>
       ${editorHtml(ro)}
       <div class="editor-info"><span>UTF-8${doc.bom ? ' BOM' : ''} · ${ro ? '混合换行，已只读打开' : doc.ending}</span><span>${ro ? '请下载后编辑' : d.outside ? '外部保存后点「读取外部修改」，再核对差异并保存' : 'Ctrl + S 对比并保存 · 远端有改动时停止覆盖'}</span></div>`
          binding = bindEditor(f, d.value, ro)
          const field = binding.field
          field.setSelectionRange(d.start, d.end)
          field.scrollTop = d.top
          field.focus()
          tabs()
          field.addEventListener('input', () => {
            d.value = field.value
            const mark = $('.chosen b', bar)
            if (mark) mark.textContent = dirty(d) ? '●' : ''
          })
          if (!ro)
            $('[data-outside]', host).onclick = () =>
              void attempt(async () => {
                if (locking || submit.disabled) return
                locking = true
                remember()
                field.readOnly = true
                try {
                  if (!d.outside) {
                    if (
                      !(await confirmBox(
                        '在外部编辑器中打开？',
                        '请选择本机已经安装的编辑器。将创建 UTF-8 临时副本，关闭此编辑窗口时清理。外部修改不会自动上传。',
                        '选择编辑器',
                      ))
                    )
                      return
                    d.outside = await call<string>('editOutside', { name: d.name, text: d.value })
                    if (!d.outside) return
                    d.externalBase = d.value
                  } else {
                    const next = await call<string>('readOutside', { id: d.outside })
                    if (
                      d.value !== d.externalBase &&
                      next !== d.value &&
                      !(await confirmBox(
                        '替换当前草稿？',
                        '内置编辑器中也有修改。读取外部文件将替换当前标签的草稿，不会写入远端。',
                        '替换草稿',
                        true,
                      ))
                    )
                      return
                    d.externalBase = d.value = next
                  }
                  show()
                } finally {
                  field.readOnly = false
                  locking = false
                }
              })
        }
        show()
      },
      canDismiss: async () => {
        if (locking) return false
        remember()
        const n = docs.filter(dirty).length
        const ext = docs.some((d) => !!d.outside)
        return (
          (!n && !ext) ||
          (await confirmBox(
            '放弃未保存的修改？',
            `${n ? '有 ' + n + ' 个未保存的文件。' : ''}${ext ? '外部编辑的临时副本将被清理，请确认已读回修改。' : ''}远端原件不会改变。`,
            '放弃修改',
            true,
          ))
        )
      },
      save: async () => {
        if (locking) return false
        remember()
        const d = current
        if (!dirty(d)) {
          if (!multi && !d.outside) return
          toast(d.outside ? '请先读取外部修改再保存' : '当前文件没有改动')
          return false
        }
        const next = d.value
        locking = true
        binding.field.readOnly = true
        try {
          if (d.outside && (await call<string>('readOutside', { id: d.outside })) !== d.externalBase)
            throw Error('外部编辑器有新内容，请先点「读取外部修改」')
          if (!(await previewChanges(d.name, d.doc.text, next))) {
            binding.field.focus()
            return false
          }
          d.doc = await call<TextFile>('saveRemoteText', {
            id,
            dir,
            name: d.name,
            revision: d.doc.revision,
            text: next,
          })
          changed = true
          toast('已保存并校验 ' + d.name)
          const mark = $('.doc-tabs .chosen b')
          if (mark) mark.textContent = ''
          if (multi) return false
        } finally {
          binding.field.readOnly = false
          locking = false
        }
      },
    })
  } finally {
    binding!?.dispose()
    await Promise.all(docs.map(close))
  }
  return changed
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
  const retry = j.snapshot ? `仅重试未完成的 ${j.remaining} 个文件` : paused ? '继续传输' : '重试'
  const controls = active
    ? (j.snapshot ? '' : tool('pause', 'pause', '暂停')) + tool('cancel', 'x', '取消传输')
    : (paused || failed) && (!j.snapshot || j.remaining)
      ? tool('retry', paused ? 'play' : 'refresh', retry) + tool('discardJob', 'trash', j.snapshot ? '移除任务' : '移除任务和临时文件')
      : tool('hide', 'x', '移除记录')
  return `${icon(j.direction === 'up' ? 'up' : 'down')}<div title="${esc(j.peer)}"><span>${esc(j.name)}</span><small>${esc(j.peer)}</small></div>
 <div class="job-meter"><progress max="100" value="${j.status === 'done' ? 100 : pct}"></progress><small>${bytes(j.done)} / ${bytes(j.total)}</small></div>
 <div title="${esc(rate)}"><span class="${failed ? 'red' : ''}">${esc(status)}${active && j.total ? ' · ' + pct + '%' : ''}</span>${rate ? `<small>${esc(rate)}</small>` : ''}</div>
 <div class="job-tools">${controls}</div>`
}
