import pairs from '../../internal/core/keys.json'
import type { Settings } from './api.ts'
import { $, $$, esc, tool, toast } from './ui.ts'
export type Binding = keyof typeof pairs
const actions = Object.keys(pairs) as Binding[]
export const binding = (s: Settings, k: Binding) => s.hotkeys?.[k] ?? pairs[k][1]
const keys = (v: string) =>
  v
    .split(' ')
    .map((k) => `<kbd>${esc(k)}</kbd>`)
    .join('')
export function quickKeys(s: Settings) {
  return (['quick', 'local', 'new', 'next', 'undo'] as Binding[])
    .map((id) => `<div><span>${pairs[id][0]}</span><div>${keys(binding(s, id) || '未绑定')}</div></div>`)
    .join('')
}
export function chord(e: KeyboardEvent) {
  if (!e.ctrlKey || e.altKey || e.metaKey || e.isComposing) return ''
  let k = e.key.length === 1 ? e.key.toUpperCase() : e.key
  if (e.code === 'Equal' || k === '+') k = '='
  if (e.code === 'Minus') k = '-'
  if (e.code === 'Comma') k = ','
  if (/^Digit\d$/.test(e.code)) k = e.code.slice(-1)
  if (!/^([A-Z0-9,=\-]|Tab)$/.test(k)) return ''
  return 'Ctrl ' + (e.shiftKey && k !== '=' ? 'Shift ' : '') + k
}
export function keyAction(s: Settings, e: KeyboardEvent) {
  const value = chord(e)
  if (value) return actions.find((id) => binding(s, id) === value)
}
export function keyEditor(el: HTMLElement, s: Settings) {
  const section = $('#keyRows', el)
  function list() {
    const previous = $('[data-bind]:focus', section)?.dataset.bind
    section.innerHTML = actions
      .map(
        (id) => `<div class="setting">
    <span>${pairs[id][0]}</span><div class="key-actions"><button data-bind="${id}" title="点击后按新的组合键">${keys(binding(s, id) || '未绑定')}</button>
    ${tool('resetKey', 'refresh', '恢复此项默认快捷键')}</div></div>`,
      )
      .join('')
    $$<HTMLButtonElement>('[data-bind]', section).forEach((btn) => {
      const id = btn.dataset.bind as Binding
      const reset = $<HTMLButtonElement>('[data-action=resetKey]', btn.parentElement!)
      const save = (k: string) => {
        const taken = actions.find((i) => i !== id && k && binding(s, i) === k)
        if (taken) {
          toast(k + ' 已用于「' + pairs[taken][0] + '」', true)
          return
        }
        if (k === 'Ctrl C' || k === 'Ctrl V') {
          toast('此组合键已保留给终端，请换一个', true)
          return
        }
        s.hotkeys = { ...s.hotkeys, [id]: k }
        if (k === pairs[id][1]) delete s.hotkeys[id]
        list()
      }
      reset.disabled = binding(s, id) === pairs[id][1]
      reset.onclick = () => save(pairs[id][1])
      btn.onclick = () => {
        btn.focus()
        btn.classList.add('listening')
        btn.textContent = '请按组合键…'
        btn.onblur = () => {
          btn.classList.remove('listening')
          btn.onkeydown = null
          btn.innerHTML = keys(binding(s, id) || '未绑定')
        }
        btn.onkeydown = (e) => {
          e.stopPropagation()
          e.preventDefault()
          if (e.key === 'Escape') {
            btn.blur()
            return
          }
          if (['Shift', 'Control', 'Alt', 'Meta'].includes(e.key) || e.isComposing) return
          if (e.key === 'Backspace' || e.key === 'Delete') {
            save('')
            return
          }
          const code = chord(e)
          if (!code) {
            toast('请按 Ctrl，可加 Shift，再按字母、数字、Tab、逗号、减号或等号')
            return
          }
          save(code)
        }
      }
      if (previous === id) btn.focus({ preventScroll: true })
    })
  }
  $('[data-action=resetKeys]', el).onclick = () => {
    s.hotkeys = {}
    list()
  }
  list()
}
