import { Terminal, type ITheme } from '@xterm/xterm'
import { FitAddon } from '@xterm/addon-fit'
import { SearchAddon } from '@xterm/addon-search'
import { SerializeAddon } from '@xterm/addon-serialize'
import { call, type Connect, type Host, type Settings, endpoint, fileOnly, shellName, uid } from './api.ts'
import { confirmBox, toast, $, icon, tool, attempt } from './ui.ts'
import { Highlights, fontFor } from './highlights.ts'
import { profileTheme } from './walls.ts'

export const termTheme = (light: boolean): ITheme => ({
  background: '#00000000',
  foreground: light ? '#152f49' : '#e2edf8',
  cursor: light ? '#0075ad' : '#87daff',
  cursorAccent: light ? '#fff' : '#0d1826',
  selectionBackground: light ? '#89c9fd99' : '#459ed177',
  black: light ? '#212e40' : '#303c4f',
  red: light ? '#bf2541' : '#ff767f',
  green: light ? '#14854f' : '#76dbb1',
  yellow: light ? '#a15b0e' : '#efc674',
  blue: light ? '#3456bb' : '#7cafff',
  magenta: light ? '#8a42ae' : '#d0a0fb',
  cyan: light ? '#007b8b' : '#71dbe8',
  white: light ? '#445267' : '#ccd8e5',
  brightBlack: '#6b809c',
  brightBlue: light ? '#195ed1' : '#93c4ff',
  brightRed: light ? '#c53f50' : '#ff9393',
  brightGreen: light ? '#138756' : '#94f4ce',
  brightYellow: light ? '#94601d' : '#ffe3a1',
  brightMagenta: light ? '#aa459e' : '#e3c4ff',
  brightCyan: light ? '#087482' : '#92eff4',
  brightWhite: light ? '#25314a' : '#fff',
})
type Hooks = {
  settings: () => Settings
  activate: () => void
  status: () => void
  files: () => void
  zoom: (n: number) => void
  key: (ev: KeyboardEvent) => boolean
  mirror: (text: string) => void
  stopSync: () => void
}
export const terminalFont = '"Cascadia Mono", Consolas, "SFMono-Regular", Menlo, "Microsoft YaHei UI", "Microsoft YaHei", "PingFang SC", monospace'

export class Tab {
  alias = ''
  tagColor = ''
  pinned = false
  detached = false
  get badge() {
    return {
      alias: this.alias || undefined,
      tagColor: this.tagColor || undefined,
      pinned: this.pinned || undefined,
    }
  }
  restoreBadge(value: { alias?: string; tagColor?: string; pinned?: boolean }) {
    this.alias = value.alias || ''
    this.tagColor = value.tagColor || ''
    this.pinned = !!value.pinned
  }
  id = uid()
  placeholder = false
  state: 'connecting' | 'ready' | 'ended' = 'connecting'
  cwd = ''
  fileDir = ''
  failure = ''
  failures = 0
  retryTimer = 0
  readySince = 0
  unread = false
  view = document.createElement('div')
  frame = document.createElement('div')
  term?: Terminal
  fit?: FitAddon
  find?: SearchAddon
  private colors?: Highlights
  private searchBox?: HTMLElement
  private observer?: ResizeObserver
  private nextFit = 0
  private selectTimer = 0
  private sending = Promise.resolve()
  private closed = false
  private lastSize = ''
  private pending = 0
  private held: Uint8Array[] = []
  private heldBytes = 0
  private heldTimer = 0
  private drain?: Promise<void>
  private drained?: () => void
  private cancelCapture?: () => void
  constructor(
    public req: Connect,
    public host: Host,
    private hooks: Hooks,
  ) {
    this.view.className = 'tab-view'
    this.view.dataset.id = this.id
    this.frame.className = 'terminal-frame'
    this.view.append(this.frame)
    this.view.addEventListener('pointerdown', () => hooks.activate(), true)
    if (fileOnly(host.protocol)) {
      this.frame.classList.add('file-placeholder')
      this.frame.innerHTML = `${icon('folder')}<h2></h2><button class="primary">${icon('open')}打开文件传输</button>`
      $('h2', this.frame).textContent = host.name
      $('button', this.frame).onclick = () => hooks.files()
    }
  }
  get isShell() {
    return !fileOnly(this.host.protocol)
  }
  get title() {
    if (this.alias) return this.alias
    return this.req.local ? shellName(this.req.shell) : this.host.name || this.host.host
  }
  get description() {
    return this.req.local ? this.title : endpoint(this.host)
  }
  get size() {
    return this.term ? `${this.term.cols} × ${this.term.rows}` : ''
  }
  mount(parent: HTMLElement) {
    if (this.view.parentNode !== parent) parent.append(this.view)
    if (!this.term && this.isShell) this.createTerminal()
    this.resize()
  }
  private createTerminal() {
    const s = this.hooks.settings()
    const term = (this.term = new Terminal({
      allowTransparency: true,
      fontFamily: fontFor(s, terminalFont),
      fontSize: s.size,
      lineHeight: (s.lineHeight || 112) / 100,
      scrollback: s.history,
      cursorBlink: !!s.blink,
      theme: termTheme(profileTheme(this.view, this.host, s)),
      cursorStyle: s.cursor || 'block',
      cursorInactiveStyle: 'outline',
      rightClickSelectsWord: false,
      wordSeparator: ' ()[]{}\'"\x60<>|,;，；（）【】\t',
      macOptionIsMeta: false,
      linkHandler: { activate: () => {} },
      allowProposedApi: true,
      logLevel: 'off',
      minimumContrastRatio: 1,
    }))
    this.fit = new FitAddon()
    this.find = new SearchAddon()
    term.loadAddon(this.fit)
    term.loadAddon(this.find)
    term.open(this.frame)
    this.colors = new Highlights(term, () => !this.closed && !this.view.hidden && this.frame.clientHeight > 0)
    this.colors.configure(s)
    term.parser.registerOscHandler(7, (data) => {
      try {
        const u = new URL(data)
        if (u.protocol === 'file:') {
          const d = decodeURIComponent(u.pathname)
          if (d.startsWith('/') && d.length <= 4096 && !/[\x00-\x1f\x7f]/.test(d)) {
            this.cwd = d
            this.hooks.status()
          }
        }
      } catch {}
      return true
    })
    // No terminal control sequence may access the operating system clipboard.
    term.parser.registerOscHandler(52, () => true)
    term.parser.registerOscHandler(6315, () => true)
    term.onData((value) => {
      if (this.state === 'ready' && !this.detached) void attempt(() => this.write(value))
    })
    term.onKey(({ key, domEvent }) => {
      if (this.state === 'ready' && !domEvent.isComposing && domEvent.keyCode !== 229) this.hooks.mirror(key)
    })
    this.frame.addEventListener('compositionend', (e) => {
      if (this.state === 'ready' && e.data) this.hooks.mirror(e.data)
    })
    term.onResize(() => this.sendSize())
    term.attachCustomKeyEventHandler((e) => {
      if (e.type === 'keydown' && this.hooks.key(e)) {
        e.preventDefault()
        e.stopPropagation()
        return false
      }
      return true
    })
    term.attachCustomWheelEventHandler((e) => {
      if (!e.ctrlKey) return true
      e.preventDefault()
      this.hooks.zoom(e.deltaY < 0 ? 1 : -1)
      return false
    })
    term.onSelectionChange(() => {
      if (!this.hooks.settings().autoCopy) return
      clearTimeout(this.selectTimer)
      this.selectTimer = window.setTimeout(() => {
        if (term.hasSelection()) void attempt(() => this.copy())
      }, 80)
    })
    this.frame.addEventListener('contextmenu', (e) => {
      e.preventDefault()
      if (this.hooks.settings().rightPaste) void attempt(() => this.paste())
    })
    this.frame.addEventListener(
      'paste',
      (e) => {
        e.preventDefault()
        e.stopImmediatePropagation()
        void attempt(() => this.paste(e.clipboardData?.getData('text/plain')))
      },
      true,
    )
    this.frame.addEventListener(
      'mousedown',
      (e) => {
        const pattern = this.hooks.settings().wordPattern
        if (e.button === 0 && e.detail === 2 && pattern) void attempt(() => this.selectMatch(pattern, e))
      },
      true,
    )
    // A monitor change can leave the frame unchanged while xterm rounds
    // its cells to a new physical pixel grid. Wait for the rendered screen,
    // not a media-query callback that may run before xterm remeasures it.
    // Ignore the screen notifications caused by our own ordinary fits.
    let screenDpr = window.devicePixelRatio
    this.observer = new ResizeObserver((entries) => {
      let fit = false
      for (const entry of entries) {
        if (entry.target === this.frame) fit = true
        else if (screenDpr !== window.devicePixelRatio) {
          screenDpr = window.devicePixelRatio
          fit = true
        }
      }
      if (fit) this.resize()
    })
    this.observer.observe(this.frame)
    this.observer.observe($('.xterm-screen', this.frame))
  }
  private async selectMatch(pattern: string, e: MouseEvent) {
    const term = this.term!
    const rect = $('.xterm-screen', this.frame).getBoundingClientRect()
    const x = Math.floor(((e.clientX - rect.left) * term.cols) / rect.width)
    const y = Math.floor(((e.clientY - rect.top) * term.rows) / rect.height) + term.buffer.active.viewportY
    const line = term.buffer.active.getLine(y)
    if (!line || x < 0 || x >= term.cols) return
    const map: number[] = []
    let text = '',
      cursor = 0
    for (let i = 0; i < line.length; i++) {
      const cell = line.getCell(i)!
      if (!cell.getWidth()) continue
      if (i <= x) cursor = map.length
      const ch = cell.getChars() || ' '
      for (const _ of ch) map.push(i)
      text += ch
    }
    map.push(line.length)
    const pos = await call<number[] | null>('word', { name: pattern, text, cols: cursor })
    if (pos && !this.closed && term.buffer.active.getLine(y)?.translateToString() === text)
      term.select(map[pos[0]], y, map[pos[1]] - map[pos[0]])
  }
  update(s: Settings, zoom: number) {
    if (this.term) {
      this.term.options.theme = termTheme(profileTheme(this.view, this.host, s))
      this.term.options.scrollback = s.history
      this.term.options.fontFamily = fontFor(s, terminalFont)
      this.term.options.lineHeight = (s.lineHeight || 112) / 100
      this.term.options.cursorStyle = s.cursor || 'block'
      this.term.options.cursorBlink = !!s.blink
      this.colors?.configure(s)
      this.resize()
      this.setFont(zoom)
    }
  }
  setFont(size: number) {
    if (this.term && this.term.options.fontSize !== size) {
      this.term.options.fontSize = size
      this.resize()
    }
  }
  resize() {
    if (this.view.hidden || this.closed || !this.fit) return
    this.colors?.request()
    this.flushOutput()
    cancelAnimationFrame(this.nextFit)
    this.nextFit = requestAnimationFrame(() => {
      if (!this.view.hidden && this.frame.clientWidth > 45 && this.frame.clientHeight > 30 && !this.closed)
        this.fit?.fit()
    })
  }
  private sendSize() {
    if (!this.term || this.state !== 'ready' || this.lastSize === this.size) return
    this.lastSize = this.size
    this.hooks.status()
    void call('resize', { id: this.id, cols: this.term.cols, rows: this.term.rows }).catch(() => {})
  }
  focus() {
    if (!this.view.hidden && !this.closed) this.term?.focus()
  }
  async start() {
    if (this.term && this.frame.clientWidth > 45) this.fit?.fit()
    await call('start', {
      session: { ...this.req, id: this.id, cols: this.term?.cols || 100, rows: this.term?.rows || 28 },
    })
  }
  ready(h: Host) {
    this.host = h
    if (this.term) this.term.options.theme = termTheme(profileTheme(this.view, h, this.hooks.settings()))
    this.state = 'ready'
    this.readySince = Date.now()
    this.sendSize()
  }
  output(data: string) {
    if (this.closed || !this.term) return
    let bytes: Uint8Array
    const decoder = (Uint8Array as unknown as { fromBase64?: (s: string) => Uint8Array }).fromBase64
    if (decoder) bytes = decoder(data)
    else {
      const str = atob(data)
      bytes = new Uint8Array(str.length)
      for (let i = 0; i < str.length; i++) bytes[i] = str.charCodeAt(i)
    }
    this.pending += bytes.length
    // Only buffer hidden terminals. Bytes count toward backpressure from the
    // instant they arrive, and visibility changes preserve wire order.
    if (
      bytes.length < 8192 &&
      (this.view.hidden ||
        !this.view.isConnected ||
        document.hidden ||
        $('#sessionView').hidden ||
        !$('#settings').hidden)
    ) {
      this.held.push(bytes)
      this.heldBytes += bytes.length
      if (this.heldBytes >= 16 * 1024 || this.held.length >= 64) this.flushOutput()
      else if (!this.heldTimer) this.heldTimer = window.setTimeout(() => this.flushOutput(), 24)
    } else {
      this.flushOutput()
      this.parse(bytes)
    }
    if (this.pending > 512 * 1024 && !this.drain)
      this.drain = new Promise((resolve) => {
        this.drained = resolve
      })
    return this.drain
  }
  private flushOutput() {
    if (!this.heldBytes) return
    clearTimeout(this.heldTimer)
    this.heldTimer = 0
    let joined = this.held[0]
    if (this.held.length > 1) {
      joined = new Uint8Array(this.heldBytes)
      let pos = 0
      for (const bytes of this.held) {
        joined.set(bytes, pos)
        pos += bytes.length
      }
    }
    this.held.length = 0
    this.heldBytes = 0
    this.parse(joined)
  }
  private parse(bytes: Uint8Array) {
    const count = bytes.length
    this.term!.write(bytes, () => {
      this.pending -= count
      if (this.pending < 128 * 1024) {
        this.drained?.()
        this.drained = undefined
        this.drain = undefined
      }
    })
  }
  write(text: string) {
    const next = this.sending.then(() => {
      if (this.state !== 'ready' || !this.isShell || this.closed) throw Error('终端尚未就绪')
      return call('input', { id: this.id, text })
    })
    this.sending = next.catch(() => {})
    return next
  }
  async copy() {
    const value = this.term?.getSelection()
    if (value) await window.runtime.ClipboardSetText(value)
  }
  async paste(text?: string) {
    this.hooks.stopSync()
    if (this.state !== 'ready' || !this.term) return
    const value = text ?? (await window.runtime.ClipboardGetText())
    if (!value) return
    if (
      /[\x00-\x1f\x7f]/.test(value) &&
      !(await confirmBox(
        '将内容粘贴到 ' + this.title + '？',
        '剪贴板包含换行或控制字符，可能立即执行命令。\n\n' + value.slice(0, 360),
        '粘贴',
        true,
      ))
    )
      return
    this.term.paste(value)
  }
  search() {
    if (!this.find) return
    if (!this.searchBox) {
      const box = (this.searchBox = document.createElement('div'))
      box.className = 'findbar'
      box.innerHTML = `${icon('search')}<input placeholder="查找终端内容" aria-label="查找终端内容">${tool('prev', 'back', '上一个')}${tool('next', 'chevron', '下一个')}${tool('hide', 'x', '关闭查找')}`
      this.view.append(box)
      const input = $<HTMLInputElement>('input', box)
      const run = (prev = false) => {
        const ok = prev ? this.find!.findPrevious(input.value) : this.find!.findNext(input.value)
        input.classList.toggle('miss', !ok && !!input.value)
      }
      $('[data-action=prev]', box).onclick = () => run(true)
      $('[data-action=next]', box).onclick = () => run()
      const hide = () => {
        box.hidden = true
        this.find?.clearDecorations()
        this.focus()
      }
      $('[data-action=hide]', box).onclick = hide
      input.onkeydown = (e) => {
        if (e.key === 'Escape') hide()
        if (e.key === 'Enter') run(e.shiftKey)
        e.stopPropagation()
      }
      input.oninput = () => run()
    }
    this.searchBox.hidden = false
    $<HTMLInputElement>('input', this.searchBox).select()
  }
  end(reason: string, retry: () => void, cancel?: () => void, label = '重新连接') {
    if (this.closed) return
    this.flushOutput()
    this.view.querySelector('.ended')?.remove()
    this.state = 'ended'
    this.failure = reason
    const banner = document.createElement('div')
    banner.className = 'ended'
    banner.innerHTML = `${icon(reason ? 'alert' : 'info')}<span></span><button>${icon('refresh')}重新连接</button>`
    $('span', banner).textContent = reason || '会话已结束'
    $('button', banner).onclick = retry
    $('button', banner).textContent = label
    if (cancel) {
      const btn = document.createElement('button')
      btn.textContent = '停止重试'
      btn.onclick = cancel
      banner.append(btn)
    }
    this.view.append(banner)
  }
  snapshot() {
    if (!this.term) return ''
    this.flushOutput()
    const buf = this.term.buffer.active,
      rows: string[] = []
    for (let i = 0; i < buf.length; i++) {
      const line = buf.getLine(i)!
      if (line.isWrapped && rows.length) rows[rows.length - 1] += line.translateToString(true)
      else rows.push(line.translateToString(true))
    }
    return rows.join('\n').trimEnd()
  }
  // This write callback is an ordered fence, even under sustained output.
  // Do not use the text export here: VT attributes and cursor modes matter.
  capture() {
    const terminal = this.term!
    this.flushOutput()
    return new Promise<{ cols: number; rows: number; screen: string }>((resolve, reject) => {
      this.cancelCapture = () => reject(Error('终端已关闭'))
      terminal.write('', () => {
        this.cancelCapture = undefined
        const addon = new SerializeAddon()
        try {
          terminal.loadAddon(addon)
          let screen = addon.serialize({ scrollback: 1000 })
          if (screen.length > 900000) screen = addon.serialize({ scrollback: 80 })
          resolve({ cols: terminal.cols, rows: terminal.rows, screen })
        } catch (e) {
          reject(e)
        } finally {
          addon.dispose()
        }
      })
    })
  }
  mirrorSize(cols: number, rows: number) {
    if (this.detached && !this.closed) {
      this.flushOutput()
      this.term?.resize(cols, rows)
    }
  }
  dispose() {
    this.closed = true
    this.cancelCapture?.()
    clearTimeout(this.heldTimer)
    this.held.length = 0
    this.heldBytes = 0
    clearTimeout(this.retryTimer)
    this.drained?.()
    this.observer?.disconnect()
    cancelAnimationFrame(this.nextFit)
    clearTimeout(this.selectTimer)
    this.colors?.dispose()
    this.term?.dispose()
    this.view.remove()
    if (this.state !== 'ended') void call('close', { id: this.id }).catch((e) => toast(e, true))
  }
}
