export type Protocol = 'ssh' | 'sftp' | 'ftp' | 'ftps' | 'local'
export interface Host {
  palette?: 'dark' | 'light' | ''
  wallpaper?: string
  labelColor?: string
  note?: string
  room?: string
  rack?: string
  model?: string
  encoding?: string
  id: string
  name: string
  host: string
  port: number
  protocol: Protocol
  user: string
  group: string
  tags: string
  key: string
  credential: string
  starred: boolean
  last: number
  saved: boolean
}
export interface Credential {
  id: string
  name: string
  user: string
  key: string
  default: boolean
  ranges: string
  saved: boolean
}
export type HighlightRule = { pattern: string; color: string; regex: boolean }
export interface Settings {
  hotkeys?: Record<string, string>
  monitorBar?: boolean
  monitorEvery?: number
  monitorBackground?: boolean
  monitorNotify?: boolean
  limitCPU?: number
  limitMem?: number
  limitDisk?: number
  font?: string
  lineHeight?: number
  cursor?: 'block' | 'bar' | 'underline'
  blink?: boolean
  highlight?: boolean
  rules?: HighlightRule[]
  theme: 'dark' | 'light'
  density?: 'compact' | 'standard'
  shell: string
  size: number
  history: number
  autoCopy: boolean
  rightPaste: boolean
  confirmClose: boolean
  remember: boolean
  wallpaper: string
  opacity: number
  wordPattern: string
  commands: { name: string; text: string; group?: string }[]
  startup: string
  reconnect: boolean
  retryCount: number
  retrySeconds: number
  logOutput: boolean
  logDays: number
  logMB: number
  checkDaily: boolean
  updateTrack: string
}
export interface Snapshot {
  groups?: string[]
  hosts: Host[]
  credentials: Credential[]
  settings: Settings
  pins: Record<string, string>
}
export interface Connect {
  id?: string
  from?: string
  profile?: string
  directory?: string
  host?: Partial<Host>
  choice?: string
  local?: boolean
  shell?: string
  cols?: number
  rows?: number
  recovering?: boolean
}
export interface Prompt {
  token: string
  type: string
  title: string
  hint: string
  remember: boolean
  canRemember: boolean
}
export interface Transfer {
  snapshot?: boolean
  remaining?: number
  id: string
  session: string
  name: string
  direction: 'up' | 'down'
  total: number
  done: number
  status: 'running' | 'failed' | 'done' | 'cancelled' | 'paused'
  rate: number
  count: number
  files: number
  skipped: number
  resumed: number
  phase: string
  peer: string
  error?: string
}
export interface Entry {
  mode?: string
  name: string
  dir: boolean
  link: boolean
  size: number
  modified: number
}
export interface Directory {
  path: string
  entries: Entry[]
}
export interface Frame {
  id: string
  kind: string
  data?: string
  meta?: Host | Prompt | Transfer | { retryable: boolean }
}
type Runtime = {
  ClipboardGetText(): Promise<string>
  ClipboardSetText(text: string): Promise<boolean>
  WindowToggleMaximise(): void
  WindowIsMaximised(): Promise<boolean>
  WindowMinimise(): void
  Quit(): void
  OnFileDrop(callback: (x: number, y: number, paths: string[]) => void, onTarget: boolean): void
}
declare global {
  interface Window {
    go: {
      main: {
        Desktop: { Call(op: string, raw: string): Promise<unknown>; Poll(): Promise<Frame[] | null> }
        Satellite?: Window['go']['main']['Desktop']
      }
    }
    runtime: Runtime
  }
}
export function call<T = void>(op: string, params: object = {}): Promise<T> {
  return window.go.main.Desktop.Call(op, JSON.stringify(params)) as Promise<T>
}
export const blankHost = (): Host => ({
  id: '',
  name: '',
  host: '',
  port: 22,
  protocol: 'ssh',
  user: '',
  group: '',
  tags: '',
  key: '',
  credential: '',
  starred: false,
  last: 0,
  saved: false,
})
export const shellName = (name?: string) =>
  name === 'cmd' ? '命令提示符' : name === 'pwsh' ? 'PowerShell 7' : 'Windows PowerShell'
export const endpoint = (h: Partial<Host>) =>
  (h.user ? h.user + '@' : '') +
  (h.host?.includes(':') ? '[' + h.host + ']' : h.host || '') +
  (h.port ? ':' + h.port : '')
export const fileOnly = (protocol?: Protocol) => !!protocol && protocol !== 'ssh' && protocol !== 'local'
export function parseQuick(input: string): Partial<Host> {
  const m = input
    .trim()
    .match(/^(?:(ssh|sftp|ftp|ftps):\/\/)?(?:([^@:\s/]+)@)?(\[[^\]\s/@]+\]|[^@:\s/]+)(?::(\d{1,5}))?$/i)
  if (!m) throw Error('请使用 用户名@主机:端口，IPv6 地址请放进方括号')
  const protocol = (m[1]?.toLowerCase() || 'ssh') as Protocol
  const port = m[4] ? Number(m[4]) : protocol.startsWith('ftp') ? 21 : 22
  if (port < 1 || port > 65535) throw Error('端口应在 1 到 65535 之间')
  return { user: m[2] || '', host: m[3].replace(/^\[|\]$/g, ''), port, protocol }
}
export function bytes(n: number) {
  if (n < 1024) return n + ' B'
  const i = Math.min(4, Math.floor(Math.log(n) / Math.log(1024)))
  return (n / 1024 ** i).toFixed(1) + ' ' + ['B', 'KB', 'MB', 'GB', 'TB'][i]
}
export const errText = (e: unknown) => (e instanceof Error ? e.message : String(e))
export const uid = () => crypto.randomUUID()
