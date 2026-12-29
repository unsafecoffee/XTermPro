import { type Settings } from './api.ts'
import { type Tab } from './terminal.ts'
import { CommandHistory, historyKey } from './history.ts'
import { $, $$, esc, icon, checked, modal, attempt, tool, toast } from './ui.ts'

export class Composer {
  private mode: 'one' | 'some' | 'all' = 'one'
  private selection = new Set<string>()
  private text = $<HTMLTextAreaElement>('#command')
  private history = new CommandHistory()
  private drafts = new WeakMap<Tab, { text: string; caret: number }>()
  private active?: Tab
  private sending = false
  constructor(
    private tabs: () => Tab[],
    private current: () => Tab | undefined,
    private settings: () => Settings,
    private manage: () => void,
  ) {
    $('#scope').onclick = () => void this.targets()
    $('#composer').onsubmit = (e) => {
      e.preventDefault()
      void attempt(() => this.submit())
    }
    this.text.onkeydown = (e) => {
      if (e.isComposing || e.keyCode === 229) return
      if (e.key === 'Enter' && !e.shiftKey) {
        e.preventDefault()
        if (!e.repeat) void attempt(() => this.submit())
        return
      }
      if (e.shiftKey || e.ctrlKey || e.altKey || e.metaKey) return
      if (e.key === 'Escape') {
        e.preventDefault()
        const draft = this.history.cancel()
        if (draft) this.showLine(draft)
        else this.current()?.focus()
        return
      }
      if (!['ArrowUp', 'ArrowDown', 'PageUp', 'PageDown'].includes(e.key)) return
      const t = this.current()
      if (
        !t?.isShell ||
        t.state !== 'ready' ||
        this.text.selectionStart !== this.text.selectionEnd ||
        /[\r\n]/.test(this.text.value)
      )
        return
      e.preventDefault()
      const line = this.history.move(
        historyKey(t.host, t.req.shell),
        this.line(),
        e.key.endsWith('Up'),
        e.key.startsWith('Page'),
      )
      if (line) this.showLine(line)
    }
    this.text.oninput = () => {
      this.history.reset()
      this.fit()
    }
    this.update()
  }
  focus() {
    this.text.focus()
  }
  private line() {
    return { text: this.text.value, caret: this.text.selectionStart }
  }
  private showLine(line: { text: string; caret: number }) {
    this.text.value = line.text
    this.text.setSelectionRange(line.caret, line.caret)
    this.fit()
  }
  private fit() {
    this.text.style.height = 'auto'
    this.text.style.height = Math.min(104, Math.max(34, this.text.scrollHeight + 2)) + 'px'
  }
  private eligible() {
    return this.tabs().filter((t) => t.isShell && t.state === 'ready')
  }
  private picked() {
    return this.eligible().filter(
      (t) => this.mode === 'all' || (this.mode === 'some' ? this.selection.has(t.id) : this.current() === t),
    )
  }
  private async targets() {
    const list = this.eligible()
    if (!list.length) {
      toast('暂无可输入命令的终端')
      return
    }
    await modal({
      title: '命令发送范围',
      icon: 'layers',
      accept: '应用',
      body: `<div class="radio-list">
        ${[
          ['one', '当前会话'],
          ['all', '全部已连接终端'],
          ['some', '选择指定终端'],
        ]
          .map(
            ([k, label]) =>
              `<label><input type="radio" name="scope" value="${k}" ${checked(this.mode === k)}>${label}</label>`,
          )
          .join('')}
        <div class="targets">${list.map((t) => `<label><input type="checkbox" name="id" value="${t.id}" ${checked(this.selection.has(t.id))}>${esc(t.title)}<small>${esc(t.description)}</small></label>`).join('')}</div></div>`,
      init: (f) =>
        $$('[name=id]', f).forEach(
          (el) =>
            (el.onchange = () => {
              $<HTMLInputElement>('[value=some]', f).checked = true
            }),
        ),
      save: (f) => {
        const d = new FormData(f),
          mode = String(d.get('scope')),
          ids = d.getAll('id') as string[]
        if (mode === 'some' && !ids.length) throw Error('至少选择一个终端')
        this.mode = mode === 'some' ? 'some' : mode === 'all' ? 'all' : 'one'
        this.selection = new Set(ids)
        this.status()
      },
    })
    this.text.focus()
  }
  status() {
    const current = this.current()
    $('#commandbar').hidden = !current?.isShell
    if (this.active !== current) {
      const line = this.history.cancel() ?? this.line()
      if (this.active) this.drafts.set(this.active, line)
      this.active = current
      this.showLine((current && this.drafts.get(current)) || { text: '', caret: 0 })
    }
    const available = this.eligible()
    if (!available.length) {
      this.mode = 'one'
      this.selection.clear()
      if (!this.tabs().length) this.history.discard()
    }
    const btn = $('#scope')
    btn.classList.toggle('multi', this.mode !== 'one')
    const count = this.picked().length
    btn.innerHTML =
      (this.mode === 'one' ? '当前会话' : (this.mode === 'all' ? '全部会话' : '指定会话') + ' · ' + count) +
      icon('chevron')
    $<HTMLButtonElement>('#send').disabled = !count || this.sending
  }
  update() {
    const s = this.settings()
    const el = $('#snippets')
    el.innerHTML = `<button class="cmd-title">${icon('layers')}快捷命令${icon('chevron')}</button><i></i>
      <div>${s.commands.map((v, i) => `<button class="chip" title="${esc(v.text)}">${icon((['disk', 'ram', 'cpu', 'logs'] as const)[i] || 'terminal')}${esc(v.name)}</button>`).join('')}${tool('new', 'plus', '管理快捷命令')}</div>`
    $('.cmd-title', el).onclick = $('[data-action=new]', el).onclick = this.manage
    $$('.chip', el).forEach(
      (button, i) =>
        (button.onclick = () => {
          this.history.reset()
          this.text.value = s.commands[i].text
          this.fit()
          this.text.focus()
        }),
    )
    this.status()
  }
  private async submit() {
    if (this.sending) return
    this.sending = true
    this.status()
    try {
      await this.send()
    } finally {
      this.sending = false
      this.status()
    }
  }
  private async send() {
    const source = this.current()
    const raw = this.text.value
    if (!raw.trim()) return
    const targets = this.picked()
    if (!targets.length) throw Error('请先选择已连接的目标会话')
    if (this.mode !== 'one' || targets.length > 1 || /[\r\n]/.test(raw)) {
      const ok = await modal({
        icon: 'send',
        title: '确认发送到 ' + targets.length + ' 个终端',
        accept: '发送命令',
        danger: true,
        body: `<div class="confirm-targets">${targets.map((t) => `<div>${icon('terminal')}${esc(t.title)} <small>${esc(t.description)}</small></div>`).join('')}</div><pre class="confirm-command">${esc(raw)}</pre>`,
      })
      if (!ok) return
    }
    const results = await Promise.allSettled(targets.map((t) => t.write(raw.replace(/\r?\n/g, '\r') + '\r')))
    const sent = new Set(
      targets.filter((_, i) => results[i].status === 'fulfilled').map((t) => historyKey(t.host, t.req.shell)),
    )
    for (const key of sent) this.history.record(key, raw)
    const failed = targets.filter((_, i) => results[i].status === 'rejected')
    if (failed.length) throw Error('未能发送到 ' + failed.map((t) => t.title).join('、'))
    if (source === this.current() && this.text.value === raw) {
      this.history.reset()
      this.showLine({ text: '', caret: 0 })
      if (document.activeElement === $('#send') || document.activeElement === document.body) this.focus()
    } else if (source && this.drafts.get(source)?.text === raw) this.drafts.delete(source)
    if (targets.length > 1) toast('已发送到 ' + targets.length + ' 个终端')
  }
}
