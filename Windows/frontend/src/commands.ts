import { type Settings } from './api.ts'
import { type Tab } from './terminal.ts'
import { $, $$, esc, icon, checked, modal, attempt, tool, toast } from './ui.ts'

export class Composer {
  private mode: 'one' | 'some' | 'all' = 'one'
  private selection = new Set<string>()
  private text = $<HTMLTextAreaElement>('#command')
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
      if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) {
        e.preventDefault()
        void attempt(() => this.submit())
      }
    }
    this.text.oninput = () => this.fit()
    this.update()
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
    const available = this.eligible()
    if (!available.length) {
      this.mode = 'one'
      this.selection.clear()
    }
    const btn = $('#scope')
    btn.classList.toggle('multi', this.mode !== 'one')
    const count = this.picked().length
    btn.innerHTML =
      (this.mode === 'one' ? '当前会话' : (this.mode === 'all' ? '全部会话' : '指定会话') + ' · ' + count) +
      icon('chevron')
    $<HTMLButtonElement>('#send').disabled = !count
    $('#commandbar').hidden = !this.current()?.isShell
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
          this.text.value = s.commands[i].text
          this.fit()
          this.text.focus()
        }),
    )
    this.status()
  }
  private async submit() {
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
    const failed = targets.filter((_, i) => results[i].status === 'rejected')
    if (failed.length) throw Error('未能发送到 ' + failed.map((t) => t.title).join('、'))
    this.text.value = ''
    this.fit()
    this.text.focus()
    if (targets.length > 1) toast('已发送到 ' + targets.length + ' 个终端')
  }
}
