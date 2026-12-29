import { call, type Snapshot } from './api.ts'
import { $, action, attempt, esc, field, icon, modal, note, toast, toggle } from './ui.ts'

type Preview = {
  spaces: number
  forwards: number
  bookmarks: number
  groups: number
  ignored: number
  created: number
  hosts: number
  skipped: number
  credentials: number
  unlinked: number
  passwords: number
  keys: number
  commands: number
  custom: boolean
  rules: boolean
}
type Restored = (settings: boolean) => Promise<void>

const pass = (name: string, placeholder: string) =>
  `<input name="${name}" type="password" placeholder="${esc(placeholder)}" autocomplete="new-password" required spellcheck="false">`

function metrics(rows: [string, number][]) {
  return `<div class="backup-metrics">${rows.map(([title, n]) => `<div><b>${n}</b><span>${esc(title)}</span></div>`).join('')}</div>`
}

export function renderBackup(pane: HTMLElement, data: Snapshot, restored: Restored, dirty: () => boolean) {
  pane.innerHTML = `<div class="card backup-profile">
    <header>${icon('lock')}<div><h3>本机资料</h3><p>以下为已保存的内容。备份和恢复在这台电脑上完成。</p></div></header>
    ${metrics([
      ['服务器会话', data.hosts.length],
      ['公共凭据', data.credentials.length],
      ['快捷命令', data.settings.commands.length],
    ])}
    </div>
    <div class="card backup-actions">
      <div>${icon('save')}<div><h3>创建加密备份</h3><p>备份会话、分组、工作区、收藏目录、转发规则、公共凭据、偏好和背景，可选包含登录密码。</p></div>
      ${action('backup', 'lock', '创建备份', 'primary')}</div>
      <div>${icon('reset')}<div><h3>从备份恢复</h3><p>先预览再合并。已有会话和登录密码保持不变，可单独选择是否还原偏好设置。</p></div>
      ${action('restore', 'open', '选择备份', 'secondary')}</div>
    </div>
    ${note('从 Mac 迁移时，请在「全部会话」旁点击「…」，选择「导入 Mac 会话 (.xtp)」。')}`
  $('[data-action=backup]', pane).onclick = () => void attempt(createBackup)
  const pick = $<HTMLButtonElement>('[data-action=restore]', pane)
  pick.onclick = () =>
    void attempt(async () => {
      pick.disabled = true
      try {
        await restoreBackup(restored, dirty)
      } finally {
        pick.disabled = false
      }
    })
}

async function createBackup() {
  let saved = false
  const ok = await modal({
    title: '创建 Windows 加密备份',
    icon: 'lock',
    width: 496,
    accept: '选择保存位置…',
    body:
      `<div class="form-grid">${field('备份密码', pass('password', '至少 8 个字符'), true)}
      ${field('再次输入', pass('confirm', '确认备份密码'), true)}</div>` +
      toggle(
        'withPasswords',
        '包含已保存的登录密码',
        false,
        '默认关闭。私钥文件和 SSH 信任记录始终留在本机。',
      ) +
      note('请妥善保管这份文件和独立的备份密码。忘记密码将无法恢复。'),
    save: async (form) => {
      const first = $<HTMLInputElement>('[name=password]', form)
      const second = $<HTMLInputElement>('[name=confirm]', form)
      if (
        [...first.value].length < 8 ||
        !first.value.trim() ||
        new TextEncoder().encode(first.value).length > 1024
      ) {
        first.focus()
        throw Error('备份密码至少需要 8 个字符，最长 1024 字节')
      }
      if (first.value !== second.value) {
        second.select()
        throw Error('两次输入的备份密码不一致')
      }
      try {
        saved = await call<boolean>('createBackup', {
          password: first.value,
          withPasswords: $<HTMLInputElement>('[name=withPasswords]', form).checked,
        })
      } finally {
        first.value = second.value = ''
      }
    },
  })
  if (ok && saved) toast('已保存 Windows 加密备份')
}

async function restoreBackup(restored: Restored, dirty: () => boolean) {
  const id = await call<string>('pickBackup')
  if (!id) return
  try {
    let p!: Preview
    if (
      !(await modal({
        title: '打开 Windows 备份',
        icon: 'lock',
        accept: '解锁并预览',
        body:
          field('备份密码', pass('password', '创建这份备份时设置的密码')) + note('预览不会修改本机资料。'),
        save: async (form) => {
          const input = $<HTMLInputElement>('[name=password]', form)
          try {
            p = await call<Preview>('previewBackup', { id, password: input.value })
          } finally {
            input.value = ''
            input.focus()
          }
        },
      }))
    )
      return
    const messages = [
      p.ignored ? `另跳过 ${p.ignored} 项重复、已失效或超出数量限制的配置。` : '',
      p.forwards ? '转发规则恢复后需手动启动。' : '',
      '相同地址、端口、协议和用户名的会话会跳过。已有密码、指纹和活动连接保持不变。',
      p.unlinked ? `有 ${p.unlinked} 个会话的凭据同名，已改为独立登录，请重新指定凭据。` : '',
      p.keys ? `有 ${p.keys} 项使用私钥，需要重新选择密钥文件。` : '',
    ].filter(Boolean)
    let settings = false
    const ok = await modal({
      title: '预览恢复内容',
      icon: 'files',
      width: 568,
      accept: '确认合并',
      body:
        `<div class="restore-summary"><p>${esc(new Date(p.created).toLocaleString('zh-CN', { hour12: false }))} 创建的 Windows 备份</p>
        ${metrics([
          ['新增会话', p.hosts],
          ['跳过会话', p.skipped],
          ['新增凭据', p.credentials],
          ['登录密码', p.passwords],
          ['工作区', p.spaces],
          ['目录收藏', p.bookmarks],
          ['转发规则', p.forwards],
          ['分组', p.groups],
        ])}</div>` +
        note(messages.join(' ')) +
        toggle(
          'withSettings',
          '同时还原偏好设置',
          false,
          `用备份中的设置、${p.commands} 条快捷命令和${p.custom ? '自定义' : '终端'}背景替换本机配置。${dirty() ? '本次未保存的修改也会被替换。' : ''}`,
        ) +
        (p.rules
          ? toggle(
              'withRules',
              '启用备份中的凭据匹配规则',
              false,
              '允许新会话按默认凭据或 IP 范围匹配登录账号。',
            )
          : '') +
        '<p class="restore-hint">确认后立即合并。请仅恢复自己信任的备份。</p>',
      save: async (form) => {
        const opts = new FormData(form)
        settings = opts.has('withSettings')
        const withRules = opts.has('withRules')
        if (!p.hosts && !p.credentials && !settings)
          throw Error('没有可新增的会话或凭据。需要还原设置时请勾选上方选项。')
        await call('restoreBackup', { id, withSettings: settings, withRules })
      },
    })
    if (ok) {
      await restored(settings)
      toast(`已合并 ${p.hosts} 个会话和 ${p.credentials} 个公共凭据${settings ? '，已还原设置' : ''}`)
    }
  } finally {
    await call('discardBackup', { id })
  }
}
