import { call, bytes, errText } from './api.ts'
import { $, $$, esc, action, tool, attempt, icon, confirmBox, toast } from './ui.ts'
type Update = {
  checked: number
  track: string
  arch: string
  portable: boolean
  latest: string
  message: string
  available: boolean
  size: number
  ready: boolean
  error: boolean
  busy: boolean
  received: number
}
type Point = { id: string; reason: string; created: number; hosts: number }
const date = (n: number) => new Date(n).toLocaleString('zh-CN', { hour12: false })
let dailyTimer = 0,
  notified = ''
export function scheduleUpdates(enabled: boolean) {
  clearInterval(dailyTimer)
  if (!enabled) return
  const tick = async () => {
    try {
      const v = await call<Update>('dailyUpdate')
      if (v.available && !v.ready && v.latest !== notified) {
        toast('Windows ' + v.latest + ' 可用，进入「设置 → 关于」查看更新')
        notified = v.latest
      }
    } catch {
      /* A scheduled reminder never disrupts an active terminal. */
    }
  }
  void tick()
  dailyTimer = window.setInterval(() => void tick(), 60 * 60 * 1000)
}
export function updatePanel(pane: HTMLElement, flush: () => Promise<void>) {
  const track = $<HTMLSelectElement>('[name=updateTrack]', pane)
  const check = $<HTMLButtonElement>('[data-action=checkUpdate]', pane)
  const label = $('[data-update-message]', pane)
  const hint = $('[data-update-meta]', pane)
  const row = $('[data-package]', pane)
  let timer = 0,
    revision = 0
  const draw = (v: Update) => {
    if (!row.isConnected) return
    clearTimeout(timer)
    const same = track.value === v.track
    check.disabled = v.busy
    track.disabled = v.busy
    const progress = same && v.busy && v.size && v.received
    label.classList.toggle('red', !!(same && v.error && !v.busy))
    label.textContent = v.busy
      ? progress
        ? '正在下载并校验…'
        : '正在连接 GitHub…'
      : same && v.message
        ? v.message
        : '查询 Windows 新版本'
    hint.textContent = `Windows ${v.arch} · ${v.portable ? '便携版' : '安装版'}${same && v.checked ? '　上次检查 ' + date(v.checked) : ''}`
    row.replaceChildren()
    if (v.busy) {
      if (progress)
        row.innerHTML = `<progress value="${v.received}" max="${v.size}"></progress><small>${bytes(v.received)} / ${bytes(v.size)}</small>`
      timer = window.setTimeout(() => void state(), 450)
    } else if (same && v.available) {
      row.innerHTML = v.ready
        ? `${action('showUpdate', 'open', '打开所在文件夹', 'secondary')}${v.portable ? '<small>退出后请解压到新文件夹</small>' : action('installUpdate', 'up', '退出并安装', 'primary')}`
        : action('downloadUpdate', 'down', '下载 ' + bytes(v.size), 'primary')
      for (const btn of $$<HTMLButtonElement>('button', row)) {
        btn.onclick = () =>
          void attempt(async () => {
            const op = btn.dataset.action!
            if (op === 'downloadUpdate') {
              if (
                !(await confirmBox(
                  '下载 Windows ' + v.latest + '？',
                  '将从项目 GitHub 下载并核对 SHA-256，然后创建加密恢复点。不会自动退出或替换程序。',
                  '下载',
                ))
              )
                return
              await flush()
              await run(op, v.latest)
            } else {
              if (op === 'installUpdate') await flush()
              await call(op, { id: v.latest }).catch(async (e) => {
                await state()
                throw e
              })
            }
          })
      }
    }
  }
  const state = async () => {
    const id = ++revision
    try {
      const v = await call<Update>('updateState')
      if (id === revision) draw(v)
    } catch (e) {
      label.textContent = errText(e)
    }
  }
  const run = async (op: string, id = '') => {
    revision++
    check.disabled = true
    track.disabled = true
    label.textContent = id ? '正在准备下载…' : '正在连接 GitHub…'
    row.replaceChildren()
    timer = window.setTimeout(() => void state(), 450)
    try {
      await call(op, { id, kind: track.value })
    } finally {
      clearTimeout(timer)
      await state()
    }
  }
  track.onchange = () => void state()
  check.onclick = () => void attempt(() => run('checkUpdate'))
  void state()
}

export function recoveryPanel(
  pane: HTMLElement,
  dirty: () => boolean,
  flush: () => Promise<void>,
  exit: () => void,
) {
  pane.insertAdjacentHTML(
    'beforeend',
    `<div class="card">
 <h3>本机恢复点</h3>
 <p>保存会话、密码、主机指纹、密钥路径、设置、当前背景及工作区布局。私钥文件和日志单独保留。仅当前 Windows 账号可还原。</p>
 <div class="point-actions">${action('makePoint', 'plus', '创建恢复点', 'secondary')}${action('listPoints', 'history', '查看恢复点', 'secondary')}</div>
 <div data-point-list></div></div>`,
  )
  const area = $('[data-point-list]', pane)
  const ensureSaved = () => {
    if (dirty()) throw Error('请先保存或放弃设置修改')
  }
  const show = async () => {
    area.textContent = '正在读取…'
    const points = await call<Point[]>('points')
    if (!points.length) {
      area.innerHTML = '<p>还没有本机恢复点。</p>'
      return
    }
    area.innerHTML = points
      .map(
        (p, i) =>
          `<div class="point-row" data-point="${i}"><span>${esc(p.reason)}<small>${date(p.created)} · ${p.hosts} 台服务器</small></span>${action('restorePoint', 'reset', '恢复', 'secondary')}${tool('deletePoint', 'trash', '删除这个恢复点')}</div>`,
      )
      .join('')
    area.onclick = (e) => {
      const b = (e.target as HTMLElement).closest<HTMLButtonElement>('button')
      if (!b) return
      const p = points[Number(b.closest<HTMLElement>('[data-point]')!.dataset.point)]
      void attempt(async () => {
        if (b.dataset.action === 'deletePoint') {
          if (
            await confirmBox(
              '删除恢复点？',
              date(p.created) + ' 的恢复点将被永久移除，当前资料不受影响。',
              '删除',
              true,
            )
          ) {
            await call('deletePoint', { id: p.id })
            await show()
          }
          return
        }
        ensureSaved()
        if (
          !(await confirmBox(
            '恢复本机资料并退出？',
            `将用 ${date(p.created)} 的恢复点替换当前资料。请先关闭连接。还原前会再备份一次当前资料，重新打开应用后生效。`,
            '恢复并退出',
            true,
          ))
        )
          return
        await flush()
        await call('restorePoint', { id: p.id })
        exit()
      })
    }
  }
  $('[data-action=listPoints]', pane).onclick = () => void attempt(show)
  const create = $<HTMLButtonElement>('[data-action=makePoint]', pane)
  create.onclick = () =>
    void attempt(async () => {
      ensureSaved()
      create.disabled = true
      try {
        await flush()
        await call('createPoint')
        toast('本机恢复点已创建并校验')
        await show()
      } finally {
        create.disabled = false
      }
    })
}
