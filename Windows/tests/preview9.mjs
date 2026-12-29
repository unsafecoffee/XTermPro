import assert from 'node:assert/strict'

const view = async (page, width, height) => {
  await page.setViewportSize({ width, height })
  await page.evaluate(() => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(() => done()))))
}
async function fits(page, selectors) {
  for (const selector of selectors) {
    const dims = await page.locator(selector).evaluate((el) =>
      [el.scrollWidth, el.scrollHeight, el.clientWidth, el.clientHeight])
    assert.ok(dims[2] && dims[3] && dims[0] <= dims[2] + 1 && dims[1] <= dims[3] + 1,
      selector + ' overflows ' + page.viewportSize().width + 'px ' + dims.join(','))
  }
}

export async function compactWindow(page, shot) {
  const $ = (s) => page.locator(s)
  const viewport = page.viewportSize()
  const toggle = $('#toggleSidebar')
  const side = $('#sidebar')
  const main = $('main')
  assert.equal(await side.isVisible(), false)
  await $('.title-space').dblclick()
  await $('#maximize[title="还原"]').waitFor()
  await $('#maximize').click()
  await $('#maximize[title="最大化"]').waitFor()
  for (const [w, h] of [[640, 400], [720, 448], [800, 476], [960, 600], [1280, 680]]) {
    await view(page, w, h)
    await fits(page, ['#titlebar', '.start-scroll', '.home', '#status'])
    assert.equal(await toggle.getAttribute('aria-expanded'), 'false')
    if (w === 800) await shot('09-window')
  }
  await toggle.click()
  await side.waitFor()
  const dockWidth = (await side.boundingBox()).width
  assert.ok(dockWidth > 180 && dockWidth < 210)
  assert.equal((await main.boundingBox()).width, 1280 - dockWidth - 1)
  const grip = await $('#sideGrip').boundingBox()
  await page.mouse.move(grip.x, grip.y + 50)
  await page.mouse.down()
  await page.mouse.move(253, grip.y + 50, { steps: 8 })
  await page.mouse.up()
  await page.reload()
  await $('body.ready').waitFor()
  assert.equal((await side.boundingBox()).width, 253)
  await $('#sideGrip').dblclick()
  assert.equal((await side.boundingBox()).width, dockWidth)
  await view(page, 800, 476)
  await side.waitFor({ state: 'hidden' })
  await toggle.click()
  assert.equal((await main.boundingBox()).width, 800)
  assert.ok(await $('#query').evaluate((el) => el === document.activeElement))
  await shot('09-flyout')
  await page.keyboard.press('Escape')
  await side.waitFor({ state: 'hidden' })
  await toggle.click()
  await page.mouse.click(760, 75)
  await side.waitFor({ state: 'hidden' })
  await view(page, 920, 600)
  await side.waitFor()
  await toggle.click()
  await page.reload()
  await $('body.ready').waitFor()
  assert.equal(await side.isVisible(), false)
  await toggle.click()
  await page.reload()
  await $('body.ready').waitFor()
  await side.waitFor()
  await view(page, 640, 400)
  await $('#nav [data-action=settings]').click()
  const settings = $('.settings-nav button')
  for (let i = 0; i < await settings.count(); i++) {
    await settings.nth(i).click()
    const columns = await $('.settings-scroll').evaluate((el) => [el.clientWidth, el.scrollWidth])
    assert.ok(columns[0] + 1 >= columns[1], 'Overflow in settings page ' + i + ' ' + columns.join('/'))
  }
  await $('.settings-body [data-action=cancel]').click()
  await page.setViewportSize(viewport)
  await side.waitFor()
  console.log('Passed compact startup, sidebar overlay, outside click, Escape, docking and persistence')
}

export async function liveWindow(page, shot) {
  const $ = (s) => page.locator(s)
  const viewport = page.viewportSize()
  const size = () => $('#status').innerText().then((v) => v.match(/(\d+) × (\d+)/)?.slice(1).map(Number))
  for (const [w, h] of [[640, 400], [800, 476], [1280, 680], [1920, 1040]]) {
    await view(page, w, h)
    if (await $('#sidebar').isVisible()) await $('#toggleSidebar').click()
    await page.waitForFunction((width) => {
      const s = document.querySelector('.xterm-screen').getBoundingClientRect()
      return s.width > width - 48 && s.width < width && s.height < innerHeight
    }, w)
    await fits(page, ['#titlebar', '#snippets', '#composer', '#status', '.tab-strip'])
    const frame = await $('.terminal-frame').boundingBox()
    const screen = await $('.xterm-screen').boundingBox()
    const cells = await size()
    assert.ok(frame.height >= h - 154 && screen.y + screen.height <= frame.y + frame.height + 1)
    assert.ok(cells[0] >= Math.floor(w / 10) && cells[1] >= Math.floor((h - 154) / 22))
    console.log('Terminal at', w, h, 'screen px', screen.width, screen.height, 'cells', cells)
    if (w === 1280 && page.context().browser()?.browserType().name() === 'chromium')
      await fixedViewportScale(page, w, h)
    if (w === 800) {
      await shot('09-terminal')
      await $('#toggleSidebar').click()
      await $('#query').fill('terminal check')
      await page.keyboard.press('Escape')
      assert.equal(await $('#sidebar').isVisible(), false)
      assert.deepEqual(await size(), cells)
      assert.ok(await $('.xterm-helper-textarea').evaluate((el) => document.activeElement === el))
      await $('#toggleSidebar').click()
      await $('#query').fill('')
      await $('#toggleSidebar').click()
    }
  }
  await page.setViewportSize(viewport)
  await $('#toggleSidebar').click()
  await $('.xterm-screen').click()
  console.log('Passed live terminal reflow, input focus and fixed toolbar budget at 4 sizes')
}

async function fixedViewportScale(page, width, height) {
  // A simultaneous window resize would mask the case where the frame has
  // no resize notification but xterm's new row height clips the cursor.
  const session = await page.context().newCDPSession(page)
  try {
    for (const deviceScaleFactor of [1.25, 1.5, 1.75, 2, 1.25, 1]) {
      await session.send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor, mobile: false })
      await page.waitForFunction((scale) => window.devicePixelRatio === scale, deviceScaleFactor)
      await page.evaluate(() => new Promise((done) =>
        requestAnimationFrame(() => requestAnimationFrame(() => requestAnimationFrame(() => done())))))
      await page.waitForFunction(() => {
        const screen = document.querySelector('.tab-view:not([hidden]) .xterm-screen')
        const bounds = screen.getBoundingClientRect()
        const frame = screen.closest('.terminal-frame').getBoundingClientRect()
        const margin = frame.bottom - bounds.bottom
        return margin >= 2 && margin < 24 && bounds.right < frame.right && bounds.width > frame.width - 48
      })
    }
    console.log('Passed fixed-size DPI changes from 100% to 125%, 150%, 175%, 200% and back')
  } finally {
    await session.send('Emulation.clearDeviceMetricsOverride')
    await session.detach()
  }
}

export async function manyTabs(page, shot, addLocal) {
  const $ = (s) => page.locator(s)
  const viewport = page.viewportSize()
  const tabs = $('[data-tab]')
  await $('#alerts .toast').first().waitFor({ state: 'detached' })
  for (const title of ['项目目录', '构建任务', '开发环境', '服务 A', '服务 B', '日志归档']) {
    await addLocal()
    await tabs.last().click({ button: 'right' })
    await page.getByRole('menuitem', { name: '重命名与颜色', exact: true }).click()
    await $('dialog [name=alias]').fill(title)
    await $('dialog [type=submit]').click()
  }
  await $('#toggleSidebar').click()
  await view(page, 800, 476)
  await fits(page, ['.tab-list'])
  assert.equal(await tabs.count(), 6)
  await $('.tab-view:not([hidden]) .xterm-screen').click()
  // Synthetic log names on the isolated test PTY. No host or user files are read.
  await page.keyboard.type("PS1='demo ~/logs $ '; printf '\\033[2J\\033[H'; i=0; while [ $i -lt 29 ]; do printf '\\033[36m%02d:%02d\\033[0m  service-%02d   archive-2026-12-%02d.log.gz     %4d KB   \\033[32mOK\\033[0m\\n' 9 $i $((i%3+1)) $((i+1)) $((i*17+12)); i=$((i+1)); done")
  await page.keyboard.press('Enter')
  await page.waitForFunction(() => document.querySelector('.tab-view:not([hidden]) .xterm-rows').innerText.includes('archive-2026-12-29.log.gz'))
  await shot('09-tabs')
  await view(page, 1280, 680)
  await page.waitForFunction(() => document.querySelector('.xterm-screen:not([hidden])') && document.querySelector('.tab-view:not([hidden]) .xterm-screen').clientWidth > 1200)
  await shot('09-wide')
  if (page.context().browser()?.browserType().name() === 'chromium') {
    // A pending sidebar fit can run before xterm recalculates the cell height.
    // Change scale as the dock closes, with other terminal tabs already mounted.
    await $('#toggleSidebar').click()
    await page.waitForFunction(() => document.querySelector('.tab-view:not([hidden]) .xterm-screen').clientWidth < 1100)
    await $('#toggleSidebar').click()
    await fixedViewportScale(page, 1280, 680)
    await page.waitForFunction(() =>
      document.querySelector('.tab-view:not([hidden]) .xterm-rows').innerText.includes('archive-2026-12-29.log.gz'))
  }
  for (const i of [0, 3, 2, 5]) {
    await tabs.nth(i).click()
    assert.equal(await tabs.nth(i).getAttribute('aria-selected'), 'true')
  }
  await view(page, 800, 476)
  for (let i = 5; i >= 0; i--) {
    await tabs.last().locator('[data-action=close]').click()
    await page.waitForFunction((n) => document.querySelectorAll('[data-tab]').length === n, i)
  }
  await $('#welcome').waitFor()
  await page.setViewportSize(viewport)
  await $('#toggleSidebar').click()
  console.log('Passed six compact tabs, resizing, switching and closing from a narrow window')
}

export async function narrowPage(page, shot, name, selectors) {
  const viewport = page.viewportSize()
  for (const [w, h] of [[640, 400], [800, 476], [920, 600]]) {
    await view(page, w, h)
    const problems = await page.evaluate((selectors) => selectors.flatMap((s) => {
      const el = document.querySelector(s)
      return !el || !el.clientWidth || el.scrollWidth > el.clientWidth + 2
        ? [s + ' ' + el?.scrollWidth + '/' + el?.clientWidth] : []
    }), selectors)
    assert.deepEqual(problems, [], 'Overflow in ' + name + ' at ' + w + 'px ' + problems.join(', '))
    if (name === 'dual') {
      const path = await page.locator('.remote-side .path-bar').boundingBox()
      assert.ok(path.height <= 34, 'remote path wrapped at ' + w)
    }
    if (name === 'new') {
      const field = await page.locator('dialog [name=password]').boundingBox()
      const footer = await page.locator('dialog footer').boundingBox()
      assert.ok(field.y + field.height <= footer.y, 'password field clipped at ' + w)
    }
    if (w !== 920) await shot('09-' + name + '-' + w)
  }
  await page.setViewportSize(viewport)
}
