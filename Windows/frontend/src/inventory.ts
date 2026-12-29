import { pinyin } from 'pinyin-pro'
import type { Host } from './api.ts'
import { esc, icon } from './ui.ts'

const initials = new Map<string, string>()
function shortName(text: string) {
  return text.replace(/\p{Script=Han}+/gu, (x) => {
    let s = initials.get(x)
    if (s === undefined) {
      if (initials.size >= 12000) initials.clear()
      s = pinyin(x, { pattern: 'first', toneType: 'none', separator: '' }).toLowerCase()
      initials.set(x, s)
    }
    return s
  })
}
export function findHosts(q: string) {
  const words = q.toLowerCase().split(/\s+/).filter(Boolean)
  return (h: Host) => {
    if (!words.length) return true
    const full = [
      h.name,
      h.host,
      h.port,
      h.protocol,
      h.user,
      h.group,
      h.tags,
      h.note,
      h.room,
      h.rack,
      h.model,
    ]
      .join(' ')
      .toLowerCase()
    let short: string | undefined
    return words.every(
      (w) => full.includes(w) || (/[a-z]/.test(w) && (short ??= shortName(full)).includes(w)),
    )
  }
}
export const groupPath = (s: string) =>
  s
    .split('/')
    .map((k) => k.trim())
    .filter(Boolean)
export function tree(
  hosts: Host[],
  groups: string[],
  folded: Set<string>,
  row: (h: Host, depth: number) => string,
  flat: boolean,
) {
  type Branch = { path: string; children: Map<string, Branch>; hosts: Host[]; count: number }
  const branch = (path: string): Branch => ({ path, children: new Map(), hosts: [], count: 0 })
  const root = branch('')
  const add = (path: string, h?: Host) => {
    let node = root
    for (const k of groupPath(path)) {
      let child: Branch | undefined = node.children.get(k)
      if (!child) node.children.set(k, (child = branch(node.path ? node.path + ' / ' + k : k)))
      node = child
      if (h) node.count++
    }
    if (h) node.hosts.push(h)
  }
  hosts.forEach((h) => add(flat ? '' : h.group, h))
  groups.forEach((g) => add(g))
  const render = (node: Branch, depth: number): string => {
    let html = ''
    for (const [name, child] of node.children) {
      const closed = folded.has(child.path)
      html += `<button draggable="true" class="group-title" style="padding-left:${6 + Math.min(depth, 5) * 13}px" title="${esc(child.path)} · 右键管理分组" data-group="${esc(child.path)}">${icon(closed ? 'next' : 'chevron')}${icon(closed ? 'closed' : 'open')}<span>${esc(name)}</span><small>${child.count}</small></button>`
      if (!closed) html += render(child, depth + 1)
    }
    return html + node.hosts.map((h) => row(h, depth)).join('')
  }
  return render(root, 0)
}
export function allGroups(hosts: Host[], groups: string[] = []) {
  const result = new Set<string>()
  for (const path of [...groups, ...hosts.map((h) => h.group)]) {
    const parts = groupPath(path)
    for (let i = 1; i <= parts.length; i++) result.add(parts.slice(0, i).join(' / '))
  }
  return [...result].sort()
}
