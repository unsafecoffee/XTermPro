import type { Terminal, IDisposable } from '@xterm/xterm'
import { call, type Settings, type HighlightRule } from './api.ts'
import { $, esc, tool, selected, toast } from './ui.ts'
export const fonts: Record<string, string> = {
  cascadia: 'Cascadia Mono',
  consolas: 'Consolas',
  jetbrains: 'JetBrains Mono',
  courier: 'Courier New',
  sarasa: 'Sarasa Mono SC',
}
export function fontFor(s: Settings, fallback: string) {
  return s.font && Object.hasOwn(fonts, s.font) ? '"' + fonts[s.font] + '", ' + fallback : fallback
}
function presets(): HighlightRule[] {
  return [
    { pattern: '(?i)\\b(error|fatal|fail(?:ed)?)\\b', regex: true, color: '#ff727a' },
    { pattern: '(?i)\\bwarn(ing)?\\b', regex: true, color: '#ffbf6d' },
    { pattern: '(?i)\\b(success|ok|passed)\\b', regex: true, color: '#54d5aa' },
    {
      pattern: '\\b(?:(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)\\.){3}(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)\\b',
      regex: true,
      color: '#65baff',
    },
  ]
}
export function bindPatterns(pane: HTMLElement, s: Settings) {
  const enabled = $<HTMLInputElement>('[name=highlight]', pane)
  const container = $('#ruleControls', pane)
  const list = $('#ruleList', pane)
  const render = () => {
    container.hidden = !enabled.checked
    if (enabled.checked && !s.rules?.length) s.rules = presets()
    list.innerHTML = (s.rules || [])
      .map(
        (rule, i) => `<div data-rule="${i}">
    <input type="color" value="${esc(rule.color)}" name="color" title="文字颜色">
    <select name="regex" aria-label="匹配方式"><option value="text">关键词</option><option value="regex" ${selected(rule.regex)}>正则</option></select>
    <input name="pattern" aria-label="高亮内容" spellcheck="false" placeholder="关键词或表达式" value="${esc(rule.pattern)}">
    ${tool('deleteRule', 'trash', '删除规则')}</div>`,
      )
      .join('')
  }
  enabled.oninput = () => {
    s.highlight = enabled.checked
    render()
  }
  list.oninput = (e) => {
    const el = e.target as HTMLInputElement
    const rule = s.rules![Number(el.closest<HTMLElement>('[data-rule]')?.dataset.rule)]
    if (el.name === 'regex') rule.regex = el.value === 'regex'
    else if (el.name === 'color' || el.name === 'pattern') rule[el.name] = el.value
  }
  list.onclick = (e) => {
    const del = (e.target as Element).closest('[data-action=deleteRule]')
    if (!del) return
    s.rules!.splice(Number(del.closest<HTMLElement>('[data-rule]')?.dataset.rule), 1)
    if (!s.rules!.length) enabled.checked = s.highlight = false
    render()
  }
  $('[data-action=addRule]', pane).onclick = () => {
    if (s.rules!.length >= 12) return toast('最多 12 条规则')
    s.rules!.push({ color: '#a78bfa', pattern: '', regex: false })
    render()
    $<HTMLInputElement>('[data-rule]:last-child [name=pattern]', list).focus()
  }
  $('[data-action=defaultRules]', pane).onclick = () => {
    s.rules = presets()
    render()
  }
  render()
}
type Span = [number, number, number, number]

export class Highlights {
  private timer = 0
  private epoch = 0
  private busy = false
  private dirty = false
  private regs: IDisposable[] = []
  private marks: IDisposable[] = []
  private last = ''
  private rules: HighlightRule[] = []
  constructor(
    private term: Terminal,
    private visible: () => boolean,
  ) {}
  configure(s: Settings) {
    this.dispose()
    if (!s.highlight || !s.rules?.length) return
    this.rules = s.rules
    this.regs = [
      this.term.onScroll(this.request),
      this.term.onWriteParsed(this.request),
      this.term.onResize(this.request),
      this.term.buffer.onBufferChange(this.request),
    ]
    this.request()
  }
  request = () => {
    if (!this.rules.length || !this.visible()) return
    this.dirty = true
    if (!this.timer && !this.busy) this.timer = window.setTimeout(() => void this.paint(), 140)
  }
  private clear() {
    for (const d of this.marks) d.dispose()
    this.marks = []
    this.last = ''
  }
  private async paint() {
    this.timer = 0
    this.dirty = false
    if (!this.visible()) return
    const t = this.term,
      buffer = t.buffer.active,
      top = buffer.viewportY
    if (buffer.type !== 'normal') {
      this.clear()
      return
    }
    const lines = Array.from(
      { length: Math.min(t.rows, 512) },
      (_, dy) => buffer.getLine(top + dy)?.translateToString(true) || '',
    )
    const key = [top, t.cols, ...lines].join('\n')
    if (key === this.last && this.marks.every((m) => !(m as { isDisposed?: boolean }).isDisposed)) return
    const token = this.epoch
    this.busy = true
    try {
      const spans = await call<Span[] | null>('highlights', { lines })
      if (token !== this.epoch || !this.visible() || t.buffer.active !== buffer || top !== buffer.viewportY)
        return
      this.clear()
      this.last = key
      let row = -1,
        cols: number[] = []
      for (const [dy, first, end, i] of spans || []) {
        if (!this.rules[i]) continue
        const y = top + dy
        if (row !== y) {
          row = y
          cols = []
          const line = buffer.getLine(y)
          if (!line || line.translateToString(true) !== lines[dy]) {
            this.last = ''
            continue
          }
          for (let x = 0; x < line.length; x++) {
            const cell = line.getCell(x)!
            if (cell.getWidth()) for (const _ of cell.getChars() || ' ') cols.push(x)
          }
          cols.push(line.length)
        }
        const x = cols[first]
        if (x === undefined || cols[end] === undefined) continue
        const marker = t.registerMarker(y - buffer.baseY - buffer.cursorY)
        if (!marker) continue
        const d = t.registerDecoration({
          marker,
          x,
          width: Math.max(1, cols[end] - x),
          foregroundColor: this.rules[i].color,
        })
        if (d) this.marks.push(marker)
        else marker.dispose()
      }
    } catch {
      this.clear()
    } finally {
      this.busy = false
      if (this.dirty) this.request()
    }
  }
  dispose() {
    this.epoch++
    this.rules = []
    clearTimeout(this.timer)
    this.timer = 0
    this.regs.forEach((d) => d.dispose())
    this.regs = []
    this.clear()
  }
}
