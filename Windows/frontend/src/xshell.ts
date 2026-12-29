import { call, endpoint, type Host } from './api.ts'
import { $, modal, note, esc, toast } from './ui.ts'

type Entry = { file: string; host: Host; problem: string }
export async function importX(refresh: () => Promise<unknown>) {
  const preview = await call<{ id: string; items: Entry[] } | null>('pickX')
  if (!preview) return
  try {
    const chosen = new Set(preview.items.filter((x) => !x.problem).map((x) => x.host.id))
    let added = 0
    const ok = await modal({
      title: '从 Xshell 导入 · ' + preview.items.length + ' 项',
      width: 845,
      icon: 'terminal',
      accept: '合并所选会话',
      body:
        note(
          '从文件名和子目录生成名称与分组。只导入连接地址、端口、协议和用户名，不导入登录脚本、密码或私钥。不会连接服务器。',
        ) +
        `<div class="p5-row x-filter"><input id="xSearch" type="search" placeholder="搜索名称、地址或分组"><input id="xUser" placeholder="缺失用户名时补充，留空跳过"></div>
 <label class="checkbox"><input type="checkbox" id="xAll">全选筛选结果<span id="xSummary"></span></label>
 <div id="xInventory"></div><small>已存在的会话不会被覆盖。导入后可多选并批量关联公共凭据。</small>`,
      init: (f) => {
        const search = $<HTMLInputElement>('#xSearch', f),
          user = $<HTMLInputElement>('#xUser', f),
          all = $<HTMLInputElement>('#xAll', f),
          root = $('#xInventory', f)
        let shown: Entry[] = []
        const update = () => {
          const rows = shown.filter((v) => !v.problem)
          const n = rows.filter((v) => chosen.has(v.host.id)).length
          all.checked = n === rows.length && n > 0
          all.indeterminate = n > 0 && n < rows.length
          const valid = preview.items.filter(
            (v) => !v.problem && chosen.has(v.host.id) && (v.host.user || user.value.trim()),
          ).length
          $('#xSummary', f).textContent = `可导入 ${valid} 项　将跳过 ${preview.items.length - valid} 项`
          $<HTMLButtonElement>('[type=submit]', f).disabled = !valid
        }
        const render = () => {
          const q = search.value.toLowerCase().trim()
          shown = preview.items.filter((v) =>
            (v.file + ' ' + v.host.host + ' ' + v.host.user + ' ' + v.problem).toLowerCase().includes(q),
          )
          root.innerHTML = shown
            .map(
              (v, i) =>
                `<label><input data-x="${i}" type="checkbox" ${v.problem ? 'disabled' : chosen.has(v.host.id) ? 'checked' : ''}><span title="${esc(v.file)}">${esc(v.host.name || v.file.split('/').pop() || v.file)}<small>${esc(v.host.group || v.file.split('/').slice(0, -1).join(' / ') || '未分组')}</small></span><span>${v.host.host ? esc(endpoint(v.host)) : ''}<small>${esc(v.host.protocol.toUpperCase())}</small></span><small class="${v.problem ? 'red' : 'accent'}">${esc(v.problem || (v.host.user ? '可导入' : user.value.trim() ? '将补充账号' : '缺用户名'))}</small></label>`,
            )
            .join('')
          if (!shown.length) root.innerHTML = '<p class="hint">没有匹配的会话</p>'
          update()
        }
        root.onchange = (e) => {
          const b = e.target as HTMLInputElement
          const id = shown[Number(b.dataset.x)].host.id
          if (b.checked) chosen.add(id)
          else chosen.delete(id)
          update()
        }
        all.onchange = () => {
          for (const v of shown)
            if (!v.problem) {
              if (all.checked) chosen.add(v.host.id)
              else chosen.delete(v.host.id)
            }
          render()
        }
        search.oninput = user.oninput = render
        render()
      },
      save: async (f) => {
        added = await call<number>('importX', {
          id: preview.id,
          targets: [...chosen],
          name: $<HTMLInputElement>('#xUser', f).value,
        })
      },
    })
    if (ok) {
      await refresh()
      toast(`已导入 ${added} 个会话，跳过 ${preview.items.length - added} 项`)
    }
  } finally {
    await call('discardX', { id: preview.id })
  }
}
