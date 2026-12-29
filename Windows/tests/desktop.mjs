import { chromium, firefox } from 'playwright'
import assert from 'node:assert/strict'
import fs from 'node:fs/promises'
import path from 'node:path'
import { filterTest } from './preview6.mjs'
import { densityTest, directoryViewTest } from './preview8.mjs'
import { compactWindow, liveWindow, manyTabs, narrowPage } from './preview9.mjs'
import { preview4 } from './preview4.mjs'
import { windowTest, filesTest, checksTest, extrasTest } from './preview5.mjs'
import net from 'node:net'
import { execFileSync } from 'node:child_process'
const { XTP_UI_URL: url, XTP_UI_TOKEN: token, XTP_UI_DIR: dir } = process.env
assert.ok(url?.startsWith('http://127.0.0.1:') && dir && token)
const screenshots = process.env.XTP_SCREEN_DIR || 'out/screens'
await fs.mkdir(screenshots, { recursive: true })
const engine = process.env.XTP_BROWSER === 'firefox' ? firefox : chromium
const home = path.join(dir, 'web-home')
await fs.mkdir(path.join(home, 'Library/Application Support/Firefox/Profiles'), { recursive: true })
for (const name of ['Desktop', 'Downloads', 'Documents', 'Movies', 'Music', 'Pictures'])
  await fs.mkdir(path.join(home, name), { recursive: true })
const browser = await engine.launch({
  headless: true,
  args: engine === chromium ? ['--run-all-compositor-stages-before-draw'] : [],
  env: { ...process.env, HOME: home, CFFIXED_USER_HOME: home },
})
const ctx = await browser.newContext({
  viewport: { width: 1400, height: 875 },
  deviceScaleFactor: 1,
  locale: 'zh-CN',
})
const page = await ctx.newPage()
page.setDefaultTimeout(6000)
const errors = []
page.on('pageerror', (e) => {
  errors.push(e.message)
  console.error(e.message)
})
page.on('console', (m) => {
  if (m.type() === 'error') console.log(m.text().slice(0, 240))
})
// Exercise the Wails production runtime and binding/response protocol.
// Only the native transport is replaced with a token-protected loopback.
const wailsPath = execFileSync('go', ['list', '-m', '-f', '{{.Dir}}', 'github.com/wailsapp/wails/v2'], {
  encoding: 'utf8',
}).trim()
const runtime = await fs.readFile(
  path.join(wailsPath, 'internal/frontend/runtime/runtime_prod_desktop.js'),
  'utf8',
)
const setup = (session) => {
  const invoke = async (action, data = '{}') => {
    const res = await fetch('/lab', {
      method: 'POST',
      headers: { 'X-XTP-Test': session },
      body: JSON.stringify({ action, data }),
    })
    const reply = await res.json()
    if (reply.error) throw new Error(reply.error)
    return reply.data
  }
  let clipboard = '', maximized = false
  window.wailsbindings = JSON.stringify({
    main: { [location.search === '?aux' ? 'Satellite' : 'Desktop']: { Call: {}, Poll: {} } },
  })
  window.WailsInvoke = async (message) => {
    if (message === 'Wt') {
      maximized = !maximized
      window.dispatchEvent(new Event('resize'))
      return
    }
    if (!message.startsWith('C')) return
    const { name, args = [], callbackID: callbackid } = JSON.parse(message.slice(1))
    let result, error
    try {
      if (name === 'main.Desktop.Poll') result = await invoke('poll')
      else if (name === 'main.Satellite.Poll') result = await invoke('aux-poll')
      else if (name === 'main.Satellite.Call') result = await invoke('aux-' + args[0], args[1])
      else if (name === 'main.Desktop.Call') result = await invoke(...args)
      else if (name === ':wails:WindowIsMaximised') result = maximized
      else if (name === ':wails:ClipboardGetText') result = clipboard
      else if (name === ':wails:ClipboardSetText') {
        clipboard = args[0]
        result = true
      } else throw Error('Unknown Wails call ' + name)
    } catch (e) {
      error = e.message
    }
    window.wails.Callback(JSON.stringify({ callbackid, result, error }))
  }
}
await page.context().addInitScript({
  content:
    '(' +
    setup.toString() +
    ')(' +
    JSON.stringify(token) +
    ');\n' +
    runtime +
    '\nwindow.wails.flags.enableWailsDragAndDrop=true;',
})
const $ = (s) => page.locator(s)
const wait = (ms) => page.waitForTimeout(ms)
const shot = async (name) => {
  await page.mouse.move(2, 1)
  await wait(190)
  if (process.env.XTP_NO_SHOTS !== '1')
    await page.screenshot({ path: path.join(screenshots, name + '.png'), timeout: 5000 })
}
// Drop the transport from outside the client. Keep the same test host,
// fingerprint and account so the next login exercises the real retry path.
const labLinks = new Set()
const dropLab = () => {
  for (const socket of labLinks) socket.destroy()
}
let labPort
const relay = net.createServer((client) => {
  const server = net.connect(labPort, '127.0.0.1')
  const stop = () => {
    labLinks.delete(client)
    client.destroy()
    server.destroy()
  }
  labLinks.add(client)
  for (const s of [client, server]) {
    s.on('error', stop)
    s.on('close', stop)
  }
  client.pipe(server).pipe(client)
})
try {
  await page.goto(url)
  await $('body.ready').waitFor()
  await shot('01-home')
  await densityTest(page)
  await compactWindow(page, shot)
  await $('#local').click()
  await $('[data-tab][data-state=ready]').waitFor()
  const screen = $('.xterm-screen')
  await screen.hover()
  await page.keyboard.down('Control')
  await page.mouse.wheel(0, -95)
  await page.keyboard.up('Control')
  await page.waitForFunction(() => document.querySelector('[data-size]').textContent === '14 px')
  await $('#nav [data-action=settings]').click()
  await $('[data-layout-size=standard]').click()
  await $('.settings-body [data-action=cancel]').click()
  assert.equal(await $('[data-size]').textContent(), '14 px')
  await page.keyboard.press('Control+0')
  await page.waitForFunction(() => document.querySelector('[data-size]').textContent === '13 px')
  await page.keyboard.type('echo desktop-ok')
  await page.keyboard.press('Enter')
  await page
    .getByText('desktop-ok', { exact: true })
    .last()
    .waitFor({ timeout: 2500 })
    .catch(() => {})
  await shot('02-local')
  assert.equal(await $('.xterm').count(), 1)
  assert.match(await $('.xterm-rows').innerText(), /desktop-ok/)
  await liveWindow(page, shot)
  await windowTest(page, shot, url)
  // Exercise the actual xterm.js key handler, Wails bridge and test PTY.
  if (process.platform !== 'win32' && (await fs.stat('/bin/bash').catch(() => null))?.isFile()) {
    await fs.writeFile(
      path.join(dir, 'page-keys.rc'),
      [
        'PS1="xtp> "',
        'history -c',
        "history -s 'ss -lntp'",
        'history -s pwd',
        "history -s 'ss -ti | vim -'",
        "history -s 'echo ss'",
        `bind '"\\e[5~": history-search-backward'`,
        `bind '"\\e[6~": history-search-forward'`,
        '',
      ].join('\n'),
    )
    const waitLine = (line) =>
      page.waitForFunction(
        (expected) =>
          Array.from(document.querySelectorAll('.xterm-rows > div')).some(
            (row) => row.textContent.replaceAll('\u00a0', ' ').trimEnd() === expected,
          ),
        line,
      )
    const home = `'${dir.replaceAll("'", "'\\''")}'`
    await page.keyboard.type(
      `HOME=${home} INPUTRC=/dev/null /bin/bash --noprofile --rcfile ${home}/page-keys.rc -i`,
    )
    await page.keyboard.press('Enter')
    await waitLine('xtp>')
    await page.keyboard.type('ss')
    await waitLine('xtp> ss')
    await page.keyboard.press('PageUp')
    await waitLine('xtp> ss -ti | vim -')
    await page.keyboard.press('PageUp')
    await waitLine('xtp> ss -lntp')
    await page.keyboard.press('PageDown')
    await waitLine('xtp> ss -ti | vim -')
    await page.keyboard.press('Control+e')
    await page.keyboard.press('Control+u')
    await waitLine('xtp>')
    await page.keyboard.type('exit')
    await page.keyboard.press('Enter')
    console.log('Passed PageUp/PageDown prefix history through xterm.js and Bash')
  }
  await page.keyboard.type('i=0; while [ "$i" -lt 2500 ]; do echo "row-$i"; i=$((i+1)); done')
  await page.keyboard.press('Enter')
  await page.waitForFunction(() => document.querySelector('.xterm-rows').innerText.includes('row-2499'))
  await page.keyboard.press('Shift+PageUp')
  await page.waitForFunction(() => !document.querySelector('.xterm-rows').innerText.includes('row-2499'))
  await page.keyboard.press('Shift+PageDown')
  await page.waitForFunction(() => document.querySelector('.xterm-rows').innerText.includes('row-2499'))
  await page.keyboard.type('echo after-load')
  await page.keyboard.press('Enter')
  await page.waitForFunction(() => document.querySelector('.xterm-rows').innerText.includes('after-load'))
  console.log('Passed zoom, 2500 output rows and new input through Wails bindings')
  await page.keyboard.type('echo /home/storage/log:8080')
  await page.keyboard.press('Enter')
  await page.waitForFunction(() =>
    document.querySelector('.xterm-rows').innerText.includes('/home/storage/log:8080'),
  )
  const word = $('.xterm-rows > div').filter({ hasText: '/home/storage/log:8080' }).last()
  const box = await word.boundingBox()
  await page.mouse.dblclick(box.x + 66, box.y + box.height / 2)
  await page.waitForFunction(
    async () => (await window.runtime.ClipboardGetText()) === '/home/storage/log:8080',
  )
  await page.evaluate(() => window.runtime.ClipboardSetText('echo pasted-by-right-button'))
  await screen.click({ button: 'right' })
  await page.keyboard.press('Enter')
  await page.waitForFunction(() =>
    document.querySelector('.xterm-rows').innerText.includes('pasted-by-right-button'),
  )
  console.log('Passed double-click path selection, auto copy and right-click paste')
  await $('#nav [data-action=settings]').click()
  await $('.settings-nav [data-action="2"]').click()
  await shot('03-settings')
  await page.getByRole('button', { name: '原神' }).click()
  await $('[data-wall=liyue]').click()
  await $('.settings-nav [data-action="8"]').click()
  await $('[name=logOutput]').check()
  await $('.settings-nav [data-action="7"]').click()
  const copyReport = $('[data-action=copyReport]')
  if (process.env.XTP_STANDALONE_LAB === '1') {
    const about = await $('.settings-body').innerText()
    assert.match(about, /完整绿色版/)
    assert.match(about, /内置 WebView2/)
    assert.match(about, /Data/)
    assert.doesNotMatch(about, /LOCALAPPDATA|安装程序|应用更新/)
    assert.equal(await $('[data-action=checkUpdate], [name=checkDaily], [name=updateTrack]').count(), 0)
    await page.waitForFunction(() => !document.querySelector('#alerts .toast'))
    await shot('standalone-about')
    console.log('Passed standalone version, profile, manual upgrades and no update controls')
  } else {
    await $('[data-action=checkUpdate]').click()
    await $('[data-action=downloadUpdate]').click()
    await $('dialog [type=submit]').click()
    await $('[data-action=installUpdate]').waitFor()
    assert.match(await $('[data-update-message]').innerText(), /已校验/)
    await $('.settings-nav [data-action="6"]').click()
    await $('[data-action=listPoints]').click()
    await $('.point-row').first().waitFor()
    assert.match(await $('.point-row').first().innerText(), /2\.0\.1/)
    await $('.settings-nav [data-action="7"]').click()
    console.log('Passed simulated release UI, package integrity and recovery point lookup')
  }
  assert.equal(await copyReport.isVisible(), false)
  await $('[data-action=check]').click()
  await copyReport.waitFor()
  await copyReport.click()
  assert.equal(await page.evaluate(() => window.runtime.ClipboardGetText()), '测试环境\n临时资料库读写通过')
  console.log('Passed isolated profile check and optional report copy (test transport)')
  await $('.settings-body [data-action=cancel]').click()
  assert.equal(await $('#settings').isVisible(), false)
  assert.ok(!(await $('html').getAttribute('style')).includes('liyue'))
  const btn = (label) => page.getByRole('button', { name: label, exact: true })
  const act = (a) => $('dialog [data-action="' + a + '"]')
  const dialog = () => $('dialog[open]')
  const terms = () => $('.tab-view:not([hidden]) .xterm-rows')
  const focusTab = (i) => $('[data-tab]').nth(i)
  const addLocal = async () => {
    const n = await $('[data-tab]').count()
    await $('#local').click()
    await $('[data-tab][data-state=ready]').nth(n).waitFor()
  }
  const drag = async (source, dest, fx, fy) => {
    await source.scrollIntoViewIfNeeded()
    const start = await source.boundingBox(),
      end = await dest.boundingBox()
    await page.mouse.move(start.x + start.width * 0.36, start.y + start.height * 0.5)
    await page.mouse.down()
    await page.mouse.move(end.x + end.width * fx, end.y + end.height * fy, { steps: 14 })
    await page.mouse.up()
    await wait(90)
    assert.equal(await $('.drop-guide').count(), 0)
  }
  const command = $('#command')
  await screen.click()
  await page.keyboard.press('Control+Shift+e')
  assert.equal(await command.evaluate((el) => el === document.activeElement), true)
  for (const text of ['echo match-old', 'pwd', 'echo match-new', 'echo other']) {
    await command.fill(text)
    await command.press('Enter')
    await page.waitForFunction(() => !document.querySelector('#command').value)
  }
  await command.fill('echo match-draft')
  await command.evaluate((el) => el.setSelectionRange(10, 10))
  for (const [key, expected] of [
    ['PageUp', 'echo match-new'],
    ['PageUp', 'echo match-old'],
    ['PageDown', 'echo match-new'],
    ['PageDown', 'echo match-draft'],
    ['ArrowUp', 'echo other'],
    ['Escape', 'echo match-draft'],
  ]) {
    await command.press(key)
    assert.equal(await command.inputValue(), expected)
  }
  assert.equal(await command.evaluate((el) => el.selectionStart), 10)
  assert.doesNotMatch(await terms().innerText(), /match-draft/)
  await command.fill('first\nsecond')
  await command.press('PageUp')
  assert.equal(await command.inputValue(), 'first\nsecond')
  await command.fill('draft for tab one')
  await addLocal()
  assert.equal(await command.inputValue(), '')
  await command.fill('draft for tab two')
  await focusTab(0).click()
  assert.equal(await command.inputValue(), 'draft for tab one')
  await command.fill('')
  await focusTab(1).click()
  assert.equal(await command.inputValue(), 'draft for tab two')
  await command.fill('')
  console.log('Passed composer prefix search, non-submission, full draft and separate tab drafts')
  await addLocal()
  const order = () => $('[data-tab]').evaluateAll((list) => list.map((v) => v.dataset.tab))
  const [one, two, three] = await order()
  await drag(focusTab(0), $('.tab-list'), 0.96, 0.4)
  assert.deepEqual(await order(), [two, three, one])
  await drag(focusTab(0), $('.pane-body'), 0.96, 0.54)
  assert.equal(await $('.pane').count(), 2)
  await drag(focusTab(0), $('.pane-body').nth(1), 0.5, 0.96)
  assert.equal(await $('.pane').count(), 3)
  assert.equal(await terms().count(), 3)
  for (const pane of await $('.pane-body').all()) {
    await pane.click({ position: { x: 60, y: 60 } })
    await page.keyboard.type('echo functional')
    await page.keyboard.press('Enter')
  }
  await wait(220)
  for (const term of await terms().all()) assert.match(await term.innerText(), /functional/)
  await $('.divider').first().dblclick()
  await $('#scope').click()
  await $('input[value=all]').check()
  await btn('应用').click()
  await $('#command').fill('echo broadcast-ok')
  await $('#send').click()
  assert.equal(await $('.confirm-targets>div').count(), 3)
  await $('dialog [type=submit]').click()
  await wait(220)
  for (const term of await terms().all()) assert.match(await term.innerText(), /broadcast-ok/)
  assert.equal(await $('#scope').innerText(), '当前会话')
  await $('#syncInput').click()
  await $('input[value=visible]').check()
  assert.equal(await $('.batch [name=id]:checked').count(), 3)
  await btn('开始同步').click()
  await page.keyboard.type('echo synced-all')
  await page.keyboard.press('Enter')
  await page.waitForFunction(
    () =>
      [...document.querySelectorAll('.xterm-rows')].filter((el) => el.innerText.includes('synced-all'))
        .length === 3,
  )
  await page.keyboard.press('Control+Shift+y')
  assert.equal(await $('#syncInput').getAttribute('aria-pressed'), 'false')
  await page.keyboard.type('echo only-one')
  await page.keyboard.press('Enter')
  await wait(220)
  assert.equal((await terms().allInnerTexts()).filter((text) => text.includes('only-one')).length, 1)
  console.log('Passed keyboard fan-out and one-shot batch reset')
  await $('[data-tab] [data-action=close]').first().click()
  await $('dialog [name=remember]').check()
  await $('dialog [type=submit]').click()
  await wait(180)
  assert.equal(await $('.pane').count(), 2)
  await $('[data-tab] [data-action=close]').first().click()
  assert.equal(await $('.pane').count(), 1)
  await $('[data-tab] [data-action=close]').first().click()
  assert.equal(await $('.pane').count(), 0)
  await $('#welcome').waitFor()
  await addLocal()
  await command.press('ArrowUp')
  assert.equal(await command.inputValue(), '')
  await $('[data-tab] [data-action=close]').first().click()
  await $('#welcome').waitFor()
  console.log('Passed drag-to-end, nested dock, focus, batch and close')
  await manyTabs(page, shot, addLocal)
  const p4 = preview4(page, shot)
  await p4.look()
  if (process.env.XTP_STRESS === '1' && engine === chromium) {
    const { loadTest } = await import('./load.mjs')
    await loadTest(page, addLocal, drag)
  }
  await $('#alerts .toast').first().waitFor({ state: 'detached' })
  await $('#theme').click()
  await $('html[data-theme=light]').waitFor()
  await page.setViewportSize({ width: 945, height: 613 })
  await shot('04-light')
  await $('#addSession').click()
  await narrowPage(page, shot, 'new', ['dialog', '.modal-body', 'dialog footer'])
  await shot('05-new')
  assert.ok(await $('dialog [type=submit]').isVisible())
  await $('dialog header button').click()
  await page.setViewportSize({ width: 1400, height: 875 })
  await $('#theme').click()
  await $('#nav [data-action=settings]').click()
  await $('.settings-nav [data-action="2"]').click()
  await page.getByRole('button', { name: '原神' }).click()
  await $('[data-wall=liyue]').click()
  await $('.settings-nav [data-action="8"]').click()
  assert.equal(await $('[name=logOutput]').isChecked(), false)
  await $('[name=logOutput]').check()
  await $('.settings-body [data-action=done]').click()
  await $('#settings').waitFor({ state: 'hidden' })
  assert.ok((await $('html').getAttribute('style')).includes('liyue'))
  if (process.env.XTP_LAB_PY) {
    const read = (file) => fs.readFile(path.join(dir, file), 'utf8')
    labPort = Number(await read('port'))
    await new Promise((resolve, reject) => relay.once('error', reject).listen(0, '127.0.0.1', resolve))
    const port = relay.address().port
    await $('#addr').fill('tester@127.0.0.1:' + port)
    await $('#addr').press('Enter')
    await $('dialog').waitFor()
    assert.match(await $('dialog h2').innerText(), /指纹/)
    await $('dialog [type=submit]').click()
    await $('dialog input[type=password]').fill(await read('password'))
    await $('dialog [type=submit]').click()
    await $('[data-tab][data-state=ready]').waitFor()
    await $('div.host').waitFor()
    await wait(140)
    assert.match(await terms().innerText(), /tester@lab/)
    await page.keyboard.type('cd /')
    await page.keyboard.press('Enter')
    await $('[data-tab] .tab-label').dblclick()
    await $('[data-tab][data-state=ready]').nth(1).waitFor()
    assert.equal(await dialog().count(), 0)
    await drag(focusTab(0), $('.pane-body'), 0.97, 0.3)
    assert.equal(await $('.pane').count(), 2)
    await shot('06-split')
    if (engine === chromium) {
      const session = await page.context().newCDPSession(page)
      try {
        for (const [deviceScaleFactor, width, height] of [
          [1.25, 920, 600],
          [1.5, 920, 600],
          [2, 1400, 875],
          [1, 1400, 875],
        ]) {
          await session.send('Emulation.setDeviceMetricsOverride', {
            deviceScaleFactor,
            width,
            height,
            mobile: false,
          })
          await page.waitForFunction((scale) => window.devicePixelRatio === scale, deviceScaleFactor)
          await page.waitForFunction(() => {
            const screens = [...document.querySelectorAll('.pane .xterm-screen')].filter(
              (el) => el.clientWidth,
            )
            return (
              screens.length === 2 &&
              screens.every((el) => {
                const b = el.getBoundingClientRect()
                const f = el.closest('.terminal-frame').getBoundingClientRect()
                return (
                  b.width > 180 &&
                  b.height > 120 &&
                  b.right <= f.right + 1 &&
                  b.bottom <= f.bottom + 1 &&
                  f.right <= innerWidth + 1 &&
                  f.bottom <= innerHeight + 1 &&
                  f.width - b.width < 64 &&
                  f.height - b.height < 60
                )
              })
            )
          })
        }
        console.log('Passed 100%, 125%, 150%, 200% split pane DPI and small window fit')
      } finally {
        await session.send('Emulation.clearDeviceMetricsOverride')
        await session.detach()
      }
    }
    await p4.forwards()
    await checksTest(page, shot, dir)
    await $('#nav [data-action=transfer]').click()
    await $('.file-row').first().waitFor()
    const fileSelectors = ['#transfer', '#transfer .page-head', '.remote-side .path-bar', '.directory-bar', '.remote-grid']
    await narrowPage(page, shot, 'transfer', fileSelectors)
    await $('#localToggle').click()
    await $('#localBrowser .local-grid').waitFor()
    await narrowPage(page, shot, 'dual', [...fileSelectors, '#localBrowser', '.local-grid'])
    await $('#localToggle').click()
    await $('#localBrowser').waitFor({ state: 'hidden' })
    await directoryViewTest(page, dir, shot)
    await $('#transfer [data-action=upload]').click()
    await $('.file-row').filter({ hasText: 'UI upload.txt' }).waitFor()
    await $('.file-row').filter({ hasText: 'UI upload.txt' }).locator('[data-action=download]').click()
    await wait(450)
    assert.equal(await read('download-UI upload.txt'), 'hello 你好')
    const uploaded = $('.file-row').filter({ hasText: 'UI upload.txt' })
    await uploaded.locator('[data-action=open]').dblclick()
    assert.equal(await $('#editor').inputValue(), 'hello 你好')
    await p4.editor()
    await $('#editor').fill('已修改\n<script>保留为原文</script>')
    await shot('11-editor')
    await $('#editor').press('Control+s')
    await $('.diff-line.added').first().waitFor()
    await shot('18-diff')
    assert.equal(await $('.diff-line script').count(), 0)
    await btn('继续编辑').click()
    await $('#editor').press('Control+s')
    await btn('确认写入').click()
    await $('#editor').waitFor({ state: 'hidden' })
    assert.equal(await read('remote/UI upload.txt'), '已修改\n<script>保留为原文</script>')
    await uploaded.locator('[data-action=fileMenu]').click()
    await page.getByRole('menuitem', { name: '编辑文本' }).click()
    await $('#editor').fill('discard')
    await $('#editor').press('Escape')
    await $('dialog').last().locator('[type=submit]').click()
    await $('#editor').waitFor({ state: 'hidden' })
    assert.equal(await read('remote/UI upload.txt'), '已修改\n<script>保留为原文</script>')
    await $('#transfer [data-action=uploadFolder]').click()
    const folder = $('.file-row').filter({ hasText: 'UI 文件夹' })
    await folder.locator('[data-action=download]').click()
    await $('.job[data-state=done]').nth(3).waitFor()
    assert.equal(await read('UI 接收/UI 文件夹/嵌套文件.txt'), 'Hello folder')
    await $('#transfer [data-action=distribute]').click()
    assert.equal(await $('.destinations input').count(), 1)
    await $('dialog header [data-action=dismiss]').click()
    console.log('Passed remote editor save, discard, folder transfer and deduplicated targets')
    await $('#alerts .toast').first().waitFor({ state: 'detached' })
    await shot('07-files')
    await p4.files(read)
    await filesTest(page, shot, read)
    await filterTest(page, shot, dir, read)
    await $('#nav [data-action=sessionView]').click()
    await $('.pane.focused .terminal-frame').click({ position: { x: 60, y: 60 } })
    await page.keyboard.type('cd /silent')
    await page.keyboard.press('Enter')
    await wait(200)
    await $('#nav [data-action=transfer]').click()
    await $('#transfer [data-action=cwd]').click()
    await page.waitForFunction(() => document.querySelector('#path').value === '/silent')
    await $('#transfer [data-action=home]').click()
    await page.waitForFunction(() => document.querySelector('#path').value === '/')
    await $('.file-row').first().waitFor()
    await $('#nav [data-action=monitor]').click()
    await $('.metric').first().waitFor()
    assert.equal(await $('.monitor-row[data-peer]').count(), 1)
    assert.equal(await $('.trend').count(), 4)
    // CPU utilisation is a delta. The initial sample only shows load.
    await page.waitForFunction(() => /\d+\.\d%/.test(document.querySelector('.metric')?.innerText || ''))
    await shot('19-monitor')
    await narrowPage(page, shot, 'monitor', ['#monitor', '#monitor .page-head'])
    assert.match(await $('.metric').first().innerText(), /\d+\.\d%/)
    await $('#nav [data-action=logs]').click()
    await narrowPage(page, shot, 'logs', ['#logs', '#logs .page-head'])
    assert.match(await $('.log-text').innerText(), /tester@lab/)
    await $('#logs [data-action=archive]').click()
    await $('.clip-row').first().waitFor()
    await $('.archive-search [name=name]').fill('tester')
    await $('.archive-search [name=text]').fill('tester@lab')
    await $('.archive-search [type=submit]').click()
    await $('.clip-row').filter({ hasText: '匹配于' }).first().waitFor()
    await $('.clip-row [data-action=replay]').first().click()
    await page.waitForFunction(() =>
      document.querySelector('.movie-host .xterm-rows')?.innerText.includes('tester@lab'),
    )
    await $('[data-action=replayStart]').click()
    await $('.play-controls select').selectOption('4')
    await wait(500)
    await shot('12-playback')
    await $('dialog footer [type=submit]').click()
    await $('.clip-row [data-action=remove]').first().click()
    await $('dialog footer [type=submit]').click()
    await $('.archive-search [type=submit]:enabled').waitFor()
    console.log('Passed encrypted archive, keyword lookup, replay and removal')
    await $('#nav [data-action=sessionView]').click()
    await $('[data-tab] [data-action=close]').first().click()
    await $('[data-tab] [data-action=close]').first().click()
    await page.setViewportSize({ width: 800, height: 476 })
    await $('#sidebar').waitFor({ state: 'hidden' })
    await $('#welcome [data-saved]').first().waitFor()
    await $('#welcome [data-action=sessions]').click()
    await $('div.host').click()
    await $('[data-tab][data-state=ready]').waitFor()
    assert.equal(await $('#sidebar').isVisible(), false)
    await page.setViewportSize({ width: 1400, height: 875 })
    await $('#sidebar').waitFor()
    assert.equal(await dialog().count(), 0)
    console.log('Passed real UI SSH login, duplicate, SFTP, monitoring, logs and reconnect')
  }
  await $('#credentials').click()
  await act('add').click()
  await $('dialog [name=name]').fill('测试账号')
  await $('dialog [name=user]').fill('tester')
  await $('dialog [name=default]').check()
  await $('dialog [type=submit]').click()
  await $('.cred-row').waitFor()
  await $('dialog [type=submit]').click()
  await $('#addSession').click()
  assert.equal(await $('dialog [name=user]').inputValue(), 'tester')
  assert.equal(await $('dialog [name=password]').isVisible(), false)
  await $('dialog [name=credential]').selectOption('')
  assert.equal(await $('dialog [name=password]').isVisible(), true)
  await $('dialog header button').click()
  await $('#library').click()
  await page.getByRole('menuitem', { name: '导入服务器 CSV' }).click()
  const previousRows = await $('.host').count()
  await page.setViewportSize({ width: 800, height: 476 })
  await $('#sidebar').waitFor({ state: 'hidden' })
  await $('dialog [type=submit]').click()
  await $('#alerts .toast').filter({ hasText: '已导入 1000' }).first().waitFor()
  assert.equal(await $('.host').count(), previousRows, 'hidden inventory rendered during import')
  assert.ok(await $('#choice').isVisible(), 'quick connect lost its credential picker')
  await page.setViewportSize({ width: 1400, height: 875 })
  await $('#sidebar').waitFor()
  await $('.group-title').first().waitFor()
  assert.equal(await $('.group-title').count(), 40)
  await $('#query').fill('server-299.')
  assert.equal(await $('.host').count(), 1)
  await $('#query').fill('')
  assert.ok((await $('.host').count()) >= 1000)
  const timings = await page.evaluate(() => {
    const q = document.querySelector('#query')
    const times = []
    for (const value of ['server-4', 'server-48', 'server-487.', '', '开发-1', 'server-400.', '']) {
      const started = performance.now()
      q.value = value
      q.dispatchEvent(new Event('input', { bubbles: true }))
      const count = document.querySelectorAll('.host').length
      if (!count || (value === 'server-487.' && count !== 1)) throw Error('bad filtered count')
      document.querySelector('#hosts').getBoundingClientRect()
      times.push(Math.round(performance.now() - started))
    }
    return times
  })
  console.log('1000-session list, filter and reset (ms)', timings.join(', '))
  await p4.groups()
  if (process.env.XTP_MAC_FIXTURES) {
    const openMac = async () => {
      await $('#library').click()
      await page.getByRole('menuitem', { name: '导入 Mac 会话 (.xtp)' }).click()
      await $('dialog [name=password]').fill('fixture-测试')
      await btn('预览会话').click()
      await btn('合并到本机').waitFor()
      assert.match(await dialog().innerText(), /研发服务/)
      assert.doesNotMatch(await dialog().innerText(), /TEST-SECRET/)
    }
    const n = await $('.host').count()
    await openMac()
    await $('#alerts .toast').first().waitFor({ state: 'detached' })
    await shot('08-migrate')
    await $('dialog header button').click()
    assert.equal(await $('.host').count(), n)
    await openMac()
    await btn('合并到本机').click()
    await $('.host').filter({ hasText: '研发服务' }).first().waitFor({ state: 'attached' })
    assert.equal(await $('.host').count(), n + 2)
    console.log('Passed Mac encrypted backup preview, cancel and merge')
  }
  const countBeforeBackup = await $('.host').count()
  const goBackup = async () => {
    await $('#nav [data-action=settings]').click()
    await btn('备份与恢复').click()
    await btn('创建备份').waitFor()
  }
  const cancelSettings = () => $('.settings-body [data-action=cancel]').click()
  const secret = 'test-ui-备份密码'
  await goBackup()
  await $('#alerts .toast').first().waitFor({ state: 'detached' })
  await shot('09-backup')
  await page.setViewportSize({ width: 920, height: 600 })
  const fits = (item) => item.evaluate((el) => el.scrollWidth <= el.clientWidth + 1)
  assert.ok(await fits($('.backup-actions')))
  await btn('创建备份').click()
  assert.ok(await fits($('dialog .modal-body')))
  assert.equal(await $('dialog [name=withPasswords]').isChecked(), false)
  await $('dialog [name=password]').fill(secret)
  await $('dialog [name=confirm]').fill('bad-test')
  await $('dialog [type=submit]').click()
  await $('dialog .form-error').waitFor()
  await $('dialog [name=confirm]').fill(secret)
  await $('dialog [name=withPasswords]').check()
  await $('dialog [type=submit]').click()
  await dialog().waitFor({ state: 'detached' })
  const sealed = await fs.readFile(path.join(dir, 'ui-backup.xtpw'))
  assert.equal(sealed.includes('server-299.'), false)
  assert.equal(sealed.includes(secret), false)
  await cancelSettings()
  await $('#query').fill('server-299.')
  await $('.host').click({ button: 'right' })
  await page.getByRole('menuitem', { name: '删除会话' }).click()
  await $('dialog [type=submit]').click()
  await $('.host').waitFor({ state: 'detached' })
  await $('#query').fill('')
  assert.equal(await $('.host').count(), countBeforeBackup - 1)
  await $('#theme').click()
  await $('html[data-theme=light]').waitFor()
  await goBackup()
  const openBackup = async (wrong) => {
    await btn('选择备份').click()
    if (wrong) {
      await $('dialog [name=password]').fill('incorrect-test-key')
      await btn('解锁并预览').click()
      await $('dialog .form-error').waitFor()
      assert.match(await $('dialog .form-error').innerText(), /密码不正确/)
    }
    await $('dialog [name=password]').fill(secret)
    await btn('解锁并预览').click()
    await btn('确认合并').waitFor()
    assert.equal(await $('dialog [name=withSettings]').isChecked(), false)
    const numbers = await $('dialog .backup-metrics b').allTextContents()
    assert.deepEqual(numbers, ['1', String(countBeforeBackup - 1), '0', '0', '0', '0', '0', '0'])
    assert.doesNotMatch(await dialog().innerText(), /example\.org|test-ui-/)
  }
  await openBackup(true)
  assert.ok(await fits($('dialog .modal-body')))
  const confirmPosition = await btn('确认合并').boundingBox()
  assert.ok(confirmPosition.y >= 0 && confirmPosition.y + confirmPosition.height <= 600)
  await page.setViewportSize({ width: 1400, height: 875 })
  await $('#alerts .toast').first().waitFor({ state: 'detached' })
  await shot('10-restore')
  await $('dialog header [data-action=dismiss]').click()
  assert.equal(await $('.host').count(), countBeforeBackup - 1)
  await openBackup(false)
  await $('dialog [name=withSettings]').check()
  await btn('确认合并').click()
  await $('html[data-theme=dark]').waitFor()
  await cancelSettings()
  assert.equal(await $('.host').count(), countBeforeBackup)
  await $('#query').fill('server-299.')
  assert.equal(await $('.host').count(), 1)
  await $('#query').fill('')
  if (process.env.XTP_LAB_PY) {
    assert.equal(await $('[data-tab][data-state=ready]').count(), 1)
    await $('#command').fill('echo still-connected')
    await $('#command').press('Enter')
    await page.waitForFunction(() =>
      document.querySelector('.xterm-rows').innerText.includes('still-connected'),
    )
  }
  console.log(
    'Passed encrypted export, incorrect password, preview cancellation, duplicate-safe restore and live connection',
  )
  await addLocal()
  await $('#nav [data-action=settings]').click()
  await $('select[name=startup]').selectOption('layout')
  await $('.settings-nav [data-action="3"]').click()
  await $('.settings-pane [data-action=new]').click()
  await $('[name=commandname]').last().fill('参数测试')
  await $('[name=commandtext]').last().fill('echo {{内容}}')
  await $('.settings-nav [data-action="4"]').click()
  await $('[name=reconnect]').check()
  await $('[name=retrySeconds]').selectOption('1')
  await btn('完成').click()
  await btn('参数测试').click()
  await $('dialog [name=var0]').fill('试用')
  await btn('填入命令栏').click()
  assert.equal(await command.inputValue(), 'echo 试用')
  await command.fill('')
  if (process.env.XTP_LAB_PY) {
    await $('#scope').click()
    assert.equal(await $('.targets [name=id]').count(), 1)
    await btn('取消').click()
    await drag(focusTab(1), $('.pane-body'), 0.95, 0.5)
    assert.equal(await $('.pane').count(), 2)
  }
  await p4.spaces()
  await wait(650)
  await page.reload()
  await $('body.ready').waitFor()
  assert.equal(await $('[data-tab]').count(), process.env.XTP_LAB_PY ? 2 : 1)
  assert.equal(await $('.pane').count(), process.env.XTP_LAB_PY ? 2 : 1)
  assert.equal(await $('[data-tab][data-state=ready]').count(), 0)
  assert.equal(await $('#syncInput').getAttribute('aria-pressed'), 'false')
  assert.equal(await command.inputValue(), '')
  console.log('Passed command parameters, local/SSH separation and offline workspace recovery')
  await $('#nav [data-action=settings]').click()
  await $('.settings-nav [data-action="0"]').click()
  await $('select[name=startup]').selectOption('connect')
  await btn('完成').click()
  await wait(400)
  await page.reload()
  await $('body.ready').waitFor()
  const readyTabs = $('[data-tab][data-state=ready]')
  await readyTabs.nth(process.env.XTP_LAB_PY ? 1 : 0).waitFor()
  assert.equal(await $('dialog').count(), 0)
  if (process.env.XTP_LAB_PY) {
    const sshTab = $('[data-tab]').filter({ hasText: '127.0.0.1' })
    const before = await sshTab.getAttribute('data-tab')
    await sshTab.click()
    await command.fill('echo do-not-replay')
    await command.press('Enter')
    await page.waitForFunction(() => document.body.innerText.includes('reply: echo do-not-replay'))
    dropLab()
    await btn('停止重试').waitFor()
    await readyTabs.nth(1).waitFor()
    assert.notEqual(await sshTab.getAttribute('data-tab'), before)
    assert.equal(await $('.pane').count(), 2)
    assert.equal(await $('dialog').count(), 0)
    await sshTab.click()
    await command.fill('echo after-recovery')
    await command.press('Enter')
    await page.waitForFunction(() => document.body.innerText.includes('reply: echo after-recovery'))
    assert.ok(!(await $('body').innerText()).includes('do-not-replay'))
    dropLab()
    await btn('停止重试').click()
    await wait(1300)
    assert.equal(await readyTabs.count(), 1)
    assert.equal(labLinks.size, 0)
    console.log(
      'Passed live SSH loss, automatic reconnection in place, no command replay, explicit retry cancellation',
    )
  }
  console.log('Passed opt-in startup connections')
  await extrasTest(page, shot)
  assert.deepEqual(errors, [])
  console.log('Desktop smoke passed')
} catch (e) {
  console.error(e.message.slice(0, 450))
  await shot('failure').catch(() => {})
  console.error((await $('body').innerText()).slice(-700))
  throw e
} finally {
  dropLab()
  if (relay.listening) relay.close()
  await browser.close()
}
