import { call, type Connect, type Host } from './api.ts'
import { $, attempt, confirmBox, esc, modal, note, textField, tool, toast } from './ui.ts'
import { Layout } from './layout.ts'
import { saveLayout, revive, type SavedLayout } from './workspace.ts'
import type { Desk } from './desk.ts'
import type { Tab } from './terminal.ts'

type Space = { name: string; layout: SavedLayout }
type Hooks = {
  desk: Desk
  hosts: () => Host[]
  before: () => void
  make: (req: Connect, h: Host) => Tab
  wait: (t: Tab, same: boolean) => void
  start: (list: Tab[]) => void
}

export function restoreSpace(api: Hooks, space: Space, connect: boolean) {
  const { desk } = api
  const other = new Set(desk.all)
  const next = new Layout()
  const created: { tab: Tab; same: boolean }[] = []
  const badges = new Map<Tab, Parameters<Tab['restoreBadge']>[0]>()
  const skipped = revive(next, space.layout, api.hosts(), (req, h, same, saved) => {
    const open =
      same &&
      [...other].find(
        (t) =>
          t.state !== 'ended' &&
          (req.local
            ? t.req.local && t.req.shell === req.shell
            : h.id === t.host.id &&
              h.host === t.host.host &&
              h.port === t.host.port &&
              h.protocol === t.host.protocol &&
              t.host.user === h.user &&
              t.host.credential === h.credential),
      )
    if (open) {
      other.delete(open)
      badges.set(open, saved)
      return open.id
    }
    const tab = api.make(req, h)
    badges.set(tab, saved)
    created.push({ tab, same })
    return tab.id
  })
  if (!next.current) throw Error('此工作区中的会话均已删除')
  const keep = [...other].filter((t) => !t.placeholder)
  if (desk.tabs.size - desk.all.length + keep.length + next.tabs.length > 128)
    throw Error('恢复后会超过 128 个标签，请先关闭部分标签')
  for (const [tab, badge] of badges) tab.restoreBadge(badge)
  api.before()
  next.current.tabs.push(...keep.map((t) => t.id))
  for (const t of other)
    if (t.placeholder) {
      t.dispose()
      desk.tabs.delete(t.id)
    }
  const pending: Tab[] = []
  for (const { tab, same } of created) {
    desk.tabs.set(tab.id, tab)
    if (connect && same) pending.push(tab)
    else api.wait(tab, same)
  }
  desk.layout = next
  desk.render()
  api.start(pending)
  toast(
    '已打开「' +
      space.name +
      '」' +
      (skipped ? ' · 已跳过 ' + skipped + ' 个已删除会话' : '') +
      (keep.length ? ' · 保留 ' + keep.length + ' 个其他标签' : ''),
  )
}

export async function spaces(api: Hooks) {
  const desk = api.desk
  let list = await call<Space[]>('spaces')
  const capture = () => {
    const layout = saveLayout(desk.layout, desk.tabs)
    if (!layout.tabs.length) throw Error('请先打开要保存的终端')
    return layout
  }
  let open: Space | undefined
  let connect = false
  await modal({
    title: '工作区',
    icon: 'layers',
    accept: '完成',
    only: true,
    width: 560,
    body: `<div class="space-save">${textField('', 'spaceName', '工作区名称，如 日常巡检', 'maxlength="64"')}<button type="button" class="secondary" id="capture">保存当前布局</button></div>
      <div id="spaceList" class="preset-list"></div>
      <label class="checkbox"><input type="checkbox" name="join">打开时连接未更改的会话</label>
      ${note('默认只恢复布局。匹配的活动会话将继续使用，其他终端保留在当前窗格。不会执行历史命令或恢复同步输入。')}`,
    init: (f, finish) => {
      const name = $<HTMLInputElement>('[name=spaceName]', f)
      const items = $('#spaceList', f)
      const render = () => {
        items.innerHTML =
          list
            .map(
              (
                v,
                i,
              ) => `<div data-space="${i}"><span>${esc(v.name)}<small>${v.layout.tabs.length} 个标签</small></span>
         <button class="tint" type="button" data-action="open">打开</button>
         ${tool('update', 'save', '用当前布局更新')}${tool('remove', 'trash', '删除工作区')}</div>`,
            )
            .join('') || '<p>还没有保存的工作区</p>'
      }
      const refresh = async () => {
        list = await call<Space[]>('spaces')
        render()
      }
      $('#capture', f).onclick = () =>
        void attempt(async () => {
          await call('saveSpace', { name: name.value, layout: capture() })
          name.value = ''
          await refresh()
        })
      name.onkeydown = (e) => {
        if (e.key === 'Enter' && !e.isComposing) {
          e.preventDefault()
          $('#capture', f).click()
        }
      }
      items.onclick = (e) =>
        void attempt(async () => {
          const btn = (e.target as Element).closest<HTMLElement>('button')
          if (!btn) return
          const s = list[Number(btn.closest<HTMLElement>('[data-space]')?.dataset.space)]
          if (!s) return
          if (btn.dataset.action === 'open') {
            open = s
            connect = $<HTMLInputElement>('[name=join]', f).checked
            finish(true)
            return
          }
          const remove = btn.dataset.action === 'remove'
          if (
            !(await confirmBox(
              remove ? '删除工作区？' : '更新工作区？',
              remove ? '只删除「' + s.name + '」的布局，保留会话。' : '将用当前布局替换「' + s.name + '」。',
              remove ? '删除' : '更新',
              remove,
            ))
          )
            return
          if (remove) await call('removeSpace', { name: s.name })
          else await call('saveSpace', { kind: 'replace', name: s.name, layout: capture() })
          await refresh()
        })
      render()
    },
  })
  if (open) restoreSpace(api, open, connect)
}
