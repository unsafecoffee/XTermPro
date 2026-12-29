import { call, type Settings, type Snapshot } from './api.ts'
import {
  $,
  $$,
  esc,
  icon,
  tool,
  action,
  selected,
  toggle,
  note,
  type Glyph,
  attempt,
  toast,
  textField,
  confirmBox,
} from './ui.ts'
import { gallery, colors, imageFor, background, isLight } from './walls.ts'
import { renderBackup } from './backup.ts'
import { updatePanel, recoveryPanel } from './updates.ts'
import { shellName } from './api.ts'

import { bindPatterns, fonts } from './highlights.ts'
const groups: [string, Glyph][] = [
  ['通用', 'sliders'],
  ['终端与输入', 'terminal'],
  ['背景图片', 'paint'],
  ['命令与批量', 'layers'],
  ['连接与认证', 'shield'],
  ['快捷键', 'keyboard'],
  ['备份与恢复', 'files'],
  ['关于', 'info'],
  ['日志与回放', 'log'],
  ['监控与告警', 'activity'],
]
import { keyEditor } from './keys.ts'
export function keycaps(keys: string) {
  return keys
    .split(' ')
    .map((k) => `<kbd>${esc(k)}</kbd>`)
    .join('')
}
export function card(title: string, content: string) {
  return `<div class="card"><h3>${esc(title)}</h3>${content}</div>`
}
export const setting = (title: string, control: string) =>
  `<div class="setting"><span>${esc(title)}</span>${control}</div>`
export const options = (name: string, items: (string | number)[][], v: string | number) =>
  `<select name="${name}">${items.map(([key, label]) => `<option value="${esc(key)}" ${selected(key === v)}>${esc(label)}</option>`).join('')}</select>`
function range(name: string, min: number, max: number, value: number, unit = '') {
  return `<div class="range"><input type="range" name="${name}" min="${min}" max="${max}" value="${value}"><output>${value}${unit}</output></div>`
}
type API = {
  flush: () => Promise<void>
  exitAfterRestore: () => void
  data: () => Snapshot
  version: string
  bundledVersion: string
  custom: () => string
  updated: (s: Settings, custom: string) => void
  reload: () => Promise<void>
  restore: () => void
}

export class Preferences {
  el = $('#settings')
  draft!: Settings
  index = 0
  selectedGroup = '风景'
  custom = ''
  constructor(private api: API) {}
  get open() {
    return !this.el.hidden
  }
  show(page = 0) {
    if (this.open) return
    this.draft = structuredClone(this.api.data().settings)
    this.selectedGroup =
      Object.keys(gallery).find((name) => Object.hasOwn(gallery[name], this.draft.wallpaper)) || '风景'
    this.custom = this.api.custom()
    this.index = page
    this.el.hidden = false
    this.el.innerHTML = `<div class="settings-nav"><h3>设置</h3>${groups.map(([title, g], i) => action(String(i), g, title)).join('')}</div>
      <div class="settings-body">
        <header><h2></h2><span class="stretch"></span>${tool('mode', 'sun', '切换主题')}${tool('cancel', 'x', '放弃修改并关闭')}</header>
        <div class="settings-scroll"><div class="settings-pane"></div></div>
        <footer><button class="secondary" data-action="discard">取消</button><button class="primary" data-action="done">完成</button></footer>
      </div>`
    $$('.settings-nav button', this.el).forEach(
      (b, i) =>
        (b.onclick = () => {
          this.index = i
          this.render()
        }),
    )
    $('[data-action=mode]', this.el).onclick = () =>
      this.theme(this.draft.theme === 'light' ? 'dark' : 'light')
    $('[data-action=cancel]', this.el).onclick = $('[data-action=discard]', this.el).onclick = () =>
      this.cancel()
    $('[data-action=done]', this.el).onclick = () => void attempt(() => this.save())
    this.render()
  }
  cancel() {
    background(this.api.data().settings, this.api.custom())
    void call('discardImage').catch(() => {})
    this.hide()
  }
  private hide() {
    this.el.hidden = true
    this.el.replaceChildren()
    this.custom = ''
    this.api.restore()
  }
  private async save() {
    if (this.draft.commands.some((c) => !c.name.trim() || !c.text.trim())) {
      this.index = 3
      this.render()
      throw Error('请填全命令和名称，或删除空白项')
    }
    await call('preferences', { settings: this.draft })
    this.api.updated(this.draft, this.draft.wallpaper === 'custom' ? this.custom : this.api.custom())
    this.hide()
  }
  private theme(v: Settings['theme']) {
    this.draft.theme = v
    background({ ...this.draft, density: this.api.data().settings.density }, this.custom)
    this.render()
  }
  private render() {
    const pane = $('.settings-pane', this.el)
    const s = this.draft
    // Limit previews to the settings panel. An unsaved change must not
    // resize the PTYs behind it (especially full-screen remote programs).
    this.el.dataset.density = s.density || 'compact'
    $$('.settings-nav button', this.el).forEach((b, i) => b.classList.toggle('chosen', this.index === i))
    $('.settings-body h2', this.el).textContent = groups[this.index][0]
    $('[data-action=mode]', this.el).innerHTML = icon(s.theme === 'dark' ? 'sun' : 'moon')
    $('.settings-scroll', this.el).scrollTop = 0
    switch (this.index) {
      case 0:
        pane.innerHTML =
          card(
            '外观与启动',
            setting(
              '界面主题',
              `<div class="segmented">${action('dark', 'moon', '深色', s.theme === 'dark' ? 'chosen' : '')}${action('light', 'sun', '浅色', s.theme === 'light' ? 'chosen' : '')}</div>`,
            ) +
              setting(
                '界面大小',
                `<div class="segmented" role="group" aria-label="界面大小">
                  <button data-layout-size="compact">紧凑</button><button data-layout-size="standard">标准</button>
                </div>`,
              ) +
              setting(
                '默认本地终端',
                `<select name="shell">${['powershell', 'cmd', 'pwsh'].map((v) => `<option value="${v}" ${selected(v === s.shell)}>${shellName(v)}</option>`).join('')}</select>`,
              ) +
              setting(
                '启动时',
                options(
                  'startup',
                  [
                    ['home', '打开开始页'],
                    ['layout', '仅恢复标签和布局'],
                    ['connect', '恢复布局并连接'],
                  ],
                  s.startup || 'home',
                ),
              ) +
              toggle('confirmClose', '关闭活动会话前确认', s.confirmClose) +
              note(
                '恢复工作区会记住标签和分屏比例。只恢复布局时，点击标签内的「连接」再登录。不会重复发送命令。',
              ),
          ) + card('背景图片', setting('终端背景', action('gallery', 'paint', '选择背景', 'secondary')))
        $('[data-action=dark]', pane).onclick = () => this.theme('dark')
        $('[data-action=light]', pane).onclick = () => this.theme('light')
        const densityButtons = $$('[data-layout-size]', pane)
        const previewSize = () => {
          this.el.dataset.density = s.density || 'compact'
          for (const button of densityButtons) {
            const active = button.dataset.layoutSize === this.el.dataset.density
            button.classList.toggle('chosen', active)
            button.setAttribute('aria-pressed', String(active))
          }
        }
        for (const button of densityButtons)
          button.onclick = () => {
            s.density = button.dataset.layoutSize === 'standard' ? 'standard' : 'compact'
            previewSize()
          }
        previewSize()
        $('[data-action=gallery]', pane).onclick = () => {
          this.index = 2
          this.render()
        }
        break
      case 1:
        pane.innerHTML =
          card(
            '终端显示',
            setting(
              '等宽字体',
              `<select name="font"><option value="">系统默认</option>${Object.entries(fonts)
                .map(([id, n]) => `<option value="${id}" ${selected(s.font === id)}>${n}</option>`)
                .join('')}</select>`,
            ) +
              setting('行高', range('lineHeight', 100, 180, s.lineHeight || 112, '%')) +
              setting(
                '光标形状',
                `<select name="cursor"><option value="block">方块</option><option value="bar" ${selected(s.cursor === 'bar')}>竖线</option><option value="underline" ${selected(s.cursor === 'underline')}>下划线</option></select>`,
              ) +
              toggle('blink', '光标闪烁', !!s.blink) +
              setting(
                '终端字号',
                `<div class="font-size-setting">${action('resetFontSize', 'reset', '默认 13 px', 'link')}${range('size', 9, 40, s.size, ' px')}</div>`,
              ) +
              setting(
                '保留滚动行数',
                `<select name="history">${[1000, 3000, 5000, 10000, 20000, 50000].map((n) => `<option ${selected(n === s.history)}>${n}</option>`).join('')}</select>`,
              ),
          ) +
          card(
            '鼠标与选择',
            toggle('autoCopy', '选中即复制', s.autoCopy) +
              toggle('rightPaste', '右键粘贴', s.rightPaste, '包含换行或控制字符时先确认。') +
              `<label class="field"><span>双击选词正则表达式</span>${textField(s.wordPattern, 'wordPattern', '留空时支持 /home/storage/log 和主机:端口')}</label>` +
              note('采用 Go 正则语法。双击会选中光标所在的完整匹配项。'),
          )
        pane.insertAdjacentHTML(
          'beforeend',
          card(
            '日志与关键词',
            toggle('highlight', '终端高亮', !!s.highlight, '只处理可见行，不会改变复制内容或原始颜色代码。') +
              `<div id="ruleControls"><div id="ruleList"></div><div class="ruleActions">${action('addRule', 'plus', '添加规则', 'secondary')}${action('defaultRules', 'reset', '恢复默认规则', 'link')}</div>
          ${note('关键词区分大小写。正则支持 (?i) 忽略大小写。字体需要已安装，缺失时使用默认字体。')}</div>`,
          ),
        )
        $('[data-action=resetFontSize]', pane).onclick = () => {
          const input = $<HTMLInputElement>('[name=size]', pane)
          input.value = '13'
          input.dispatchEvent(new Event('input', { bubbles: true }))
        }
        bindPatterns(pane, s)
        break
      case 2:
        this.wallpapers(pane)
        break
      case 3: {
        const rows = () =>
          s.commands
            .map(
              (cmd, i) =>
                `<div class="command-row">${textField(cmd.group || '', 'commandgroup', '分组', `list="cmdGroups" maxlength="32" data-i="${i}"`)}${textField(cmd.name, 'commandname', '名称', `data-i="${i}"`)}<textarea data-i="${i}" name="commandtext" placeholder="要发送的命令" rows="1" spellcheck="false">${esc(cmd.text)}</textarea><div>${tool('earlier', 'back', '上移') + tool('later', 'chevron', '下移') + tool('remove', 'trash', '删除快捷命令', 'red')}</div></div>`,
            )
            .join('')
        pane.innerHTML =
          card(
            '快捷命令',
            `<datalist id="cmdGroups">${[...new Set(s.commands.map((c) => c.group).filter(Boolean))].map((g) => `<option value="${esc(g)}"></option>`).join('')}</datalist><div id="rows">${rows()}</div>${action('new', 'plus', '添加命令', 'secondary')}`,
          ) +
          note(
            '用双花括号设置参数，例如 tail -n {{行数}} {{日志路径}}。点击快捷命令会先询问参数，核对后按 Enter 发送。',
          )
        $('[data-action=new]', pane).onclick = () => {
          if (s.commands.length >= 50) return toast('最多添加 50 条命令')
          s.commands.push({ name: '', text: '' })
          this.render()
          $$('.command-row input', pane).at(-1)?.focus()
        }
        for (const dir of [-1, 1]) {
          const selector = dir < 0 ? '[data-action=earlier]' : '[data-action=later]'
          $$<HTMLButtonElement>(selector, pane).forEach((btn, i) => {
            const target = i + dir
            btn.disabled = !s.commands[target]
            btn.onclick = () => {
              const [item] = s.commands.splice(i, 1)
              s.commands.splice(target, 0, item)
              this.render()
              $$(selector, pane)[target].focus()
            }
          })
        }
        $$('[data-action=remove]', pane).forEach(
          (btn, i) =>
            (btn.onclick = () => {
              s.commands.splice(i, 1)
              this.render()
            }),
        )
        break
      }
      case 4: {
        const pins = Object.entries(this.api.data().pins)
        pane.innerHTML =
          card(
            '身份验证',
            toggle('remember', '默认记住密码', s.remember, '密码验证成功后保存，可在单次登录时取消。') +
              note('会话和密码由当前 Windows 账号保护。关闭此开关不会删除以前保存的密码。'),
          ) +
          card(
            '连接中断',
            toggle(
              'reconnect',
              '自动重连 SSH 和 SFTP',
              s.reconnect,
              '仅处理网络中断。退出终端、认证失败或指纹异常时停止。',
            ) +
              setting(
                '最多重试',
                options(
                  'retryCount',
                  [1, 2, 3, 5, 8, 10].map((n) => [n, n + ' 次']),
                  s.retryCount || 3,
                ),
              ) +
              setting(
                '首次等待',
                options(
                  'retrySeconds',
                  [1, 3, 5, 10, 15, 30, 60].map((n) => [n, n + ' 秒']),
                  s.retrySeconds || 5,
                ),
              ) +
              note('每次等待时间加倍，最长 5 分钟。重连会打开新终端，原进程和未完成的输入不会恢复。'),
          ) +
          card(
            '已信任的 SSH 主机',
            pins.length
              ? pins
                  .map(
                    ([addr, fp]) =>
                      `<div class="pin"><div><b>${esc(addr)}</b><small>${esc(fp)}</small></div>${tool('remove', 'trash', '移除指纹', 'red')}</div>`,
                  )
                  .join('')
              : '<p class="muted">首次连接 SSH 时，核对并信任的指纹会显示在这里。</p>',
          )
        $$('[data-action=remove]', pane).forEach(
          (btn, i) =>
            (btn.onclick = () =>
              void attempt(async () => {
                const [id] = pins[i]
                if (
                  await confirmBox(
                    '立即移除主机指纹？',
                    id + ' 下次连接时会重新请求信任。请先向管理员核对新指纹。',
                    '移除',
                    true,
                  )
                ) {
                  await call('remove', { kind: 'pin', id })
                  await this.api.reload()
                  this.render()
                }
              })),
        )
        break
      }
      case 5:
        pane.innerHTML =
          card(
            'Windows 快捷键',
            `<div class="p5-row key-hint"><small>点按键位，再按 Ctrl 组合键。Esc 取消，退格键清除。</small><span class="stretch"></span>${action('resetKeys', 'refresh', '恢复全部默认', 'secondary')}</div><div id="keyRows"></div>`,
          ) +
          card(
            '其他操作',
            [
              ['放大 / 缩小', 'Ctrl 滚轮'],
              ['输入栏按前缀翻历史', 'PageUp PageDown'],
              ['输入栏逐条翻历史', '↑ ↓'],
              ['滚动终端输出', 'Shift PageUp / PageDown'],
            ]
              .map(([label, keys]) => setting(label, `<div>${keycaps(keys)}</div>`))
              .join(''),
          )
        keyEditor(pane, s)
        break
      case 6:
        renderBackup(
          pane,
          this.api.data(),
          async (applySettings) => {
            await this.api.reload()
            if (applySettings) {
              const s = this.api.data().settings
              const custom =
                s.wallpaper === 'custom'
                  ? await call<string>('image').catch(() => {
                      toast('无法显示恢复的背景', true)
                      return ''
                    })
                  : this.api.custom()
              this.api.updated(s, custom)
              this.custom = custom
              this.draft = structuredClone(s)
              this.selectedGroup =
                Object.keys(gallery).find((name) => Object.hasOwn(gallery[name], s.wallpaper)) || '风景'
            }
            this.render()
          },
          () =>
            JSON.stringify(this.draft) !== JSON.stringify(this.api.data().settings) ||
            this.custom !== this.api.custom(),
        )
        recoveryPanel(
          pane,
          () =>
            JSON.stringify(this.draft) !== JSON.stringify(this.api.data().settings) ||
            this.custom !== this.api.custom(),
          this.api.flush,
          this.api.exitAfterRestore,
        )
        break
      case 8:
        pane.innerHTML =
          card(
            '会话日志',
            toggle('logOutput', '自动记录终端输出', s.logOutput, '适用于本地终端和 SSH。点击完成后生效。') +
              note(
                '只记录屏幕输出。回显的命令、令牌等也可能出现在日志里。日志由当前 Windows 账号加密保护，关闭开关后仍可查阅旧记录。',
              ),
          ) +
          card(
            '自动清理',
            setting(
              '最长保留时间',
              options(
                'logDays',
                [1, 3, 7, 14, 30, 60, 90, 180, 365].map((n) => [n, n + ' 天']),
                s.logDays || 30,
              ),
            ) +
              setting(
                '日志空间上限',
                options(
                  'logMB',
                  [32, 64, 128, 256, 512, 1024, 2048, 4096].map((n) => [n, n + ' MB']),
                  s.logMB || 256,
                ),
              ) +
              note('任一上限触发时，先删除最早的日志片段。缩小上限后超出的记录会自动清理，无法恢复。'),
          )
        break
      case 9:
        pane.innerHTML =
          card(
            'Linux 监控',
            setting(
              '采样间隔',
              options(
                'monitorEvery',
                [5, 10, 15, 30, 60].map((n) => [n, n + ' 秒']),
                s.monitorEvery || 5,
              ),
            ) +
              toggle(
                'monitorBar',
                '终端底部显示资源用量',
                !!s.monitorBar,
                '只采样当前可见的 SSH 会话。点击状态栏查看进程、磁盘和网络。',
              ) +
              toggle(
                'monitorBackground',
                '离开监控页后继续采样',
                !!s.monitorBackground,
                '只访问当前打开的 SSH 连接，关闭连接后停止。',
              ) +
              toggle(
                'monitorNotify',
                'Windows 桌面通知',
                !!s.monitorNotify,
                '指标首次越过阈值时提醒。通知可能显示服务器名称。',
              ),
          ) +
          card(
            '告警阈值',
            setting('CPU 使用率', range('limitCPU', 1, 100, s.limitCPU || 90, '%')) +
              setting('内存使用率', range('limitMem', 1, 100, s.limitMem || 90, '%')) +
              setting('系统盘使用率', range('limitDisk', 1, 100, s.limitDisk || 85, '%')) +
              note('低于阈值 5 个百分点后才会重新提醒。监控不自动连接服务器。'),
          )
        break
      case 7:
        pane.innerHTML =
          `<div class="card about"><img src="/icon.png" alt=""><div><h1>XTerm Pro</h1><p>${esc(this.api.version)}　·　Windows</p></div></div>` +
          (this.api.bundledVersion
            ? card(
                '完整绿色版',
                setting('内置 WebView2', '<code>' + esc(this.api.bundledVersion) + '</code>') +
                  note('解压即可使用，无需安装运行库。此版本不联网检查更新。升级时请先退出，解压新包，再将原 Data 文件夹复制到新程序旁。'),
              )
            : card(
                '应用更新',
                `<div class="update-summary">${icon('refresh')}<div><strong data-update-message>查询 Windows 新版本</strong><small data-update-meta></small></div>${action('checkUpdate', 'refresh', '检查更新', 'primary')}</div><div data-package></div>` +
                  setting(
                    '更新渠道',
                    options(
                      'updateTrack',
                      [
                        ['preview', '正式版和预览版'],
                        ['stable', '仅正式版'],
                      ],
                      s.updateTrack || 'preview',
                    ),
                  ) +
                  toggle(
                    'checkDaily',
                    '每天自动检查更新',
                    s.checkDaily,
                    '每 24 小时查询一次 GitHub，只提醒，不自动下载或安装。',
                  ) +
                  note('升级只替换应用。下载并校验后自动创建本机恢复点，可在「备份与恢复」中查看。'),
              )) +
          card(
            '运行环境',
            setting('运行库、密码保存和终端中文输出', action('check', 'monitor', '开始自检', 'secondary')) +
              '<p>自检使用临时测试资料，不连接服务器。</p>' +
              '<div data-check-result hidden><p class="prompt-text" role="status" data-report></p>' +
              action('copyReport', 'copy', '复制自检结果', 'secondary') +
              '</div>',
          ) +
          card(
            '本机资料',
            this.api.bundledVersion
              ? '<p>会话、设置和日志保存在程序旁的 Data 文件夹中。请勿将使用过的目录发给他人。更换电脑或账号时，请在「备份与恢复」中创建加密备份。</p><code>.\\Data</code>'
              : '<p>安装包与个人资料分开存放。需要换机时，可在「备份与恢复」中创建加密备份。</p><code>%LOCALAPPDATA%\\XTerm Pro</code>',
          ) +
          card(
            '项目与许可',
            '<p>© 2026 unsafecoffee　·　MITNC-1.0</p><p>本版本使用 xterm.js、Wails、Go SSH、SFTP 和 FTP 等组件。完整声明随软件提供。</p>',
          )
        if (!this.api.bundledVersion) updatePanel(pane, this.api.flush)
        const check = $<HTMLButtonElement>('[data-action=check]', pane)
        const report = $('[data-report]', pane)
        const copy = $<HTMLButtonElement>('[data-action=copyReport]', pane)
        copy.onclick = () =>
          void attempt(async () => {
            if (!report.textContent || !(await window.runtime.ClipboardSetText(report.textContent))) {
              throw new Error('无法复制自检结果')
            }
            toast('已复制自检结果')
          })
        check.onclick = () =>
          void attempt(async () => {
            check.disabled = true
            copy.hidden = true
            $('[data-check-result]', pane).hidden = false
            report.textContent = '正在自检…'
            try {
              report.textContent = await call<string>('checkEnvironment')
              copy.hidden = false
            } catch (e) {
              report.textContent = ''
              $('[data-check-result]', pane).hidden = true
              throw e
            } finally {
              check.disabled = false
            }
          })
        break
    }
    pane.oninput = (ev) => {
      const input = ev.target as HTMLInputElement
      const key = input.name
      if (key === 'monitorBar' || key === 'monitorBackground' || key === 'monitorNotify')
        s[key] = input.checked
      else if (key === 'monitorEvery') s.monitorEvery = Number(input.value)
      else if (key === 'cursor') s.cursor = input.value as Settings['cursor']
      else if (key === 'font') s.font = input.value
      else if (key === 'blink') s.blink = input.checked
      else if (key === 'commandgroup') s.commands[Number(input.dataset.i)].group = input.value.trim()
      else if (key === 'commandname' || key === 'commandtext') {
        s.commands[Number(input.dataset.i)][key === 'commandname' ? 'name' : 'text'] = input.value
      } else if (key === 'shell' || key === 'wordPattern' || key === 'startup' || key === 'updateTrack')
        s[key] = input.value
      else if (key === 'retryCount' || key === 'retrySeconds' || key === 'logDays' || key === 'logMB')
        s[key] = Number(input.value)
      else if (key === 'reconnect' || key === 'logOutput' || key === 'checkDaily') s[key] = input.checked
      else if (
        key === 'limitCPU' ||
        key === 'limitMem' ||
        key === 'limitDisk' ||
        key === 'lineHeight' ||
        key === 'size' ||
        key === 'history' ||
        key === 'opacity'
      ) {
        s[key] = Number(input.value)
        const val = input.nextElementSibling
        if (val) val.textContent = input.value + (key === 'size' ? ' px' : '%')
        if (key === 'opacity') this.preview(pane)
      } else if (key === 'confirmClose' || key === 'remember' || key === 'autoCopy' || key === 'rightPaste')
        s[key] = input.checked
    }
  }
  private preview(pane: HTMLElement) {
    const s = this.draft
    const el = $('.wall-preview', pane)
    el.style.backgroundColor = colors[s.wallpaper] || 'var(--canvas)'
    el.style.color = isLight(s) ? '#152F49' : '#E2EDF8'
    const img = $('.wall-image', el)
    img.style.backgroundImage = imageFor(s.wallpaper, this.custom)
    img.style.opacity = String(s.opacity / 100)
    $$('.wall-option', pane).forEach((btn) =>
      btn.classList.toggle('chosen', btn.dataset.wall === s.wallpaper),
    )
    $('.opacity', pane).hidden = !!colors[s.wallpaper] || !s.wallpaper
  }
  private wallpapers(pane: HTMLElement) {
    const s = this.draft
    const tiles = Object.entries(gallery[this.selectedGroup])
      .map(
        ([key, name]) => `<button data-wall="${key}" class="wall-option">
      <i style='background:${colors[key] || imageFor(key, '', true)} center/cover'>${icon('check')}</i><span>${esc(name)}</span></button>`,
      )
      .join('')
    pane.innerHTML = `<div class="card walls">
      <div class="wall-preview"><div class="wall-image"></div><pre>PS C:\\Users\\User&gt; <b></b></pre></div>
      <div class="opacity">${setting('图片不透明度', range('opacity', 0, 100, s.opacity, '%'))}</div>
      <div class="wall-toolbar">${action('none', 'reset', '无背景', 'secondary')}
      ${this.custom ? action('custom', 'paint', '我的图片', 'secondary') : ''}<span class="stretch"></span>${action('local', 'up', '从电脑选择…', 'secondary')}</div></div>
      <div class="card"><div class="categories">${Object.keys(gallery)
        .map((name) => `<button class="${name === this.selectedGroup ? 'chosen' : ''}">${name}</button>`)
        .join('')}</div>
      <div class="wall-grid">${tiles}</div></div>`
    const choose = (key: string) => {
      s.wallpaper = key
      this.preview(pane)
    }
    $$('.categories button', pane).forEach(
      (b) =>
        (b.onclick = () => {
          this.selectedGroup = b.textContent!
          this.wallpapers(pane)
        }),
    )
    $$('.wall-option', pane).forEach((b) => (b.onclick = () => choose(b.dataset.wall!)))
    $('[data-action=none]', pane).onclick = () => choose('')
    if (this.custom) $('[data-action=custom]', pane).onclick = () => choose('custom')
    $('[data-action=local]', pane).onclick = () =>
      void attempt(async () => {
        const image = await call<string>('pickImage')
        if (image) {
          this.custom = image
          s.wallpaper = 'custom'
          this.wallpapers(pane)
        }
      })
    this.preview(pane)
  }
}
