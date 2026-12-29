import { type Raw, type Key, type Sample, measure, thresholds, assess, labels } from './metrics.ts'
import { bytes, call, errText, type Settings } from './api.ts'
import { $, esc, icon, tool, toast } from './ui.ts'
import type { Tab } from './terminal.ts'

type Peer = { tab: Tab; raw?: Raw; log: Sample[]; high: Set<Key>; error?: string; at?: number }
type Hooks = {
  settings: () => Settings
  tabs: () => Tab[]
  open: () => void
  configure: () => void
  current: () => Tab | undefined
}
const key = (t: Tab) => JSON.stringify([t.host.host.toLowerCase(), t.host.port])
const pct = (v: number) => (Number.isFinite(v) ? v.toFixed(1) + '%' : '—')
const rate = (v: number) => (Number.isFinite(v) ? bytes(Math.round(v)) + '/s' : '—')
function chart(log: Sample[], fields: (keyof Sample)[], scale = 100) {
  const max = scale || Math.max(1, ...log.flatMap((s) => fields.map((k) => s[k])).filter(Number.isFinite))
  return `<svg class="trend" viewBox="0 0 300 58" preserveAspectRatio="none" aria-hidden="true">
 <path d="M0 12H300M0 32H300M0 52H300" stroke="var(--line)" stroke-width="1"/>
 ${fields
   .map((field, j) => {
     const color = j ? 'var(--amber)' : 'var(--brand)'
     let d = '',
       tail = '',
       valid = false
     log.forEach((sample, i) => {
       const v = sample[field]
       if (!Number.isFinite(v)) {
         valid = false
         return
       }
       const x = (2 + (296 * i) / Math.max(12, log.length - 1)).toFixed(1)
       const y = (52 - (46 * v) / max).toFixed(1)
       d += (valid ? 'L' : 'M') + x + ' ' + y
       valid = true
       tail = `<circle cx="${x}" cy="${y}" r="2.3" fill="${color}"/>`
     })
     return `<path d="${d}" fill="none" stroke="${color}" stroke-width="2" vector-effect="non-scaling-stroke" stroke-linecap="round" stroke-linejoin="round"/>${tail}`
   })
   .join('')}</svg>`
}

export class Monitor {
  private page = $('#monitor')
  private front = false
  private peers = new Map<string, Peer>()
  private selected = ''
  private timer = 0
  private busy = false
  private again = false
  private active = false
  private warm = false
  private interval = 0
  constructor(private api: Hooks) {
    document.addEventListener('visibilitychange', () => this.refresh())
  }
  show(front: boolean) {
    this.front = front
    if (front) {
      const t = this.api.current()
      if (t?.host.protocol === 'ssh') this.selected = key(t)
    }
    this.refresh()
  }
  refresh(force = false) {
    const s = this.api.settings()
    const unique = new Map<string, Tab>()
    for (const t of this.api.tabs())
      if (t.host.protocol === 'ssh' && t.state === 'ready' && !unique.has(key(t))) unique.set(key(t), t)
    let changed = false
    for (const k of this.peers.keys())
      if (!unique.has(k)) {
        this.peers.delete(k)
        changed = true
      }
    for (const [k, t] of unique) {
      const p = this.peers.get(k)
      if (p) p.tab = t
      else {
        this.peers.set(k, { tab: t, log: [], high: new Set() })
        changed = true
        this.warm = true
      }
    }
    if (!this.peers.has(this.selected)) this.selected = this.peers.keys().next().value || ''
    const on = ((this.front && !document.hidden) || !!s.monitorBackground) && !!this.peers.size
    if (this.front) this.render()
    if (!on) {
      clearTimeout(this.timer)
      this.timer = 0
      this.active = false
      this.again = false
      return
    }
    const interval = s.monitorEvery || 5
    if (!this.active || changed || force || interval !== this.interval) {
      this.interval = interval
      this.active = true
      this.queue(90)
    }
  }
  private queue(ms: number) {
    clearTimeout(this.timer)
    this.timer = window.setTimeout(() => void this.tick(), ms)
  }
  private async tick() {
    if (!this.active) return
    if (this.busy) {
      this.again = true
      return
    }
    this.busy = true
    const pending = [...this.peers.entries()]
    const alerts: string[] = []
    const worker = async () => {
      while (this.active && pending.length) {
        const [id, p] = pending.shift()!
        if (this.peers.get(id) !== p) continue
        const t = p.tab
        try {
          const data = await call<Raw>('stats', { id: t.id })
          if (!this.active || this.peers.get(id) !== p || p.tab !== t) continue
          const sample = measure(data, p.raw)
          p.at = Date.now()
          p.error = ''
          p.raw = data
          p.log.push(sample)
          if (p.log.length > 60) p.log.shift()
          const items = assess(sample, thresholds(this.api.settings()), p.high)
          if (items.length) alerts.push(t.title.slice(0, 36) + ' · ' + items.join('，'))
        } catch (e) {
          if (this.peers.get(id) === p) p.error = errText(e)
        }
        if (this.front && this.peers.size > 4 && id === this.selected) this.render()
      }
    }
    try {
      await Promise.all(Array.from({ length: Math.min(4, pending.length) }, worker))
      if (!this.active) return
      if (this.front) this.render()
      if (alerts.length && this.api.settings().monitorNotify) {
        const text = alerts[0] + (alerts.length > 1 ? ' 等 ' + alerts.length + ' 台' : '')
        toast(text, true)
        await call('alert', { text }).catch(() => toast('Windows 通知暂不可用', true))
      }
    } finally {
      this.busy = false
      if (this.active)
        this.queue(this.again ? 100 : this.warm ? 1180 : (this.api.settings().monitorEvery || 5) * 1000)
      this.warm = this.again = false
    }
  }
  private render() {
    const page = this.page,
      s = this.api.settings()
    const p = this.peers.get(this.selected)
    if (!p) {
      page.innerHTML = `<div class="center-empty">${icon('activity')}<h2>服务器监控</h2><p>连接 Linux SSH 服务器后，这里会显示实时资源占用。</p><button class="primary">新建会话</button></div>`
      $('button', page).onclick = this.api.open
      return
    }
    const entries = [...this.peers.entries()]
    const scrolled = $('.machine-list', page)?.scrollTop || 0
    const top = page.scrollTop
    const v = p.log.at(-1)
    const detail = (k: Key) => {
      const a = p.raw?.[k.toUpperCase()]
      if (k === 'cpu') return '负载  ' + (p.raw?.LOAD || []).join('  ')
      return a?.length === 2 ? bytes(a[1] * 1024) + ' / ' + bytes(a[0] * 1024) : '暂无数据'
    }
    const metric = (k: Key) =>
      `<div class="metric card ${p.high.has(k) ? 'exceeded' : ''}">${icon(k === 'mem' ? 'ram' : k)} ${labels[k]} 使用率<strong>${pct(v![k])}</strong>${chart(p.log, [k])}<small>${esc(detail(k))}</small></div>`
    const rows = entries.map(([id, server], idx) => {
      const last = server.log.at(-1)
      return `<button data-peer="${idx}" class="monitor-row ${id === this.selected ? 'selected' : ''}">
      <span title="${esc(server.tab.description)}"><i class="dot ${server.error ? '' : 'live'}"></i>${esc(server.tab.title)}</span>
      ${(['cpu', 'mem', 'disk'] as const).map((k) => `<span class="${server.high.has(k) ? 'red' : ''}">${server.error ? '—' : last ? pct(last[k]) : '…'}</span>`).join('')}
      <span>${server.error ? '采样失败' : last ? rate(last.rx) : '…'}</span><span>${last && !server.error ? rate(last.tx) : '—'}</span></button>`
    })
    page.innerHTML = `<div class="page-head"><h2>服务器监控</h2><em>${entries.length} 台</em><span class="stretch"></span><small>每 ${s.monitorEvery || 5} 秒 · ${s.monitorBackground ? '允许后台采样' : '仅本页采样'}</small>${tool('refresh', 'refresh', '立即刷新')}${tool('configure', 'settings', '监控与告警')}</div>
   <div class="machine-list"><div class="monitor-row head"><span>服务器</span><span>CPU</span><span>内存</span><span>系统盘</span><span>接收 ↓</span><span>发送 ↑</span></div>${rows.join('')}</div>
   <div class="monitor-detail"><b>${esc(p.tab.title)}</b><span>${p.at ? '更新于 ' + new Date(p.at).toLocaleTimeString('zh-CN') : '正在读取指标…'}</span><span class="stretch"></span><span>最近 ${p.log.length} 次采样</span></div>
   ${p.error ? `<div class="red">${esc(p.error)}</div>` : ''}
   ${
     v
       ? `<div class="trends">${metric('cpu')}${metric('mem')}${metric('disk')}<div class="card metric net">${icon('world')} 网络速率<strong>${rate(v.rx)}</strong>
    ${chart(p.log, ['rx', 'tx'], 0)}<small>↓ 接收　<span>↑ ${rate(v.tx)}</span></small></div></div>`
       : ''
   }
   ${p.high.size ? `<div class="alert-note">${icon('alert')} ${[...p.high].map((k) => labels[k]).join('、')} 达到告警阈值</div>` : ''}`
    $('.machine-list', page).scrollTop = scrolled
    page.scrollTop = top
    $('[data-action=refresh]', page).onclick = () => this.queue(0)
    $('[data-action=configure]', page).onclick = this.api.configure
    $('.machine-list', page).onclick = (e) => {
      const el = (e.target as Element).closest<HTMLElement>('[data-peer]')
      if (el) {
        this.selected = entries[Number(el.dataset.peer)][0]
        this.render()
      }
    }
  }
}
