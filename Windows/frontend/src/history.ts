import type { Host } from './api.ts'

// Session-only, scoped to the actual user and endpoint, including quick connects.
// A different account on the same machine must not inherit command suggestions.
export function historyKey(host: Host, shell?: string) {
  return host.protocol === 'local'
    ? JSON.stringify(['local', shell])
    : JSON.stringify([host.protocol, host.host.toLowerCase(), host.port, host.user])
}

type Line = { text: string; caret: number }
type Browse = {
  key: string
  draft: Line
  prefix: string | null
  items: string[]
  position: number
  shown: Line
}

export class CommandHistory {
  private entries: { key: string; text: string }[] = []
  private cursor?: Browse

  // Called after a successful send from the composer, never for raw terminal
  // input or authentication responses. A leading space explicitly opts out.
  record(key: string, text: string) {
    if (
      !text ||
      text.length > 2048 ||
      /^\s|[\u0000-\u001f\u007f\u0085\u2028\u2029]/u.test(text) ||
      /(?:pass(?:word|wd|phrase)?|secret|token|api[_-]?key|authorization|private[ _-]?key)\b|(?:密码|口令)|:\/\/\S+:\S+@/i.test(
        text,
      )
    )
      return
    const old = this.entries.findIndex((e) => e.key === key && e.text === text)
    if (old >= 0) this.entries.splice(old, 1)
    this.entries.unshift({ key, text })
    if (this.entries.length > 1000) this.entries.pop()
  }

  reset() {
    this.cursor = undefined
  }

  discard() {
    this.entries.length = 0
    this.reset()
  }

  cancel() {
    const draft = this.cursor?.draft
    this.reset()
    return draft
  }

  move(key: string, draft: Line, older: boolean, byPrefix: boolean): Line | undefined {
    if (/[\r\n\u0085\u2028\u2029]/.test(draft.text)) return
    let cur = this.cursor
    if (
      !cur ||
      cur.key !== key ||
      cur.shown.text !== draft.text ||
      cur.shown.caret !== draft.caret ||
      byPrefix !== (cur.prefix !== null)
    ) {
      this.reset()
      if (!older) return
      const prefix = byPrefix ? draft.text.slice(0, draft.caret) : null
      const items = this.entries
        .filter((e) => e.key === key && e.text !== draft.text && e.text.startsWith(prefix ?? ''))
        .map((e) => e.text)
      if (!items.length) return
      this.cursor = cur = { key, draft, prefix, items, position: -1, shown: draft }
    }
    const index = cur.position + (older ? 1 : -1)
    if (index < 0) return this.cancel()
    if (index >= cur.items.length) return
    cur.position = index
    const text = cur.items[index]
    cur.shown = { text, caret: cur.prefix?.length ?? text.length }
    return cur.shown
  }
}
