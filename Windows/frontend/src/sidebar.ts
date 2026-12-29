import { $ } from './ui.ts'

// A narrow window borrows the space above the terminal. Only an explicit
// choice to dock on a wide screen should affect the next wide window.
export class SessionSidebar {
  private readonly wide = matchMedia('(min-width: 920px)')
  private readonly toggle = $('#toggleSidebar')
  private readonly panel = $('#sidebar')
  private docked = false
  private open = false

  constructor(private returnFocus: () => void, private reveal: () => void) {
    const root = document.documentElement
    const grip = $('#sideGrip')
    try {
      this.docked = localStorage.getItem('sidebar.docked') === 'true'
      const width = Number(localStorage.getItem('sidebar.width'))
      if (Number.isInteger(width) && width >= 185 && width <= 640)
        root.style.setProperty('--side', width + 'px')
    } catch { /* A restricted WebView can use the defaults. */ }

    const layout = () => {
      const focused = this.panel.contains(document.activeElement)
      root.classList.toggle('floating-sidebar', !this.wide.matches)
      this.display(this.wide.matches && this.docked)
      if (focused && !this.open) this.returnFocus()
    }
    layout()
    this.wide.addEventListener('change', layout)
    this.toggle.onclick = () => {
      this.display(!this.open)
      if (this.wide.matches) {
        this.docked = this.open
        this.remember('sidebar.docked', String(this.docked))
      }
      if (this.open) $<HTMLInputElement>('#query').select()
      else this.returnFocus()
    }
    document.addEventListener('pointerdown', (event) => {
      if (!this.open || this.wide.matches) return
      if (!(event.target as Element).closest('#sidebar, #toggleSidebar, dialog, .popup')) this.dismiss()
    }, true)
    this.panel.addEventListener('keydown', (event) => {
      if (event.key !== 'Escape' || event.isComposing || this.wide.matches) return
      event.preventDefault()
      this.dismiss()
      this.returnFocus()
    })
    grip.onpointerdown = (event) => {
      if (event.button !== 0) return
      event.preventDefault()
      grip.setPointerCapture(event.pointerId)
      grip.onpointermove = (e) => {
        const width = Math.round(Math.min(innerWidth * 0.36, innerWidth - 641, 640, Math.max(185, e.clientX)))
        root.style.setProperty('--side', width + 'px')
      }
      grip.onlostpointercapture = () => {
        grip.onpointermove = null
        this.remember('sidebar.width', root.style.getPropertyValue('--side').replace('px', ''))
      }
    }
    grip.ondblclick = () => {
      root.style.removeProperty('--side')
      this.remember('sidebar.width', '')
    }
  }
  show() {
    if (!this.open) this.toggle.click()
    else $<HTMLInputElement>('#query').select()
  }
  dismiss() {
    if (!this.wide.matches && this.open) this.display(false)
  }
  private display(show: boolean) {
    this.open = show
    document.documentElement.classList.toggle('collapsed', !show)
    this.toggle.setAttribute('aria-expanded', String(show))
    this.toggle.title = show ? '收起会话栏' : '展开会话栏'
    if (show) this.reveal()
  }
  private remember(key: string, value: string) {
    try {
      localStorage.setItem(key, value)
    } catch { /* Keep the in-memory choice if storage is disabled. */ }
  }
}
