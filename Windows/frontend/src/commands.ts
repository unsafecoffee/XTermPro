import { type Settings } from './api.ts'
import { type Tab } from './terminal.ts'
import { CommandHistory, historyKey } from './history.ts'
import {
  $,
  $$,
  esc,
  icon,
  checked,
  modal,
  attempt,
  tool,
  toast,
  field,
  textField,
  note,
  selected,
} from './ui.ts'
import { matching, parameters, substitute, type Scope } from './batch.ts'

export class Composer {
  private mode: Scope = 'one'
  private group = ''
  private sync?: { source: Tab; dest: Tab[] }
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
    private visible: () => Set<string>,
  ) {
    $('#scope').onclick = () => void attempt(() => this.targets(false))
    $('#syncInput').onclick = () => (this.sync ? this.stopSync(true) : void attempt(() => this.targets(true)))
    window.addEventListener('blur', () => this.stopSync(true))
    this.text.addEventListener('focus', () => this.stopSync(true))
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
    this.text.style.height = Math.min(104, this.text.scrollHeight + 2) + 'px'
  }
  private eligible() {
    return this.tabs().filter(
      (t) => t.isShell && t.state === 'ready' && t.host.protocol === this.current()?.host.protocol,
    )
  }
  clearScope() {
    this.stopSync(true)
    this.resetTargets()
  }
  private resetTargets() {
    this.selection.clear()
    this.mode = 'one'
    this.group = ''
  }
  private picked() {
    return this.eligible().filter((t) =>
      this.mode === 'one' ? t === this.current() : this.selection.has(t.id),
    )
  }
  stopSync(notify = false) {
    if (!this.sync) return
    this.sync = undefined
    this.status()
    if (notify) toast('已停止同步输入')
  }
  // xterm onData also emits mouse reports, pasted text and responses to
  // device queries. Only explicitly confirmed keyboard events go to peers.
  mirror(source: Tab, text: string) {
    const sync = this.sync
    if (!sync || source !== sync.source) return
    if (source !== this.current() || sync.dest.some((t) => t.state !== 'ready' || !this.tabs().includes(t))) {
      this.stopSync(true)
      return
    }
    for (const t of sync.dest)
      if (t !== source)
        void t.write(text).catch(() => {
          if (this.sync === sync) {
            this.stopSync()
            toast('同步输入失败，请核对各终端状态', true)
          }
        })
  }
  private async targets(sync: boolean) {
    this.stopSync()
    const list = this.eligible()
    const source = this.current()
    if (!source || source.state !== 'ready' || !list.length) {
      toast('暂无可输入命令的终端')
      return
    }
    const local = !!source.req.local
    if (sync && list.length < 2) {
      toast('请先打开至少两个' + (local ? '本地' : 'SSH') + '终端')
      return
    }
    const groups = [...new Set(list.map((t) => t.host.group).filter(Boolean))]
    const choices = [
      ...(sync ? [] : [['one', '当前会话']]),
      ['visible', '当前分屏'],
      ['all', local ? '全部本地终端' : '全部 SSH 会话'],
      ['some', '指定终端'],
      ...(groups.length ? [['group', '按分组']] : []),
    ]
    const initial = sync ? 'some' : this.mode === 'group' && !groups.includes(this.group) ? 'one' : this.mode
    const ok = await modal({
      title: sync ? '同步键盘输入' : '命令发送范围',
      icon: sync ? 'keyboard' : 'layers',
      width: 560,
      accept: sync ? '开始同步' : '应用',
      danger: sync,
      body:
        `<div class="radio-list batch">
      <div class="batch-scopes">${choices.map(([k, label]) => `<label><input type="radio" name="scope" value="${k}" ${checked(initial === k)}>${label}</label>`).join('')}
      ${groups.length ? `<select aria-label="会话分组" name="group">${groups.map((g) => `<option ${selected(g === this.group)}>${esc(g)}</option>`).join('')}</select>` : ''}</div>
      <div class="batch-total"></div>
      <div class="targets">${list.map((t) => `<label><input type="checkbox" name="id" value="${t.id}" ${checked(sync ? t === source : this.selection.has(t.id))} ${sync && t === source ? 'disabled' : ''}>${esc(t.title)}<small>${esc(t.description)}</small>${sync && t === source ? ' · 输入端' : ''}</label>`).join('')}</div></div>` +
        note(
          sync
            ? '所选终端会实时收到按键，包括回车。请勿输入密码。切换标签、粘贴或按 Ctrl + Shift + Y 会停止同步。'
            : '仅列出已连接的' + (local ? '本地' : 'SSH') + '终端。发送一次后自动回到当前会话。',
        ),
      init: (f) => {
        const boxes = $$<HTMLInputElement>('[name=id]', f)
        const refresh = () => {
          const mode = new FormData(f).get('scope') as Scope
          const group = String(new FormData(f).get('group') || '')
          const dest = new Set<string>(
            matching(
              list,
              source,
              mode,
              new Set(boxes.filter((c) => c.checked).map((c) => c.value)),
              this.visible(),
              group,
            ).map((t) => t.id),
          )
          if (sync) dest.add(source.id)
          for (const box of boxes) box.checked = dest.has(box.value)
          $('.batch-total', f).textContent =
            `${local ? '本地终端' : 'SSH 会话'} · 已选 ${dest.size} / ${list.length}`
        }
        f.onchange = (e) => {
          const name = (e.target as HTMLInputElement).name
          if (name === 'id' || name === 'group')
            $<HTMLInputElement>('[name=scope][value=' + (name === 'id' ? 'some' : 'group') + ']', f).checked =
              true
          refresh()
        }
        refresh()
      },
      save: (f) => {
        const d = new FormData(f),
          mode = String(d.get('scope')) as Scope,
          ids = $$<HTMLInputElement>('[name=id]:checked', f).map((c) => c.value)
        if (this.current() !== source || ids.some((id) => !this.eligible().some((t) => t.id === id)))
          throw Error('连接状态已变化，请重新选择')
        if (!ids.length) throw Error('至少选择一个终端')
        if (sync) {
          if (ids.length < 2) throw Error('请再选择一个同步目标')
          this.resetTargets()
          this.sync = { source, dest: list.filter((t) => ids.includes(t.id)) }
        } else {
          this.mode = mode
          this.selection = new Set(ids)
          this.group = String(d.get('group') || '')
        }
        this.status()
      },
    })
    if (sync && ok) source.focus()
    else if (!sync) this.text.focus()
  }
  status() {
    const current = this.current()
    $('#commandbar').hidden = !current?.isShell
    if (this.active !== current) {
      this.resetTargets()
      const line = this.history.cancel() ?? this.line()
      if (this.active) this.drafts.set(this.active, line)
      this.active = current
      this.showLine((current && this.drafts.get(current)) || { text: '', caret: 0 })
    }
    const available = this.eligible()
    if (this.sync && (this.sync.source !== current || !this.sync.dest.every((t) => available.includes(t)))) {
      this.sync = undefined
      toast('同步输入已停止，当前标签或连接状态已变化')
    }
    const syncBtn = $<HTMLButtonElement>('#syncInput')
    syncBtn.classList.toggle('live', !!this.sync)
    syncBtn.innerHTML = icon('keyboard') + (this.sync ? '停止同步 · ' + this.sync.dest.length : '同步输入')
    syncBtn.setAttribute('aria-pressed', String(!!this.sync))
    for (const el of $$('[data-tab]'))
      el.classList.toggle('sync-target', !!this.sync?.dest.some((t) => t.id === el.dataset.tab))
    if (!available.length || (this.mode !== 'one' && this.picked().length !== this.selection.size)) {
      this.resetTargets()
      if (!this.tabs().length) this.history.discard()
    }
    const btn = $('#scope')
    btn.classList.toggle('multi', this.mode !== 'one')
    const count = this.picked().length
    btn.innerHTML =
      (this.mode === 'one'
        ? '当前会话'
        : {
            all: current?.req.local ? '本地终端' : '全部 SSH',
            visible: '当前分屏',
            some: '指定会话',
            group: '会话分组',
          }[this.mode] +
          ' · ' +
          count) + icon('chevron')
    $<HTMLButtonElement>('#send').disabled = !count || this.sending
  }
  update() {
    const s = this.settings()
    const el = $('#snippets')
    el.innerHTML = `<button class="cmd-title">${icon('layers')}快捷命令${icon('chevron')}</button><i></i>
      <div>${s.commands.map((v, i) => `<button class="chip" title="${esc(v.text)}">${icon((['disk', 'ram', 'cpu', 'logs'] as const)[i] || 'terminal')}${esc(v.name)}</button>`).join('')}${tool('new', 'plus', '管理快捷命令')}</div>`
    $('[data-action=new]', el).onclick = this.manage
    const strip = $('div', el)
    strip.onwheel = (event) => {
      if (event.ctrlKey || strip.scrollWidth <= strip.clientWidth || Math.abs(event.deltaY) <= Math.abs(event.deltaX)) return
      strip.scrollLeft += event.deltaY
      event.preventDefault()
    }
    $('.cmd-title', el).title = '按名称、命令内容或分组查找'
    $('.cmd-title', el).onclick = () =>
      void attempt(async () => {
        const groups = [...new Set(s.commands.map((v) => v.group || '未分组'))]
        let index = -1
        let manage = false
        await modal({
          title: '快捷命令',
          icon: 'layers',
          width: 600,
          only: true,
          accept: '管理命令',
          body: `<div class="p5-row cmd-filter">${textField('', 'filterCmd', '搜索名称或命令内容')}<select name="cmdGroup"><option value="">全部分组</option>${groups.map((g) => `<option>${esc(g)}</option>`).join('')}</select></div><div id="commandChoices"></div>`,
          init: (f, done) => {
            const filter = $<HTMLInputElement>('[name=filterCmd]', f),
              group = $<HTMLSelectElement>('[name=cmdGroup]', f)
            const list = $('#commandChoices', f)
            const show = () => {
              const q = filter.value.trim().toLowerCase()
              list.innerHTML =
                s.commands
                  .map((v, i) => {
                    const g = v.group || '未分组'
                    if (
                      (group.value && group.value !== g) ||
                      !(g + ' ' + v.name + ' ' + v.text).toLowerCase().includes(q)
                    )
                      return ''
                    return `<button type="button" data-cmd="${i}"><strong>${esc(v.name)}</strong><small>${esc(g)}</small><code>${esc(v.text)}</code></button>`
                  })
                  .join('') || '<p class="p5-hint">没有匹配项</p>'
              $$('[data-cmd]', list).forEach(
                (btn) =>
                  (btn.onclick = () => {
                    index = Number(btn.dataset.cmd)
                    done(false)
                  }),
              )
            }
            filter.oninput = group.onchange = show
            filter.onkeydown = (e) => {
              if (e.key === 'Enter' && !e.isComposing) {
                e.preventDefault()
                $('[data-cmd]', list)?.click()
              }
            }
            show()
          },
          save: () => {
            manage = true
          },
        })
        if (manage) this.manage()
        else if (index >= 0) $$('.chip', el)[index]?.click()
      })
    $$('.chip', el).forEach(
      (button, i) =>
        (button.onclick = () =>
          void attempt(async () => {
            const tab = this.current()
            const template = s.commands[i].text
            const names = parameters(template)
            let value = template
            if (names.length) {
              if (names.length > 16) throw Error('每条命令最多 16 个不同参数')
              const ok = await modal({
                title: s.commands[i].name,
                icon: 'terminal',
                accept: '填入命令栏',
                body:
                  `<pre class="confirm-command">${esc(template)}</pre><div class="form-grid">${names.map((n, i) => field(n, textField('', 'var' + i, '输入参数', 'required maxlength="2048"'), true)).join('')}</div>` +
                  note('参数按原文替换。填入后先核对命令，再按回车发送。'),
                save: (f) => {
                  const d = new FormData(f)
                  value = substitute(template, new Map(names.map((n, i) => [n, String(d.get('var' + i))])))
                },
              })
              if (!ok || this.current() !== tab) return
            }
            this.history.reset()
            this.text.value = value
            this.fit()
            this.text.focus()
          })),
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
    if (this.current() !== source || targets.some((t) => !this.eligible().includes(t)))
      throw Error('连接状态已变化，未发送命令')
    this.resetTargets()
    this.status()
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
