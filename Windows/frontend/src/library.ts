import { call, blankHost, endpoint, type Host, type Snapshot, type Credential, type Prompt } from './api.ts'
import {
  icon,
  tool,
  action,
  esc,
  checked,
  selected,
  $,
  $$,
  modal,
  field,
  textField,
  toast,
  toggle,
  confirmBox,
  note,
  popup,
  attempt,
} from './ui.ts'

type Hooks = {
  data: () => Snapshot
  reload: () => Promise<void>
  connect: (host: Host) => void
  active: () => string
  ids: () => Set<string>
}
function password(saved: boolean) {
  return `<div class="password"><input type="password" name="password" autocomplete="new-password" placeholder="${saved ? '已记住，留空保持不变' : '连接时输入'}">${tool('show', 'eye', '显示或隐藏密码')}</div>`
}
function keyPicker(file: string) {
  return `<div class="pick"><input name="key" value="${esc(file)}" placeholder="选择 OpenSSH 私钥文件" readonly><button type="button" data-action="pickKey" class="secondary">选择…</button></div>`
}
function watchPassword(f: HTMLFormElement) {
  const btn = $('[data-action=show]', f)
  if (btn)
    btn.onclick = () => {
      const pw = $<HTMLInputElement>('[name=password]', f)
      pw.type = pw.type === 'password' ? 'text' : 'password'
      btn.innerHTML = icon(pw.type === 'password' ? 'eye' : 'hide')
      pw.focus()
    }
}
function wireAuth(f: HTMLFormElement) {
  watchPassword(f)
  const picker = $('[data-action=pickKey]', f)
  picker.onclick = () =>
    void attempt(async () => {
      const v = await call<string>('key')
      if (v) $<HTMLInputElement>('[name=key]', f).value = v
    })
}
function authFields(v: Host | Credential) {
  return `<div class="auth-secret wide">
    <label class="field"><span>密码（选填，填写后保存在本机）</span>${password(v.saved)}</label>
    ${v.saved ? `<label class="checkbox"><input type="checkbox" name="forget">清除已记住的密码</label>` : ''}
  </div>
  <div class="auth-key wide" hidden>${field('私钥文件', keyPicker(v.key))}</div>`
}
function authMethod(key: string) {
  return `<select name="method"><option value="password">密码 / 交互验证</option><option value="key" ${selected(!!key)}>SSH 私钥</option></select>`
}
function authKind(f: HTMLFormElement) {
  return $<HTMLSelectElement>('[name=method]', f).value === 'key'
}
function pickAuth(f: HTMLFormElement, shared = false) {
  const file = authKind(f)
  $('.auth-key', f).hidden = shared || !file
  $('.auth-secret', f).hidden = shared || file
}
function readAuth(f: HTMLFormElement, shared = false) {
  const v = new FormData(f)
  const key = shared || !authKind(f) ? '' : String(v.get('key') || '')
  if (!shared && authKind(f) && !key) throw Error('请选择私钥文件')
  const forget = v.has('forget') || shared || !!key
  return { password: forget ? '' : String(v.get('password') || ''), forget, key }
}
export class Library {
  filter = 'all'
  folded = new Set<string>()
  choice = ''
  private visibleHosts = new Map<string, HTMLElement>()
  private highlighted = new Set<string>()
  constructor(private api: Hooks) {
    $('#query').oninput = () => this.list()
    for (const id of ['stars', 'recent', 'all']) {
      $('#' + id).onclick = () => {
        this.filter = this.filter === id ? 'all' : id
        this.list()
      }
    }
    $('#add').onclick = $('#addSession').onclick = () => void this.edit()
    $('#credentials').onclick = () => void this.credentials()
    $('#library').onclick = () => this.tools($('#library'))
    $('#manage').onclick = () => this.tools($('#manage'))
    $('#choice').onclick = () => {
      const creds = this.api.data().credentials
      popup($('#choice'), [
        { label: '自动选择', icon: 'spark', active: this.choice === '', run: () => this.setChoice('') },
        {
          label: '独立登录',
          icon: 'terminal',
          active: this.choice === 'independent',
          run: () => this.setChoice('independent'),
        },
        ...creds.map((c) => ({
          label: c.name + ' · ' + c.user,
          icon: 'key' as const,
          active: this.choice === c.id,
          run: () => this.setChoice(c.id),
        })),
      ])
    }
    const grip = $('#sideGrip')
    grip.onpointerdown = (e) => {
      if (e.button !== 0) return
      e.preventDefault()
      grip.setPointerCapture(e.pointerId)
      grip.onpointermove = (ev) =>
        document.documentElement.style.setProperty(
          '--side',
          Math.min(innerWidth * 0.36, Math.max(185, ev.clientX)) + 'px',
        )
      grip.onlostpointercapture = () => {
        grip.onpointermove = null
      }
    }
    grip.ondblclick = () => document.documentElement.style.removeProperty('--side')
  }
  setChoice(value: string) {
    const creds = this.api.data().credentials
    const c = creds.find((v) => v.id === value)
    this.choice = c?.id || (value === 'independent' && creds.length ? 'independent' : '')
    const button = $('#choice')
    button.hidden = !creds.length
    button.title = c ? '本次使用 ' + c.name : this.choice ? '独立登录' : '自动选择凭据'
    button.classList.toggle('accent', !!this.choice)
    button.innerHTML = icon(c ? 'key' : this.choice ? 'terminal' : 'key')
  }
  tools(el: HTMLElement) {
    popup(el, [
      { label: '新建会话', icon: 'plus', run: () => this.edit() },
      { label: '公共凭据', icon: 'key', run: () => this.credentials() },
      { label: '导入服务器 CSV', divider: true, icon: 'up', run: () => this.importHosts() },
      { label: '导入 Mac 会话 (.xtp)', icon: 'laptop', run: () => this.importMac() },
      {
        label: '导出服务器 CSV',
        icon: 'down',
        run: async () => {
          if (await call<boolean>('export')) toast('已导出服务器清单，不含密码和私钥')
        },
      },
    ])
  }
  private async importMac() {
    type Preview = { id: string; protected: boolean; count: number; missing: number; examples: string[] }
    let p = await call<Preview | null>('pickMacArchive')
    if (!p) return
    const id = p.id
    try {
      if (p.protected) {
        const ok = await modal({
          title: '打开 Mac 备份',
          icon: 'lock',
          accept: '预览会话',
          body:
            field(
              '备份密码',
              '<input type="password" name="password" autocomplete="new-password" required autofocus>',
            ) + note('此密码仅用于读取本次备份，不会保存。'),
          save: async (f) => {
            const input = $<HTMLInputElement>('[name=password]', f)
            try {
              p = await call<Preview>('previewMac', { id, password: input.value })
            } finally {
              input.value = ''
            }
          },
        })
        if (!ok) return
      }
      let added = 0
      const ok = await modal({
        title: '从 Mac 导入 ' + p.count + ' 个会话',
        icon: 'laptop',
        accept: '合并到本机',
        width: 490,
        body:
          `<p class="prompt-text">${p.examples.map(esc).join('\n')}${p.count > 3 ? '\n…' : ''}</p>` +
          (p.missing
            ? field(
                p.missing + ' 个会话缺少用户名',
                textField('', 'fallback', '统一填写用户名，留空则跳过这些会话'),
              )
            : '') +
          note(
            '仅导入服务器地址、端口、协议、用户名、名称、分组、标签和收藏。重复会话将跳过。密码、私钥和公共凭据需在 Windows 上单独设置。',
          ),
        save: async (f) => {
          added = await call<number>('importMac', { id, text: new FormData(f).get('fallback') || '' })
        },
      })
      if (ok) {
        await this.api.reload()
        toast('已导入 ' + added + ' 个会话，跳过 ' + (p.count - added) + ' 个')
      }
    } finally {
      await call('discardMac', { id })
    }
  }
  async importHosts() {
    if (
      !(await confirmBox(
        '导入服务器清单',
        '请选择 UTF-8 CSV 文件，需要 host 和 user 两列。可选 name、port、protocol、group、tags。已有会话会保留，相同主机、端口、用户名及协议的记录会跳过。',
        '选择 CSV',
      ))
    )
      return
    const n = await call<number>('import')
    if (n >= 0) {
      await this.api.reload()
      toast(`已导入 ${n} 台服务器`)
    }
  }
  list() {
    this.setChoice(this.choice)
    const { hosts } = this.api.data(),
      live = this.api.ids(),
      active = this.api.active()
    const q = $<HTMLInputElement>('#query').value.trim().toLowerCase()
    let filtered = hosts.filter(
      (h) =>
        (this.filter === 'all' || (this.filter === 'stars' ? h.starred : h.last)) &&
        (!q || [h.name, h.host, h.user, h.group, h.tags].join(' ').toLowerCase().includes(q)),
    )
    if (this.filter === 'recent') filtered = filtered.sort((a, b) => b.last - a.last)
    const root = $('#hosts')
    $('#total').textContent = String(hosts.length)
    for (const name of ['stars', 'recent']) {
      $('#' + name).classList.toggle('chosen', this.filter === name)
      $('#' + name + ' .count').textContent = String(
        hosts.filter((h) => (name === 'stars' ? h.starred : h.last)).length || '',
      )
    }
    this.visibleHosts.clear()
    this.highlighted = new Set([...live, active])
    if (!filtered.length) {
      root.innerHTML = `<div class="empty-list">${icon('closed')}<span>${hosts.length ? '没有匹配的会话' : '暂无保存的会话'}</span>${hosts.length ? '' : action('import', 'up', '导入会话', 'link')}</div>`
      const imp = $('[data-action=import]', root)
      if (imp) imp.onclick = () => void attempt(() => this.importHosts())
      return
    }
    const entries = new Map<string, Host[]>()
    for (const h of filtered) {
      const group = this.filter === 'recent' ? '' : h.group
      if (!entries.has(group)) entries.set(group, [])
      entries.get(group)!.push(h)
    }
    const byID = new Map(filtered.map((h) => [h.id, h]))
    const scroll = root.scrollTop
    root.innerHTML = Array.from(entries.entries())
      .map(([group, list]) => {
        const closed = !q && this.folded.has(group)
        const header = group
          ? `<button class="group-title" data-group="${esc(group)}">${icon(closed ? 'next' : 'chevron')}${icon(closed ? 'closed' : 'open')}<span>${esc(group)}</span><small>${list.length}</small></button>`
          : ''
        return (
          header +
          (closed
            ? ''
            : list
                .map(
                  (
                    h,
                  ) => `<div role="button" tabindex="0" class="host ${h.id === active ? 'chosen' : ''} ${group ? 'nested' : ''}" data-host="${h.id}" title="${esc(h.name + '  ·  ' + endpoint(h))}">
        <i class="dot ${live.has(h.id) ? 'live' : ''}"></i><span>${esc(h.name)}</span>${h.starred ? icon('star') : ''}${tool('menu', 'more', '会话操作')}</div>`,
                )
                .join(''))
        )
      })
      .join('')
    for (const row of $$('[data-host]', root)) this.visibleHosts.set(row.dataset.host!, row)
    root.scrollTop = scroll
    root.onclick = (e) => {
      const target = e.target as Element
      const group = target.closest<HTMLElement>('[data-group]')?.dataset.group
      if (group) {
        if (this.folded.has(group)) this.folded.delete(group)
        else this.folded.add(group)
        this.list()
        return
      }
      const row = target.closest<HTMLElement>('[data-host]')
      const item = byID.get(row?.dataset.host || '')
      if (!item) return
      if (target.closest('button')) this.hostMenu(item, target.closest('button')!)
      else this.api.connect(item)
    }
    root.onkeydown = (e) => {
      if (e.key === 'Enter' && (e.target as HTMLElement).matches('[data-host]'))
        (e.target as HTMLElement).click()
    }
    root.oncontextmenu = (e) => {
      const item = byID.get((e.target as HTMLElement).closest<HTMLElement>('[data-host]')?.dataset.host || '')
      if (item) {
        e.preventDefault()
        this.hostMenu(item, e)
      }
    }
  }
  highlight() {
    const live = this.api.ids(),
      active = this.api.active()
    // A focus change only touches open or previously highlighted sessions.
    const updated = new Set([...live, active])
    for (const id of new Set([...this.highlighted, ...updated])) {
      const row = this.visibleHosts.get(id)
      if (!row) continue
      row.classList.toggle('chosen', id === active)
      $('.dot', row).classList.toggle('live', live.has(id))
    }
    this.highlighted = updated
  }
  hostMenu(h: Host, el: HTMLElement | MouseEvent) {
    popup(el, [
      { label: '连接', icon: 'connect', run: () => this.api.connect(h) },
      { label: '编辑会话', icon: 'edit', run: () => this.edit(h) },
      {
        label: h.starred ? '取消收藏' : '加入收藏',
        icon: 'star',
        run: async () => {
          await call('saveHost', { host: { ...h, starred: !h.starred } })
          await this.api.reload()
        },
      },
      { label: '复制地址', icon: 'copy', run: () => window.runtime.ClipboardSetText(endpoint(h)) },
      {
        label: '删除会话',
        icon: 'trash',
        danger: true,
        divider: true,
        run: async () => {
          if (
            !(await confirmBox(
              '删除会话？',
              '将删除「' + h.name + '」及其单独保存的密码。已打开的终端会保留。',
              '删除',
              true,
            ))
          )
            return
          await call('remove', { kind: 'host', id: h.id })
          await this.api.reload()
        },
      },
    ])
  }
  async edit(value?: Host, protocol: Host['protocol'] = 'ssh') {
    const { credentials, hosts } = this.api.data()
    const h = value || { ...blankHost(), protocol, credential: credentials.find((c) => c.default)?.id || '' }
    const groups = Array.from(new Set(hosts.map((v) => v.group).filter(Boolean)))
    let connect = false,
      saved: Host | undefined
    const ok = await modal({
      title: h.id ? '编辑会话' : '新建会话',
      icon: 'server',
      width: 555,
      accept: '保存',
      body: `<div class="form-grid">
        ${field('会话名称', textField(h.name, 'name', '留空则使用主机地址'))}
        ${field(
          '协议',
          `<select name="protocol">${[
            ['ssh', 'SSH'],
            ['sftp', 'SFTP'],
            ['ftp', 'FTP'],
            ['ftps', 'FTPS · 显式 TLS'],
          ]
            .map(([id, label]) => `<option value="${id}" ${selected(h.protocol === id)}>${label}</option>`)
            .join('')}</select>`,
        )}
        ${field('主机', textField(h.host, 'host', 'IP 地址或域名', 'required autofocus'))}
        ${field('端口', textField(String(h.port), 'port', '', 'type="number" min="1" max="65535" required'))}
        ${credentials.length ? field('公共凭据', `<select name="credential"><option value="">独立登录</option>${credentials.map((c) => `<option value="${c.id}" ${selected(h.credential === c.id)}>${esc(c.name + ' · ' + c.user)}</option>`).join('')}</select>`, true) : ''}
        ${field('用户名', textField(h.user, 'user', '登录账号', 'required'))}
        ${field('认证方式', authMethod(h.key))}
        ${authFields(h)}
        ${field('分组', textField(h.group, 'group', '输入或选择分组', 'list="groups"') + `<datalist id="groups">${groups.map((g) => `<option value="${esc(g)}"></option>`).join('')}</datalist>`)}
        ${field('标签', textField(h.tags, 'tags', '多个标签可用空格分隔'))}
        <label class="checkbox"><input type="checkbox" name="starred" ${checked(h.starred)}>加入收藏</label>
        <label class="checkbox"><input type="checkbox" name="connect" ${checked(!h.id)}>保存后立即连接</label>
        </div>`,
      init: (f) => {
        const proto = $<HTMLSelectElement>('[name=protocol]', f),
          cred = $<HTMLSelectElement>('[name=credential]', f)
        const user = $<HTMLInputElement>('[name=user]', f),
          method = $<HTMLSelectElement>('[name=method]', f)
        const update = () => {
          const ftp = proto.value.startsWith('ftp')
          if (cred) {
            cred.disabled = ftp
            cred.closest('label')!.hidden = ftp
          }
          const c = !ftp && cred ? credentials.find((v) => v.id === cred.value) : undefined
          if (c) {
            user.value = c.user
            method.value = c.key ? 'key' : 'password'
          }
          if (ftp) method.value = 'password'
          user.readOnly = !!c
          method.disabled = !!c || ftp
          pickAuth(f, !!c)
        }
        proto.onchange = () => {
          const port = $<HTMLInputElement>('[name=port]', f)
          if (['21', '22'].includes(port.value)) port.value = proto.value.startsWith('ftp') ? '21' : '22'
          update()
        }
        if (cred)
          cred.onchange = () => {
            user.value = h.user
            method.value = h.key ? 'key' : 'password'
            update()
          }
        method.onchange = update
        wireAuth(f)
        update()
        $<HTMLInputElement>('[name=host]', f).focus()
      },
      save: async (f) => {
        const data = new FormData(f),
          v = (key: string) => String(data.get(key) || '').trim()
        const auth = readAuth(f, !!v('credential'))
        const host = {
          ...h,
          protocol: v('protocol'),
          name: v('name'),
          host: v('host'),
          port: Number(v('port')),
          user: v('user'),
          credential: v('credential'),
          key: auth.key,
          tags: v('tags'),
          group: v('group'),
          starred: data.has('starred'),
        }
        saved = await call<Host>('saveHost', { host, ...auth })
        connect = data.has('connect')
      },
    })
    if (ok && saved) {
      this.filter = 'all'
      $<HTMLInputElement>('#query').value = ''
      await this.api.reload()
      if (connect) this.api.connect(saved)
      else toast('会话已保存')
    }
  }
  async credentials() {
    const { credentials, hosts } = this.api.data()
    let next: (() => Promise<void>) | undefined
    await modal({
      title: '公共凭据',
      icon: 'key',
      width: 565,
      only: true,
      accept: '完成',
      body:
        note('多台服务器共用同一套账号时，可在这里统一管理。独立登录无需配置。') +
        `<div class="credentials">${credentials
          .map(
            (
              c,
            ) => `<div class="cred-row">${icon('group')}<div><b>${esc(c.name)}</b>${c.default ? '<em>默认</em>' : ''}
      <small>${esc(c.user)} · ${c.key ? '私钥' : c.saved ? '已记住密码' : '连接时输入'} · 已关联 ${hosts.filter((h) => h.credential === c.id).length} 台</small></div>
      ${tool('edit', 'edit', '编辑')}${tool('delete', 'trash', '删除', 'red')}</div>`,
          )
          .join('')}</div>${action('add', 'plus', '添加公共凭据', 'secondary')}`,
      init: (f, finish) => {
        $('[data-action=add]', f).onclick = () => {
          next = () => this.credential()
          finish(false)
        }
        $$('.cred-row', f).forEach((row, i) => {
          const c = credentials[i]
          $('[data-action=edit]', row).onclick = () => {
            next = () => this.credential(c)
            finish(false)
          }
          $('[data-action=delete]', row).onclick = () => {
            next = async () => {
              if (
                await confirmBox(
                  '删除凭据「' + c.name + '」？',
                  '关联会话将改为独立登录，已连接的终端不受影响。',
                  '删除',
                  true,
                )
              ) {
                await call('remove', { kind: 'credential', id: c.id })
                await this.api.reload()
              }
            }
            finish(false)
          }
        })
      },
    })
    if (next) {
      await attempt(next)
      await this.credentials()
    }
  }
  async credential(value?: Credential) {
    const c = value || { id: '', name: '', user: '', key: '', ranges: '', default: false, saved: false }
    if (
      await modal({
        title: value ? '编辑公共凭据' : '添加公共凭据',
        icon: 'key',
        width: 490,
        accept: '保存',
        body: `<div class="form-grid">
        ${field('凭据名称', textField(c.name, 'name', '便于区分的名称', 'required'), true)}
        ${field('用户名', textField(c.user, 'user', '账号', 'required'))}${field('认证方式', authMethod(c.key))}
        ${authFields(c)}
        <div class="wide">${toggle('default', '设为默认', c.default, '新建 SSH 和 SFTP 会话时预选此凭据。')}</div>
        <details class="wide" ${c.ranges ? 'open' : ''}><summary>按 IP 自动选择（可选）</summary>
        ${field('仅在信任的 IP 或网段内使用', textField(c.ranges, 'ranges', '192.0.2.10, 192.0.2.128/25'))}</details>
      </div>`,
        init: (f) => {
          wireAuth(f)
          pickAuth(f)
          $('[name=method]', f).onchange = () => pickAuth(f)
        },
        save: async (f) => {
          const data = new FormData(f),
            auth = readAuth(f)
          const credential = {
            ...c,
            name: data.get('name'),
            user: data.get('user'),
            key: auth.key,
            ranges: data.get('ranges'),
            default: data.has('default'),
          }
          await call('saveCredential', { credential, ...auth })
        },
      })
    )
      await this.api.reload()
  }
}

export async function ask(p: Prompt) {
  const simple = ['trust', 'plaintext', 'default'].includes(p.type)
  const secure = !['user', 'visible'].includes(p.type)
  const okButton: Record<string, string> = { trust: '信任并连接', plaintext: '继续连接', default: '使用凭据' }
  let value = '',
    remember = false,
    independent = false
  const ok = await modal({
    title: p.title,
    icon: p.type === 'trust' ? 'shield' : p.type === 'plaintext' ? 'alert' : 'key',
    width: 475,
    danger: p.type === 'plaintext',
    accept: okButton[p.type] || '确定',
    body: `<p class="prompt-text">${esc(p.hint)}</p>${simple ? '' : `<div class="password"><input name="password" type="${secure ? 'password' : 'text'}" autocomplete="new-password" autofocus spellcheck="false" aria-label="验证信息">${secure ? tool('show', 'eye', '显示或隐藏') : ''}</div>`}
      ${p.canRemember ? `<label class="checkbox remember"><input name="remember" type="checkbox" ${checked(p.remember)}>登录成功后记住密码</label>` : ''}
      ${p.type === 'default' ? action('independent', 'terminal', '本次独立登录', 'link') : ''}`,
    init: (f, finish) => {
      watchPassword(f)
      if (p.type === 'default')
        $('[data-action=independent]', f).onclick = () => {
          independent = true
          finish(true)
        }
    },
    save: (f) => {
      const d = new FormData(f)
      value = String(d.get('password') || '')
      remember = d.has('remember')
    },
  })
  await call('reply', {
    answer: { token: p.token, accept: ok, value: independent ? 'independent' : value, remember },
  })
}
