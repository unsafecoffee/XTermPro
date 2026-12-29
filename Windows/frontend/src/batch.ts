import type { Tab } from './terminal.ts'
export type Scope = 'one' | 'all' | 'visible' | 'some' | 'group'
type Candidate = Pick<Tab, 'id' | 'host' | 'isShell' | 'state'>
export function matching<T extends Candidate>(
  tabs: T[],
  source: T,
  scope: Scope,
  selected: ReadonlySet<string>,
  visible: ReadonlySet<string>,
  group: string,
) {
  return tabs.filter(
    (t) =>
      t.state === 'ready' &&
      t.isShell &&
      t.host.protocol === source.host.protocol &&
      (scope === 'one'
        ? t.id === source.id
        : scope === 'all'
          ? true
          : scope === 'visible'
            ? visible.has(t.id)
            : scope === 'group'
              ? !!group && t.host.group === group
              : selected.has(t.id)),
  )
}
const pattern = /\{\{\s*([\p{L}\p{N}_.-]{1,40})\s*\}\}/gu
export function parameters(text: string) {
  return [...new Set(Array.from(text.matchAll(pattern), (m) => m[1]))]
}
export function substitute(text: string, values: Map<string, string>) {
  return text.replace(pattern, (_, name: string) => {
    const value = values.get(name)
    if (
      value === undefined ||
      !value.trim() ||
      value.length > 2048 ||
      /[\u0000-\u001F\u007F\u2028\u2029]/u.test(value)
    )
      throw Error('请填写有效的单行参数')
    return value
  })
}
