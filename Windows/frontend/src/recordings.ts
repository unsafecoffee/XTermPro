import { Terminal } from '@xterm/xterm'
import { call, bytes, errText } from './api.ts'
import { $, esc, action, tool, icon, modal, attempt, confirmBox } from './ui.ts'
import { termTheme } from './terminal.ts'

type Clip = { id: string; server: string; started: number; size: number; hit?: number }
type Recorded = { ms: number; cols: number; rows: number; data: string }
type ClipPage = { clips: Clip[]; enabled: boolean; total: number; size: number; warning: string }
const date = (ms: number) => new Date(ms).toLocaleString('zh-CN', { hour12: false })
const stamp = (ms: number) => {
  const sec = Math.floor(ms / 1000)
  return [Math.floor(sec / 3600), Math.floor(sec / 60) % 60, sec % 60]
    .map((v) => String(v).padStart(2, '0'))
    .join(':')
}
async function playback(clip: Clip, hasSearch: boolean) {
  const frames = await call<Recorded[]>('replay', { id: clip.id })
  if (!frames.length) throw Error('记录中没有输出')
  const last = Math.max(frames.at(-1)!.ms, 1000)
  let timer = 0,
    term: Terminal | undefined,
    disposed = false
  try {
    await modal({
      title: '回放 · ' + clip.server,
      icon: 'history',
      width: 1120,
      only: true,
      accept: '关闭',
      body: `<div class="play-info"><span>${date(clip.started)}</span><span>只读回放 · 不会向服务器发送任何内容</span></div>
  <div class="movie-host"></div>
  <div class="play-controls">${tool('playPause', 'play', '播放或暂停', 'secondary')}${tool('replayStart', 'reset', '从头播放')}
  <input type="range" min="0" max="${last}" step="1" value="0" aria-label="回放进度"><small></small>
  <select aria-label="播放速度">${[0.5, 1, 2, 4, 8, 16].map((v) => `<option value="${v}" ${v === 1 ? 'selected' : ''}>${v}×</option>`).join('')}</select></div>`,
      init: (f) => {
        const mount = $('.movie-host', f)
        const slider = $<HTMLInputElement>('[type=range]', f)
        const label = $('small', f)
        const speed = $<HTMLSelectElement>('select', f)
        const play = $('[data-action=playPause]', f)
        let playing = false,
          clock = 0,
          tick = 0,
          index = 0,
          writing = false,
          seekTo: number | undefined
        const create = () => {
          term?.dispose()
          mount.replaceChildren()
          term = new Terminal({
            disableStdin: true,
            scrollback: 5000,
            cols: frames[0].cols,
            rows: frames[0].rows,
            fontFamily: 'Cascadia Mono, Consolas, monospace',
            fontSize: 13,
            theme: { ...termTheme(false), background: '#0d1826' },
            linkHandler: { activate: () => {} },
          })
          term.open(mount)
          // Playback is display-only. Never relay replies, links, title changes or clipboard requests.
          for (const code of [0, 2, 8, 52]) term.parser.registerOscHandler(code, () => true)
          index = 0
        }
        const show = () => {
          slider.value = String(Math.round(clock))
          label.textContent = stamp(clock) + ' / ' + stamp(last)
        }
        const setPlaying = (v: boolean) => {
          playing = v
          tick = performance.now()
          play.innerHTML = icon(v ? 'pause' : 'play')
          clearInterval(timer)
          if (v) timer = window.setInterval(advance, 45)
        }
        const render = () => {
          if (disposed || writing) return
          if (seekTo !== undefined) {
            clock = seekTo
            seekTo = undefined
            if (index && frames[index - 1].ms > clock) create()
            show()
          }
          if (index >= frames.length || frames[index].ms > clock || !term) return
          const first = frames[index]
          if (term.cols !== first.cols || term.rows !== first.rows) term.resize(first.cols, first.rows)
          let parts: string[] = []
          let length = 0
          while (index < frames.length && frames[index].ms <= clock && length < 128 * 1024) {
            const m = frames[index]
            if (m.rows !== first.rows || m.cols !== first.cols) break
            const raw = atob(m.data)
            parts.push(raw)
            length += raw.length
            index++
          }
          const raw = parts.join('')
          const data = new Uint8Array(raw.length)
          for (let i = 0; i < data.length; i++) data[i] = raw.charCodeAt(i)
          writing = true
          term.write(data, () => {
            writing = false
            render()
          })
        }
        const advance = () => {
          if (disposed || !playing) return
          const now = performance.now()
          clock = Math.min(last, clock + (now - tick) * Number(speed.value))
          tick = now
          show()
          render()
          if (clock >= last) setPlaying(false)
        }
        play.onclick = () => {
          if (!playing && clock >= last) seekTo = 0
          setPlaying(!playing)
          render()
        }
        $('[data-action=replayStart]', f).onclick = () => {
          seekTo = 0
          setPlaying(true)
          render()
        }
        slider.oninput = () => {
          setPlaying(false)
          label.textContent = stamp(Number(slider.value)) + ' / ' + stamp(last)
        }
        slider.onchange = () => {
          seekTo = Number(slider.value)
          render()
        }
        create()
        clock = clip.hit || 0
        setPlaying(!hasSearch)
        show()
        render()
      },
    })
  } finally {
    disposed = true
    clearInterval(timer)
    term?.dispose()
  }
}

export function recordings(page: HTMLElement, live: () => void, preferences: () => void) {
  page.innerHTML = `<div class="page-head"><h2>历史日志</h2>${action('live', 'logs', '当前缓冲区')}<span class="stretch"></span>${action('logSettings', 'sliders', '记录设置', 'secondary')}</div>
 <form class="archive-search"><input name="name" type="search" aria-label="会话或服务器" placeholder="会话、服务器或账号">
 <input name="day" type="date" aria-label="日志日期">
 <input name="text" type="search" aria-label="日志关键词" placeholder="输出中的关键词">
 <button type="submit" class="primary">${icon('search')}查询</button>${tool('reset', 'reset', '重置筛选')}</form>
 <div class="archive-list"></div>
 <div class="archive-status"><span></span><span class="stretch"></span>${tool('prev', 'left', '上一页')}<small></small>${tool('next', 'right', '下一页')}</div>`
  const list = $('.archive-list', page)
  const form = $<HTMLFormElement>('form', page)
  const status = $('.archive-status', page)
  const prev = $<HTMLButtonElement>('[data-action=prev]', status)
  const next = $<HTMLButtonElement>('[data-action=next]', status)
  const submit = $<HTMLButtonElement>('button[type=submit]', form)
  let offset = 0,
    query = { name: '', text: '', dir: '' }
  const load = async () => {
    if (submit.disabled) return
    submit.disabled = true
    prev.disabled = next.disabled = true
    list.innerHTML = '<div class="loading">正在读取本机日志…</div>'
    try {
      const value = await call<ClipPage>('recordings', { ...query, rows: offset })
      if (!list.isConnected) return
      const notes = value.warning || (value.enabled ? '正在记录终端输出' : '自动记录已关闭')
      $('span', status).textContent = `${notes}　·　共 ${value.total} 条　·　日志占用 ${bytes(value.size)}`
      $('small', status).textContent = `${1 + offset / 50} / ${Math.max(1, Math.ceil(value.total / 50))}`
      prev.disabled = !offset
      next.disabled = offset + 50 >= value.total
      list.innerHTML = value.clips.length
        ? value.clips
            .map(
              (clip, i) => `<div class="clip-row" data-clip="${i}">
      ${icon('log')}<div><strong>${esc(clip.server)}</strong><small>${date(clip.started)} · ${bytes(clip.size)}${query.text ? ' · 匹配于 ' + stamp(clip.hit || 0) : ''}</small></div>
      ${action('replay', 'play', '回放', 'secondary')}${tool('remove', 'trash', '删除此段记录')}</div>`,
            )
            .join('')
        : `<div class="center-empty">${icon('log')}<h2>${value.enabled || value.size ? '没有匹配的记录' : '尚未保存历史日志'}</h2><p>${value.enabled ? '尝试调整筛选条件，或在终端产生输出后刷新。' : '可在「记录设置」中开启自动记录，保留以后的终端输出。'}</p></div>`
      list.onclick = (e) => {
        const b = (e.target as HTMLElement).closest<HTMLElement>('button[data-action]')
        if (!b) return
        const c = value.clips[Number(b.closest<HTMLElement>('[data-clip]')!.dataset.clip)]
        void attempt(async () => {
          if (b.dataset.action === 'replay') await playback(c, !!query.text)
          else if (
            await confirmBox(
              '删除这段日志？',
              c.server + ' · ' + date(c.started) + '\n删除后无法恢复，活动会话不会断开。',
              '删除',
              true,
            )
          ) {
            await call('removeRecording', { id: c.id })
            if (offset && value.clips.length === 1) offset -= 50
            await load()
          }
        })
      }
    } catch (e) {
      list.textContent = errText(e)
    } finally {
      submit.disabled = false
    }
  }
  form.onsubmit = (e) => {
    e.preventDefault()
    if (submit.disabled) return
    const data = new FormData(form)
    query = {
      name: String(data.get('name') || ''),
      dir: String(data.get('day') || ''),
      text: String(data.get('text') || ''),
    }
    offset = 0
    void load()
  }
  $('[data-action=reset]', form).onclick = () => {
    form.reset()
    form.requestSubmit()
  }
  prev.onclick = () => {
    offset -= 50
    void load()
  }
  next.onclick = () => {
    offset += 50
    void load()
  }
  $('[data-action=live]', page).onclick = live
  $('[data-action=logSettings]', page).onclick = preferences
  void load()
}
