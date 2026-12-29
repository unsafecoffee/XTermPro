import { call, errText } from './api.ts'
import type { Tab } from './terminal.ts'
import { $, $$, action, esc, tool, field, textField, selected, modal, note, confirmBox } from './ui.ts'
import { peer } from './transfers.ts'

type Forward = {
  id: string
  name: string
  peer: string
  kind: 'local' | 'remote' | 'dynamic'
  port: number
  target: string
  to: number
  session?: string
}
const names = { local: '本地转发', remote: '远程转发', dynamic: '动态 SOCKS5' }
const hints = {
  local: '从本机 127.0.0.1 的监听端口，经 SSH 访问目标地址。目标地址由服务器解析。',
  remote: '请求 SSH 服务器在 127.0.0.1 监听，转到本机可访问的目标。实际监听范围由服务器策略决定。',
  dynamic: '在本机 127.0.0.1 开启 SOCKS5，仅支持 TCP 连接。其他本地程序也可使用此端口。',
}
async function edit(session: string, item?: Forward) {
  const input = 'type="number" min="1" max="65535" required'
  return modal({
    title: item ? '编辑端口转发' : '新建端口转发',
    icon: 'connect',
    width: 540,
    accept: '保存配置',
    body: `<div class="form-grid">
  ${field('名称', textField(item?.name || '', 'label', '例如 监控面板', 'autofocus required maxlength="64"'), true)}
  ${field(
    '方式',
    `<select name="kind">${Object.entries(names)
      .map(([v, n]) => `<option value="${v}" ${selected(v === item?.kind)}>${n}</option>`)
      .join('')}</select>`,
  )}
  ${field('监听端口', textField(String(item?.port || ''), 'port', '1 – 65535', input))}
  ${field('目标主机', textField(item?.target || '127.0.0.1', 'target', '', 'required'))}
  ${field('目标端口', textField(String(item?.to || ''), 'to', '1 – 65535', input))}
  <div class="wide">${note('')}</div></div>`,
    init: (f) => {
      const kind = $<HTMLSelectElement>('[name=kind]', f)
      const update = () => {
        for (const i of $$<HTMLInputElement>('[name=target],[name=to]', f))
          i.closest('label')!.hidden = i.disabled = kind.value === 'dynamic'
        $('.note span', f).textContent = hints[kind.value as Forward['kind']]
      }
      kind.onchange = update
      update()
    },
    save: async (f) => {
      const data = new FormData(f)
      await call('saveForward', {
        id: session,
        forward: {
          id: item?.id || '',
          name: data.get('label'),
          kind: data.get('kind'),
          port: Number(data.get('port')),
          target: data.get('target') || '',
          to: Number(data.get('to')),
        },
      })
    },
  })
}
export async function forwards(list: () => Tab[], current?: Tab) {
  const tabs = () => list().filter((t) => t.host.protocol === 'ssh' && t.state === 'ready')
  let items = await call<Forward[]>('forwards')
  let session: string = current && tabs().includes(current) ? current.id : tabs()[0]?.id || ''
  await modal({
    title: 'SSH 端口转发',
    icon: 'connect',
    width: 670,
    only: true,
    accept: '完成',
    body: `<div class="forward-pick"><select aria-label="转发会话"></select>${action('newForward', 'plus', '新建转发', 'secondary')}</div>
   <div class="preset-list" id="forwardList"></div>${note('只使用已连接的 SSH 会话。配置不会自动启动，关闭对应标签后停止转发。')}`,
    init: (f) => {
      const root = $('#forwardList', f),
        pick = $<HTMLSelectElement>('select', f)
      const add = $<HTMLButtonElement>('[data-action=newForward]', f)
      const error = $('.form-error', f)
      const render = () => {
        const all = tabs()
        if (!all.some((t) => t.id === session)) session = all[0]?.id || ''
        pick.innerHTML =
          all
            .map(
              (t, i) =>
                `<option value="${esc(t.id)}" ${selected(session === t.id)}>${i + 1}. ${esc(t.title + ' · ' + t.description)}</option>`,
            )
            .join('') || '<option>请先连接 SSH 服务器</option>'
        pick.disabled = add.disabled = !all.length
        const selectedTab = all.find((t) => t.id === session)
        root.innerHTML =
          items
            .map((item, i) => {
              const connected = selectedTab && peer(selectedTab) === item.peer
              const dest = item.kind === 'dynamic' ? 'SOCKS5' : item.target + ':' + item.to
              return `<div data-forward="${i}"><span title="${esc(item.peer)}"><i class="dot ${item.session ? 'live' : ''}"></i>${esc(item.name)} · ${names[item.kind]}
       <small>${esc(item.peer)}</small><small>127.0.0.1:${item.port} → ${esc(dest)}</small></span>
       ${item.session ? action('stopForward', 'square', '停止', 'tint') : connected ? action('startForward', 'play', '启动', 'tint') + tool('editForward', 'edit', '编辑配置') : '<small>选择对应会话</small>'}
       ${item.session ? '' : tool('deleteForward', 'trash', '删除配置')}</div>`
            })
            .join('') || '<p>还没有保存的转发配置</p>'
      }
      let busy = false
      const run = async (task: () => Promise<unknown>) => {
        if (busy) return
        busy = true
        error.hidden = true
        root.inert = true
        try {
          await task()
        } catch (e) {
          error.textContent = errText(e)
          error.hidden = false
        } finally {
          root.inert = false
          busy = false
          items = await call<Forward[]>('forwards').catch(() => items)
          render()
        }
      }
      pick.onchange = () => {
        session = pick.value
        render()
      }
      add.onclick = () => void run(() => edit(session))
      root.onclick = (e) => {
        const b = (e.target as Element).closest<HTMLElement>('[data-action]')
        const item = items[Number(b?.closest<HTMLElement>('[data-forward]')?.dataset.forward)]
        if (!item || !b) return
        const op = b.dataset.action!
        void run(async () => {
          if (op === 'editForward') return edit(session, item)
          if (op === 'deleteForward' && !(await confirmBox('删除转发配置？', item.name, '删除', true))) return
          await call(op, { id: session, name: item.id })
        })
      }
      render()
      const timer = setInterval(async () => {
        if (!f.isConnected || busy) return
        const latest = await call<Forward[]>('forwards').catch(() => items)
        if (
          !busy &&
          (JSON.stringify(latest) !== JSON.stringify(items) ||
            (!tabs().some((t) => t.id === session) && !!session) ||
            (!session && tabs().length))
        ) {
          items = latest
          render()
        }
      }, 2000)
      f.closest('dialog')!.addEventListener('close', () => clearInterval(timer), { once: true })
    },
  })
}
