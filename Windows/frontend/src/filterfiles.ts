import { bytes, call, errText, uid, type Entry } from './api.ts'
import { $, $$, attempt, esc, icon, toast, tool } from './ui.ts'
import { fileGrid, fileName, fileTick } from './filegrid.ts'

type Hit = Entry & {
  index: number
  relative: string
  group?: string
  source: 'name' | 'content' | 'file' | 'modified' | 'unknown'
  reason?: string
  from?: number
  to?: number
  archive?: boolean
}
type Results = { rows: Hit[]; sampled: number; scanned: number; skipped: number; limited: boolean }
type Options = {
  id: string
  dir: string
  original: HTMLElement
  grid: ReturnType<typeof fileGrid>
  peers: () => { id: string; title: string }[]
  revision: () => string
  live: () => boolean
}
const label = { name: '文件名', modified: '修改时间', content: '内容估计', file: '文件', unknown: '待确认' }
const pathOf = (v: Entry) => {
  const hit = v as Hit
  return hit.group ? hit.group + '/' + hit.relative : hit.relative
}
function wall(date: Date) {
  return new Date(date.getTime() - date.getTimezoneOffset() * 60000).toISOString().slice(0, 19)
}

// Construct the formatter once per view, never once per file or per
// scroll event. A timestamp in the results must use the filter's zone.
function stamps(zone: string) {
  const fixed = /^(?:UTC)?([+-])(\d{2}):?(\d{2})$/.exec(zone)
  let fmt: Intl.DateTimeFormat
  let shift = 0
  let tz = /^(?:local)?$/i.test(zone) ? undefined : zone === 'Z' ? 'UTC' : zone
  if (fixed) {
    shift = (fixed[1] === '-' ? -1 : 1) * (+fixed[2] * 60 + +fixed[3]) * 60000
    tz = 'UTC'
  }
  try {
    fmt = new Intl.DateTimeFormat('sv-SE', {
      timeZone: tz,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
      hour: '2-digit',
      minute: '2-digit',
      second: '2-digit',
      fractionalSecondDigits: 3,
      hourCycle: 'h23',
    })
  } catch {
    // The bundled Go tz database may know regions a WebView doesn't yet.
    return (ms: number) => new Date(ms).toISOString()
  }
  const suffix = zone || fmt.resolvedOptions().timeZone
  return (ms: number) => fmt.format(ms + shift).replace(',', '.') + ' ' + suffix
}

// Portals and menus aren't needed for daily transfers. The filter is mounted
// only on click and owns its own result selection and cancellation token.
export class FileFilter {
  private form = document.createElement('form')
  private result = document.createElement('section')
  private token = ''
  private runID = 0
  private busy = false
  private selected: Hit[] = []
  private originalCount = ''
  private matched: Hit[] = []
  private unknown: Hit[] = []
  constructor(private opt: Options) {
    const { original, grid } = opt
    this.originalCount = $('#fileCount').textContent || ''
    const now = new Date()
    const peers = opt.peers().filter((t) => t.id !== opt.id)
    const form = this.form
    form.className = 'advanced-files'
    form.setAttribute('aria-label', '高级筛选')
    form.innerHTML = `<div class="filter-line">
      <div class="filter-name">${icon('filter')}<input name="pattern" maxlength="512" autocomplete="off" placeholder="按文件名筛选" aria-label="文件名条件"><label><input name="regexp" type="checkbox" aria-label="正则表达式"><span title="正则表达式">.*</span></label></div>
      <select name="source" aria-label="时间来源"><option value="none">不限时间</option><option value="auto">智能时间</option><option value="name">文件名时间</option><option value="modified">修改时间</option><option value="content">文件内容时间</option></select>
      <label><input type="checkbox" name="nested">子目录</label>
      ${tool('options', 'sliders', '时区、时间格式与其他会话')}
      <button type="submit" class="primary" data-apply>筛选</button>
      ${tool('closeFilter', 'x', '关闭高级筛选')}
    </div>
    <div class="filter-line" data-clock hidden>
      <select name="period" aria-label="时间范围"><option value="point">时间点</option><option value="range">起止时间</option></select>
      <label data-point><input type="datetime-local" step="1" name="center" aria-label="时间点" value="${wall(now)}"></label>
      <label data-point>前<input type="number" min="0" max="525600" name="before" value="5" aria-label="前几分钟">分</label>
      <label data-point>后<input type="number" min="0" max="525600" name="after" value="5" aria-label="后几分钟">分</label>
      <label data-range hidden><input type="datetime-local" step="1" name="start" aria-label="开始时间" value="${wall(new Date(+now - 300000))}"></label>
      <label data-range hidden>至<input type="datetime-local" step="1" name="end" aria-label="结束时间" value="${wall(new Date(+now + 300000))}"></label>
      <label data-probe hidden title="文件名没有时间时，按需读取文本首尾"><input type="checkbox" name="probe">补查内容</label>
      <small data-hint></small>
    </div>
    <div data-more hidden>
      <div class="filter-line">
      <label>时区<input name="zone" placeholder="本机时区 / +08:00" list="timeZones" maxlength="80"></label>
      <datalist id="timeZones"><option value="UTC"></option><option value="Asia/Shanghai"></option><option value="America/New_York"></option></datalist>
      <label class="format-field">解析格式<input name="format" placeholder="自动识别，例如 yyyyMMddHHmmss" title="日期必含 yyyy MM dd，可选 HH mm ss SSS" maxlength="96"></label>
      </div>
      <div class="filter-line" data-ordered hidden>
        <label><input type="checkbox" name="ordered">加速导出有序日志</label>
        <small>仅用于按时间升序的 SFTP 大文件，乱序可能漏行</small>
      </div>
      ${peers.length ? `<div class="filter-line filter-hosts"><span>同时查找其他会话的相同路径</span>${peers.map((t) => `<label><input type="checkbox" name="other" value="${esc(t.id)}">${esc(t.title)}</label>`).join('')}</div>` : ''}
    </div>
    <div class="filter-note" role="status" hidden></div>`
    this.result.className = 'filter-results'
    this.result.hidden = true
    grid.bar.before(form)
    original.after(this.result)
    const field = (name: string) => $<HTMLInputElement>(`[name="${name}"]`, form)
    const clock = () => {
      const mode = field('source').value
      const point = field('period').value === 'point'
      $('[data-clock]', form).hidden = mode === 'none'
      $('[data-ordered]', form).hidden = mode === 'none'
      for (const v of $$('[data-point]', form)) v.hidden = !point
      for (const v of $$('[data-range]', form)) v.hidden = point
      $('[data-probe]', form).hidden = mode !== 'auto'
      $('[data-hint]', form).textContent =
        mode === 'content' || (mode === 'auto' && field('probe').checked)
          ? '每台最多抽样 32 个文件，首尾各 8 KiB'
          : mode === 'auto'
            ? '按文件名中的时间点或区间匹配'
            : ''
      for (const v of $$<HTMLInputElement>('[data-clock] input', form)) v.disabled = !!v.closest('[hidden]')
    }
    form.oninput = () => {
      clock()
      if (this.token) this.clear()
    }
    form.onkeydown = (e) => {
      if (e.key === 'Escape') {
        e.preventDefault()
        e.stopPropagation()
        this.toggle()
      }
    }
    $('[data-action=closeFilter]', form).onclick = () => this.toggle()
    $('[data-action=options]', form).onclick = () => {
      const extra = $('[data-more]', form)
      extra.hidden = !extra.hidden
      $('[data-action=options]', form).classList.toggle('active', !extra.hidden)
    }
    form.onsubmit = (e) => {
      e.preventDefault()
      if (this.busy) {
        this.clear()
        return
      }
      const mode = field('source').value
      const point = field('period').value === 'point'
      const targets = $$<HTMLInputElement>('[name=other]:checked', form).map((el) => el.value)
      if (targets.length > 15) {
        this.note('一次最多选择 16 个会话', true)
        return
      }
      const spec = {
        name: field('pattern').value,
        regex: field('regexp').checked,
        mode,
        recursive: field('nested').checked,
        probe: mode === 'auto' && field('probe').checked,
        ordered: mode !== 'none' && field('ordered').checked,
        zone: field('zone').value.trim(),
        format: field('format').value,
        center: point ? field('center').value : '',
        before: +field('before').value,
        after: +field('after').value,
        start: field('start').value,
        end: field('end').value,
      }
      void this.run(spec, targets)
    }
    form.hidden = true
    clock()
    this.toggle()
  }
  private note(text: string, error = false) {
    const note = $('.filter-note', this.form)
    note.hidden = !text
    note.textContent = text
    note.classList.toggle('red', error)
  }
  toggle() {
    this.form.hidden = !this.form.hidden
    const button = $('[data-action=filterFiles]', this.opt.grid.bar)
    button.setAttribute('aria-expanded', String(!this.form.hidden))
    if (this.form.hidden) this.clear()
    else $<HTMLInputElement>('[name=pattern]', this.form).focus()
  }
  dispose() {
    this.clear()
    this.form.remove()
    this.result.remove()
  }
  private clear() {
    ++this.runID
    if (this.token) void call('cancelFilter', { token: this.token }).catch(() => {})
    this.token = ''
    this.busy = false
    this.note('')
    this.matched = []
    this.unknown = []
    this.selected = []
    this.result.hidden = true
    this.result.replaceChildren()
    this.opt.grid.bar.hidden = false
    this.opt.original.hidden = false
    if (this.opt.live()) {
      $('#fileCount').textContent = this.originalCount
      $('#fileTip').textContent = '双击编辑文本 · 支持拖入目录'
      $('.transfer-status select').hidden = false
    }
    $('[data-apply]', this.form).textContent = '筛选'
  }
  private async run(filter: { mode: string }, targets: string[]) {
    this.clear()
    this.opt.grid.clear()
    this.busy = true
    const { id, dir, live } = this.opt
    const token = (this.token = uid())
    const run = this.runID
    this.note('正在查找文件…')
    $('[data-apply]', this.form).textContent = '取消'
    try {
      const result = await call<Results>('filterFiles', { id, dir, token, filter, targets })
      if (!live() || run !== this.runID) return
      result.rows.forEach((hit, index) => {
        hit.index = index
        if (hit.source === 'unknown') this.unknown.push(hit)
        else this.matched.push(hit)
      })
      this.note(
        [
          result.limited ? '已达扫描上限，请缩小范围' : '',
          result.skipped ? `${result.skipped} 处目录或会话不可读` : '',
        ]
          .filter(Boolean)
          .join(' · '),
        true,
      )
      this.opt.original.hidden = true
      this.opt.grid.bar.hidden = true
      this.result.hidden = false
      $('#fileTip').textContent = '拖出或下载原文件 · 保留相对路径 · 同名自动改名'
      $('.transfer-status select').hidden = true
      this.result.innerHTML = `<div class="filter-summary">
        <button type="button" data-known>匹配 ${this.matched.length}</button>
        <button type="button" data-unknown ${this.unknown.length ? '' : 'hidden'}>待确认 ${this.unknown.length}</button>
        <span class="stretch"></span><span data-selected></span>
        <button type="button" data-export ${filter.mode === 'none' ? 'hidden' : ''} title="逐行读取选中文本，保留时段内的记录和续行。跳过压缩包。">${icon('down')}按时间导出</button></div>
        <div class="remote-grid filter-list" aria-label="筛选结果"></div>`
      $('[data-known]', this.result).onclick = () => this.show(false)
      $('[data-unknown]', this.result).onclick = () => this.show(true)
      $('[data-export]', this.result).onclick = () => void attempt(() => this.send(this.selected, 'export'))
      this.show(!this.matched.length && !!this.unknown.length)
      $('#fileCount').textContent =
        `已扫描 ${result.scanned} 项` + (result.sampled ? ` · 抽样 ${result.sampled} 项` : '')
    } catch (e) {
      if (live() && run === this.runID) this.note(errText(e), true)
    } finally {
      if (run === this.runID) {
        this.busy = false
        $('[data-apply]', this.form).textContent = '筛选'
      }
    }
  }
  private async send(items: Entry[], kind: 'original' | 'export' | 'drag') {
    if (!this.opt.live() || !this.token || !items.length) throw Error('请在当前筛选结果中选择文件')
    const { id, dir, revision } = this.opt
    const indexes = items.map((v) => (v as Hit).index)
    const jobs = await call<string[] | null>('transferFiltered', {
      kind,
      id,
      dir,
      token: this.token,
      indexes,
      revision: revision(),
    })
    if (jobs?.length)
      toast(kind === 'export' ? '按时间导出已加入队列，原文件会保留' : '已加入下载队列，保留相对目录')
  }
  private show(unknown: boolean) {
    const format = stamps($<HTMLInputElement>('[name=zone]', this.form).value.trim())
    const rows = unknown ? this.unknown : this.matched
    const root = $('.filter-list', this.result)
    $('[data-known]', this.result).classList.toggle('active', !unknown)
    $('[data-unknown]', this.result).classList.toggle('active', unknown)
    root.innerHTML = `<div class="file-head file-line"><span>相对路径</span><span>大小</span><span>时间来源<small class="filter-span">记录时段</small></span><span></span></div><div class="filter-entries"></div>`
    const list = $('.filter-entries', root)
    let offset = -1
    const draw = () => {
      if (!rows.length) {
        list.innerHTML = '<div class="empty-folder">没有匹配文件，请调整条件</div>'
        return
      }
      // Keep a bounded window around the viewport, including when the
      // scrollbar jumps straight to the end of a 50,000-file result.
      const rowHeight = 39
      const page = Math.max(120, Math.ceil(root.clientHeight / rowHeight) + 64)
      const first = Math.min(
        Math.max(0, rows.length - page),
        Math.max(0, Math.floor(root.scrollTop / (rowHeight * 24)) * 24 - 24),
      )
      if (offset === first && list.childElementCount) return false
      offset = first
      let index = first
      const stop = Math.min(first + page, rows.length)
      list.style.paddingTop = first * rowHeight + 'px'
      list.style.paddingBottom = (rows.length - stop) * rowHeight + 'px'
      let html = ''
      while (index < stop) {
        const i = index++,
          v = rows[i]
        const a = v.from !== undefined ? format(v.from) : ''
        const b = v.to !== undefined && v.to !== v.from ? format(v.to) : ''
        const span = [a, b].filter(Boolean).join(' – ')
        const compact = [a.slice(5, 19), b.slice(a.slice(0, 10) === b.slice(0, 10) ? 11 : 5, 19)]
          .filter(Boolean)
          .join(' – ')
        const hint = [v.reason || label[v.source], span].filter(Boolean).join(' · ')
        html += `<div class="file-line file-row" draggable="true" data-index="${i}" title="${esc(pathOf(v) + ' · ' + hint)}">
          <span class="hit-name">${icon('file')}${fileName(pathOf(v))}</span><span>${bytes(v.size)}</span>
          <span class="hit-time">${esc(v.reason || label[v.source])}${compact ? `<small class="filter-span">${esc(compact)}</small>` : ''}</span>
          <div>${tool('saveHit', 'down', '下载原文件')}</div>${fileTick(v)}</div>`
      }
      list.innerHTML = html
      return true
    }
    const grid = fileGrid('remote', root, list, rows, draw, {
      windowed: true,
      path: pathOf,
      transfer: (v) => this.send(v, 'original'),
      dragOut: (v) => this.send(v, 'drag'),
      picked: (v) => {
        this.selected = v as Hit[]
        const size = v.reduce((sum, row) => sum + row.size, 0)
        $('[data-selected]', this.result).textContent = v.length ? `已选 ${v.length} 项 · ${bytes(size)}` : ''
        $<HTMLButtonElement>('[data-export]', this.result).disabled = !this.selected.some((x) => !x.archive)
      },
    })
    $('[data-transfer]', grid.bar).title = '下载原文件，保留相对目录并自动重命名同名文件'
    list.onclick = (e) => {
      const btn = (e.target as HTMLElement).closest('[data-action=saveHit]')
      if (btn)
        void attempt(() =>
          this.send([rows[Number(btn.closest<HTMLElement>('[data-index]')!.dataset.index)]], 'original'),
        )
    }
  }
}
