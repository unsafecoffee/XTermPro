import { $, $$, action, esc, icon, modal, confirmBox, toast, attempt, tool, note } from './ui.ts'
import { call, endpoint, type Frame } from './api.ts'
import { diffView } from './editor.ts'
import type { Tab } from './terminal.ts'

const labels = {
  waiting: '等待',
  running: '执行中',
  ok: '成功',
  timeout: '超时',
  failed: '失败',
  cancelled: '已停止',
}
type Row = {
  id: string
  label: string
  address: string
  status: keyof typeof labels
  output: string
  stderr: string
  code: number
  millis: number
  detail: string
  truncated?: boolean
}
const failed = (r: Row) => r.status === 'failed' || r.status === 'timeout'
const output = (r: Row) =>
  [r.output, r.stderr && '错误输出\n' + r.stderr, r.detail, r.truncated ? '输出过长，已截断' : '']
    .filter(Boolean)
    .join('\n')
function connected(tabs: Tab[]) {
  const unique = new Map<string, Tab>()
  for (const t of tabs)
    if (t.state === 'ready' && t.host.protocol === 'ssh' && !unique.has(endpoint(t.host)))
      unique.set(endpoint(t.host), t)
  return [...unique.values()]
}

export class ExecutionPanel {
  private token = ''
  private rows: Row[] = []
  private active = ''
  private baseline = ''
  private command = ''
  private seconds = 30
  private update?: () => void
  private get busy() {
    return !!this.token
  }
  constructor(
    private tabs: () => Tab[],
    private stopSync: () => void,
  ) {
    $('#batchExec').onclick = () => void attempt(() => this.open())
  }
  event(frame: Frame) {
    if (frame.id !== this.token) return
    if (frame.kind === 'result') {
      const row = frame.meta as unknown as Row
      const i = this.rows.findIndex((r) => r.id === row.id)
      if (i >= 0) this.rows[i] = row
    } else {
      this.token = ''
      $('#batchExec').classList.remove('busy')
      if (!this.update) toast('批量执行结束 · ' + this.summary())
    }
    this.update?.()
  }
  private summary() {
    const count = (test: (r: Row) => boolean) => this.rows.filter(test).length
    return `成功 ${count((r) => r.status === 'ok')}　失败 ${count(failed)}　共 ${this.rows.length} 台`
  }
  private async run(targets: Tab[], text: string, seconds: number, retry = false) {
    if (this.busy) return
    if (!text.trim() || !targets.length) throw Error('请选择已连接的 SSH 会话并输入命令')
    if (!Number.isInteger(seconds) || seconds < 1 || seconds > 600) throw Error('超时时间为 1 到 600 秒')
    const ok = await modal({
      title: (retry ? '重试' : '执行') + ' · ' + targets.length + ' 台服务器',
      icon: 'terminal',
      accept: retry ? '确认重试' : '确认执行',
      width: 620,
      body:
        `<pre class="run-preview">${esc(text)}</pre><div class="run-targets">${targets.map((t) => `<div>${esc(t.title)}　${esc(endpoint(t.host))}</div>`).join('')}</div>` +
        note(
          (retry ? '超时不代表远端已停止，请避免重复操作。' : '') +
            '通过独立 SSH 通道执行，不继承当前终端目录。每台最长等待 ' +
            seconds +
            ' 秒。',
        ),
    })
    if (!ok || this.busy) return
    const live = this.tabs()
    if (targets.some((t) => !live.includes(t) || t.state !== 'ready')) throw Error('会话已变更，请重新选择')
    const before = this.rows
    const pending = targets.map((t) => ({
      id: t.id,
      label: t.title,
      address: endpoint(t.host),
      status: 'waiting' as const,
      code: -1,
      millis: 0,
      output: '',
      stderr: '',
      detail: '',
    }))
    const token = crypto.randomUUID().replaceAll('-', '')
    this.token = token
    this.active = pending[0].id
    this.baseline = ''
    this.rows = retry ? before.map((r) => pending.find((p) => p.id === r.id) ?? r) : pending
    const old = this.command
    this.command = text
    this.seconds = seconds
    this.update?.()
    $('#batchExec').classList.add('busy')
    try {
      await call('runSelected', { id: token, targets: targets.map((t) => t.id), text, rows: seconds })
    } catch (e) {
      this.token = ''
      this.command = old
      this.rows = before
      this.active = before[0]?.id || ''
      $('#batchExec').classList.remove('busy')
      this.update?.()
      throw e
    }
  }
  private async open() {
    this.stopSync()
    const tabs = connected(this.tabs())
    if (!tabs.length && !this.rows.length) throw Error('请先连接要执行命令的 SSH 服务器')
    const seed = this.command || $<HTMLTextAreaElement>('#command').value
    let repaint = 0
    try {
      await modal({
        title: '批量执行',
        icon: 'layers',
        width: 1050,
        only: true,
        accept: '返回终端',
        body: `<div class="run-shell">
   <aside><input id="targetFilter" type="search" placeholder="搜索名称、分组或地址"><label class="checkbox"><input type="checkbox" id="runAll">选择筛选结果 <span id="pickedCount"></span></label>
   <div class="run-choices">${tabs.map((t, i) => `<label title="${esc(t.description)}"><input type="checkbox" data-choice="${i}" ${tabs.length === 1 ? 'checked' : ''}><span>${esc(t.title)}<small>${esc(endpoint(t.host))}</small></span></label>`).join('') || '没有已连接的 SSH 终端'}</div>
   </aside><div class="run-content">
   <textarea rows="2" spellcheck="false" id="runText" placeholder="输入非交互式命令，例如 df -h">${esc(seed)}</textarea>
   <div class="p5-row"><small>独立执行 · 每个账号和地址一次</small><span class="stretch"></span><label>超时 <input type="number" min="1" max="600" id="runSeconds" value="${this.seconds}"> 秒</label>${action('startRun', 'play', '执行', 'primary')}${action('stopRun', 'pause', '停止等待', 'danger')}</div>
   <div class="p5-row"><b id="runSummary"></b><span class="stretch"></span>${action('retryRuns', 'refresh', '重试失败项', 'secondary')}${tool('xlsx', 'save', '导出 Excel')}${tool('clearRuns', 'trash', '清空本轮结果')}</div>
   <input type="search" id="runFilter" placeholder="搜索服务器、状态或输出">
   <div id="runRows"></div><div class="p5-row"><span id="runSelected"></span><span class="stretch"></span><select id="compareRun" aria-label="对比输出"></select></div><div id="runOutput"></div>
   </div></div>`,
        init: (f) => {
          const text = $<HTMLTextAreaElement>('#runText', f),
            all = $<HTMLInputElement>('#runAll', f),
            filter = $<HTMLInputElement>('#targetFilter', f),
            search = $<HTMLInputElement>('#runFilter', f),
            compare = $<HTMLSelectElement>('#compareRun', f)
          const boxes = $$<HTMLInputElement>('[data-choice]', f)
          const picked = () => boxes.filter((b) => b.checked).map((b) => tabs[Number(b.dataset.choice)])
          const btn = (key: string) => $<HTMLButtonElement>(`[data-action="${key}"]`, f)
          const selection = () => {
            const visible = boxes.filter((b) => !b.parentElement!.hidden)
            all.checked = !!visible.length && visible.every((b) => b.checked)
            all.indeterminate = !all.checked && visible.some((b) => b.checked)
            $('#pickedCount', f).textContent = `已选 ${picked().length}`
            btn('startRun').disabled = this.busy || !picked().length || !text.value.trim()
          }
          all.onchange = () => {
            for (const b of boxes) if (!b.parentElement!.hidden) b.checked = all.checked
            selection()
          }
          for (const b of boxes) b.onchange = selection
          filter.oninput = () => {
            boxes.forEach(
              (b, i) =>
                (b.parentElement!.hidden = ![tabs[i].title, tabs[i].description, tabs[i].host.group]
                  .join(' ')
                  .toLowerCase()
                  .includes(filter.value.trim().toLowerCase())),
            )
            selection()
          }
          text.oninput = selection
          const results = $('#runRows', f)
          const draw = () => {
            if (!f.isConnected) return
            selection()
            for (const b of boxes) b.disabled = this.busy
            text.disabled = all.disabled = this.busy
            btn('startRun').hidden = this.busy
            btn('stopRun').hidden = !this.busy
            btn('xlsx').disabled = btn('clearRuns').disabled = this.busy || !this.rows.length
            btn('retryRuns').disabled = this.busy || !this.rows.some(failed)
            $('#runSummary', f).textContent = this.rows.length ? this.summary() : '执行结果'
            const q = search.value.toLowerCase().trim()
            const rows = this.rows.filter(
              (r) =>
                !q || [r.label, r.address, labels[r.status], output(r)].join(' ').toLowerCase().includes(q),
            )
            if (!rows.some((r) => r.id === this.active)) this.active = rows[0]?.id || ''
            const active = rows.find((r) => r.id === this.active)
            const scroll = results.scrollTop
            results.innerHTML =
              rows
                .map(
                  (v, i) =>
                    `<button type="button" class="run-item ${v.id === this.active ? 'chosen' : ''}" data-index="${i}"><span title="${esc(v.address)}">${esc(v.label || v.address)}</span><span class="state-${v.status}">${esc(labels[v.status])}</span><span>${v.millis + ' ms'}</span><span>${v.code < 0 ? '—' : '退出 ' + v.code}</span></button>`,
                )
                .join('') || '<div class="p5-hint">暂无匹配的执行结果</div>'
            results.scrollTop = scroll
            results.onclick = (e) => {
              const b = (e.target as Element).closest<HTMLElement>('[data-index]')
              if (b) {
                this.active = rows[Number(b.dataset.index)].id
                draw()
              }
            }
            const options = this.rows.filter((r) => r.id !== this.active)
            compare.innerHTML =
              '<option value="">查看原文</option>' +
              options
                .map(
                  (v, i) =>
                    `<option value="${i}" ${v.id === this.baseline ? 'selected' : ''}>对比 · ${esc(v.label || v.address)}</option>`,
                )
                .join('')
            compare.disabled = !active || !options.length
            compare.onchange = () => {
              this.baseline = compare.value === '' ? '' : options[Number(compare.value)].id
              draw()
            }
            const base = options.find((v) => v.id === this.baseline)
            const panel = $('#runOutput', f)
            $('#runSelected', f).textContent = active?.address || '标准输出和错误信息'
            panel.innerHTML = !active
              ? '<span class="p5-hint">选择左侧服务器并执行命令，结果只保留在本次运行中。</span>'
              : base
                ? output(active) === output(base)
                  ? '<div class="p5-hint">两台服务器的输出一致</div>'
                  : diffView(output(base), output(active))
                : `<pre>${esc(output(active) || labels[active.status])}</pre>`
          }
          this.update = () => {
            if (!repaint)
              repaint = requestAnimationFrame(() => {
                repaint = 0
                draw()
              })
          }
          search.oninput = draw
          btn('startRun').onclick = () => {
            search.value = ''
            void attempt(() =>
              this.run(picked(), text.value, $<HTMLInputElement>('#runSeconds', f).valueAsNumber),
            )
          }
          btn('stopRun').onclick = () =>
            void attempt(async () => {
              if (
                await confirmBox(
                  '停止本轮等待？',
                  '尚未发送的任务会取消，已启动的远端命令可能继续运行。',
                  '停止等待',
                )
              )
                await call('stopRun', { id: this.token })
            })
          btn('retryRuns').onclick = () =>
            void attempt(async () => {
              const todo = this.rows.filter(failed)
              const list = tabs.filter((t) => todo.some((r) => t.id === r.id))
              if (list.length !== todo.length) throw Error('部分失败会话已关闭，请重新选择目标执行')
              search.value = ''
              await this.run(list, this.command, this.seconds, true)
            })
          btn('xlsx').onclick = () =>
            void attempt(async () => {
              if (await call<boolean>('saveRun', { results: this.rows })) toast('已导出 Excel 执行结果')
            })
          btn('clearRuns').onclick = () => {
            this.rows = []
            this.command = text.value = ''
            this.baseline = ''
            draw()
          }
          draw()
        },
      })
    } finally {
      this.update = undefined
      cancelAnimationFrame(repaint)
    }
  }
}
