import { diffLines } from 'diff'
import { $, esc, tool, modal, toast } from './ui.ts'

// The textarea remains the sole editable surface for IME, clipboard and
// shortcuts. Paint only the visible rows underneath, including on long files.
const syntax =
  /("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')|(#.*|\/\/.*)|(\b(?:else|if|elif|for|while|in|def|function|case|return|export|import|from|try|catch|except|class|const|var|let|true|false|null|None|then|echo|do|done|fi|exit|local|server|location|listen|proxy_pass|include|select|where|and|or|order|by)\b)|(\b\d+(?:\.\d+)?\b)|([\w.-]+(?=\s*[:=]))|(\b(?:error|warn|warning|fatal|failed)\b)/gi
function paintCode(text: string) {
  if (text.length > 6000) return esc(text)
  let last = 0,
    out = ''
  for (const m of text.matchAll(syntax)) {
    const index = m.index!
    out += esc(text.slice(last, index))
    const kind = m.slice(1).findIndex((x) => x !== undefined)
    out += `<span class="tok${kind}">${esc(m[0])}</span>`
    last = index + m[0].length
  }
  return out + esc(text.slice(last))
}
export function editorHtml(readOnly: boolean) {
  return `<div class="editor-search"><input id="findText" placeholder="查找 · Ctrl+F" autocomplete="off" spellcheck="false">
    <span class="findCount"></span>${tool('prevFind', 'left', '上一个匹配')}${tool('nextFind', 'right', '下一个匹配')}
    ${readOnly ? '' : `<input id="replaceText" placeholder="替换为 · Ctrl+H" autocomplete="off"> <button type="button" data-action="replace" class="secondary">替换</button><button type="button" data-action="replaceAll" class="secondary">全部替换</button>`}
  </div>
  <div class="editor-body"><div class="editor-numbers" aria-hidden="true"><pre></pre></div>
   <div class="editor-paint" aria-hidden="true"><pre></pre></div>
   <textarea id="editor" autofocus aria-label="远程文本" wrap="off" autocapitalize="off" autocomplete="off" spellcheck="false" ${readOnly ? 'readonly' : ''}></textarea></div>`
}
export function bindEditor(f: HTMLFormElement, original: string, readOnly: boolean) {
  const field = $<HTMLTextAreaElement>('#editor', f)
  const nums = $('.editor-numbers pre', f),
    code = $('.editor-paint pre', f)
  const find = $<HTMLInputElement>('#findText', f),
    replace = $<HTMLInputElement>('#replaceText', f)
  let text = '',
    offsets: number[] = [],
    last = -1
  function draw() {
    const first = Math.max(0, Math.floor(field.scrollTop / 21) - 3)
    const visible = Math.ceil(field.clientHeight / 21) + 8
    const y = first * 21 - field.scrollTop
    code.style.transform = `translate(${-field.scrollLeft}px,${y}px)`
    nums.style.transform = `translateY(${y}px)`
    if (last === first) return
    last = first
    const lines = [],
      marks = []
    for (let i = first; i < Math.min(offsets.length, first + visible); i++) {
      lines.push(
        paintCode(text.slice(offsets[i], i + 1 === offsets.length ? text.length : offsets[i + 1] - 1)),
      )
      marks.push(i + 1)
    }
    nums.textContent = marks.join('\n')
    code.innerHTML = lines.join('\n')
  }
  function count() {
    const q = find.value
    let n = 0,
      i = 0
    if (q)
      while ((i = field.value.indexOf(q, i)) >= 0) {
        n++
        i += q.length
        if (n > 999) break
      }
    $('.findCount', f).textContent = q ? (n > 999 ? '999+' : String(n)) : ''
  }
  function change() {
    text = field.value
    last = -1
    offsets = [0]
    for (let pos = text.indexOf('\n'); pos >= 0; pos = text.indexOf('\n', pos + 1)) offsets.push(pos + 1)
    count()
    draw()
  }
  field.value = original
  field.setSelectionRange(0, 0)
  field.onscroll = draw
  field.oninput = change
  find.oninput = count
  change()
  const seek = (back = false) => {
    const q = find.value
    if (!q) {
      find.focus()
      return false
    }
    const i = back
      ? field.selectionStart === 0
        ? -1
        : text.lastIndexOf(q, field.selectionStart - 1)
      : text.indexOf(q, field.selectionEnd)
    const pos = i >= 0 ? i : back ? text.lastIndexOf(q) : text.indexOf(q)
    if (pos < 0) {
      toast('未找到匹配文本')
      return false
    }
    field.focus()
    field.setSelectionRange(pos, pos + q.length)
    let a = 0,
      b = offsets.length
    while (a + 1 < b) {
      const mid = (a + b) >> 1
      if (offsets[mid] <= pos) a = mid
      else b = mid
    }
    field.scrollTop = Math.max(0, a * 21 - field.clientHeight / 3)
    field.scrollLeft = Math.max(0, (pos - offsets[a]) * 8 - field.clientWidth / 3)
    draw()
    return true
  }
  $('[data-action=prevFind]', f).onclick = () => seek(true)
  $('[data-action=nextFind]', f).onclick = () => seek()
  find.onkeydown = (e) => {
    if (e.key === 'Enter' && !e.isComposing) {
      e.preventDefault()
      seek(e.shiftKey)
    }
  }
  if (!readOnly) {
    const replaceOne = () => {
      const q = find.value
      if (!q) return find.focus()
      if (text.slice(field.selectionStart, field.selectionEnd) !== q && !seek()) return
      field.setRangeText(replace.value, field.selectionStart, field.selectionEnd, 'end')
      change()
      field.focus()
    }
    replace.onkeydown = (e) => {
      if (e.key === 'Enter' && !e.isComposing) {
        e.preventDefault()
        replaceOne()
      }
    }
    $('[data-action=replace]', f).onclick = replaceOne
    $('[data-action=replaceAll]', f).onclick = () => {
      const q = find.value,
        v = replace.value
      if (!q) return find.focus()
      let n = 0
      for (let i = text.indexOf(q); i >= 0; i = text.indexOf(q, i + q.length)) n++
      if (!n) return toast('未找到匹配文本')
      if (text.length + n * (v.length - q.length) > 1 << 20) return toast('替换结果超过 1 MB', true)
      field.setRangeText(
        text.replaceAll(q, () => v),
        0,
        text.length,
        'start',
      )
      change()
      field.focus()
      toast('已替换 ' + n + ' 处')
    }
  }
  f.onkeydown = (e) => {
    if (e.isComposing) return
    if (e.ctrlKey)
      switch (e.key.toLowerCase()) {
        case 's':
          e.preventDefault()
          f.requestSubmit()
          return
        case 'f':
          e.preventDefault()
          find.focus()
          find.select()
          return
        case 'h':
          if (replace) {
            e.preventDefault()
            replace.focus()
            replace.select()
          }
          return
      }
    if (!readOnly && e.target === field && e.key === 'Tab' && !e.shiftKey) {
      e.preventDefault()
      field.setRangeText('\t', field.selectionStart, field.selectionEnd, 'end')
      change()
    }
  }
  const observer = new ResizeObserver(() => {
    last = -1
    draw()
  })
  observer.observe(field)
  return { field, dispose: () => observer.disconnect() }
}
export function diffView(before: string, after: string) {
  const parts = diffLines(before, after, { maxEditLength: 2200, timeout: 120 })
  if (!parts) {
    return `<p class="muted">改动范围较大，请核对以下新内容后再保存。</p><pre class="diff-large">${esc(after)}</pre>`
  }
  const html: string[] = []
  let removed = 0,
    added = 0,
    omitted = 0
  let old = 1,
    next = 1
  for (const part of parts) {
    const lines = part.value.split('\n')
    if (lines.at(-1) === '') lines.pop()
    if (part.added) added += lines.length
    if (part.removed) removed += lines.length
    for (let j = 0; j < lines.length; j++) {
      const a = part.added ? '' : old++,
        b = part.removed ? '' : next++
      if (!part.added && !part.removed && j >= 2 && j < lines.length - 2) {
        if (j === 2 && html.length < 2000)
          html.push(`<div class="unchanged">⋯ 另有 ${lines.length - 4} 行未变化</div>`)
        continue
      }
      if (html.length >= 2000) {
        omitted++
        continue
      }
      html.push(
        `<div class="diff-line ${part.added ? 'added' : part.removed ? 'removed' : ''}"><small>${a}</small><small>${b}</small><b>${part.added ? '+' : part.removed ? '−' : ' '}</b><code>${esc(lines[j])}</code></div>`,
      )
    }
  }
  const newline =
    before.endsWith('\n') !== after.endsWith('\n')
      ? after.endsWith('\n')
        ? ' · 新增末尾换行'
        : ' · 删除末尾换行'
      : ''
  return `<p class="diff-count">新增 ${added} 行　删除 ${removed} 行${newline}${omitted ? ' · 仅显示前 2,000 行' : ''}</p><div class="diff-body">${html.join('')}</div>`
}
export function previewChanges(name: string, before: string, after: string) {
  return modal({
    title: '确认保存 · ' + name,
    icon: 'edit',
    width: 890,
    body: diffView(before, after),
    accept: '确认写入',
    cancel: '继续编辑',
  })
}
