import assert from 'node:assert/strict'
import fs from 'node:fs/promises'
import path from 'node:path'

export async function densityTest(page) {
  const $ = (s) => page.locator(s)
  const viewport = page.viewportSize()
  const settings = () => $('#nav [data-action=settings]').click()
  const save = async () => {
    await $('.settings-body [data-action=done]').click()
    await $('#settings').waitFor({ state: 'hidden' })
  }
  const terminal = () => $('.settings-nav [data-action="1"]').click()
  const size = $('.settings-pane input[name=size]')
  const layout = () => $('html').getAttribute('data-density')
  assert.equal(await layout(), 'compact')
  for (const [width, height] of [[1280, 720], [920, 600]]) {
    await page.setViewportSize({ width, height })
    for (const selector of ['.start-scroll', '#sidebar', '#titlebar']) {
      assert.ok(await $(selector).evaluate((el) =>
        el.scrollWidth <= el.clientWidth + 1 && el.scrollHeight <= el.clientHeight + 1,
      ), selector + ' overflowed at ' + width)
    }
  }
  await settings()
  await $('[data-layout-size=standard]').click()
  assert.equal(await $('#settings').getAttribute('data-density'), 'standard')
  assert.equal(await layout(), 'compact', 'preview resized the workspace')
  await $('.settings-body [data-action=cancel]').click()
  await settings()
  assert.equal(await $('[data-layout-size=compact]').getAttribute('aria-pressed'), 'true')
  await $('[data-layout-size=standard]').click()
  await terminal()
  assert.equal(await size.inputValue(), '13')
  await size.press('ArrowRight')
  await size.press('ArrowRight')
  await save()
  await page.reload()
  await $('body.ready').waitFor()
  assert.equal(await layout(), 'standard')
  await settings()
  await $('[data-layout-size=compact]').click()
  await terminal()
  assert.equal(await size.inputValue(), '15', 'lost the saved terminal size')
  await $('[data-action=resetFontSize]').click()
  assert.equal(await size.inputValue(), '13')
  await save()
  assert.equal(await layout(), 'compact')
  await page.setViewportSize(viewport)
  console.log('Passed compact home, independent density preview, cancel, persistence and font reset')
}

export async function directoryViewTest(page, dir, shot) {
  const $ = (s) => page.locator(s)
  const viewport = page.viewportSize()
  const root = await fs.mkdtemp(path.join(dir, 'remote', 'layout-'))
  const names = Array.from({ length: 181 }, (_, i) =>
    '2026-12-01_030015_Storage_Archive_Session_' + String(i + 1).padStart(3, '0'),
  )
  names[0] = '2026-12-01_000000_归档 & 校验_' + 'Session_'.repeat(10) + '001'
  await Promise.all(names.map((name) => fs.mkdir(path.join(root, name))))
  const toggle = $('.remote-side [data-action=namesOnly]')
  const rows = $('#entries .file-row')
  const first = rows.filter({ hasText: names[0] })
  try {
    await $('.remote-side [data-action=refresh]').click()
    await rows.filter({ hasText: path.basename(root) }).locator('[data-action=open]').click()
    await first.waitFor()
    await page.setViewportSize({ width: 1024, height: 600 })
    const visible = () => $('.remote-grid').evaluate((el) => {
      const b = el.getBoundingClientRect()
      return [...el.querySelectorAll('.file-row')].filter((r) => {
        const f = r.getBoundingClientRect()
        return f.top >= b.top && f.bottom <= b.bottom
      }).length
    })
    const count = await visible()
    assert.ok(count >= 12)
    assert.ok((await first.locator('bdi').textContent()).endsWith('001'))
    const entry = await first.elementHandle()
    await first.locator('.select-file').check()
    await toggle.click()
    assert.ok(await entry.evaluate((el) => el.isConnected && el.classList.contains('picked')))
    assert.equal(await visible(), 2 * count)
    await shot('08-directory-columns')
    await first.click({ button: 'right' })
    await page.getByRole('menuitem', { name: '复制名称' }).click()
    await page.waitForFunction(async (name) => (await window.runtime.ClipboardGetText()) === name, names[0])
    // On a large display, 150 rows may fit without a scroll event. The last
    // batch must still be reachable after resizing and after a fresh sort.
    assert.ok((await rows.count()) < names.length)
    await page.setViewportSize({ width: 2560, height: 1440 })
    await rows.nth(names.length - 1).waitFor()
    await $('.remote-side [data-action=order]').click()
    await first.waitFor()
    assert.equal(await first.locator('.select-file').isChecked(), true)
    await $('.remote-side [data-action=order]').click()
    await page.setViewportSize({ width: 1024, height: 600 })
    await toggle.click()
    assert.equal(await first.locator('.select-file').isChecked(), true)
    await $('.remote-side [data-column=name]').click()
    await $('.remote-side [data-column=name]').click()
    await first.locator('.select-file').uncheck()
    await page.setViewportSize({ width: 920, height: 600 })
    assert.ok(await $('.remote-grid').evaluate((el) => el.scrollWidth <= el.clientWidth))
    await $('.remote-side [data-action=up]').click()
    await page.waitForFunction(() => document.querySelector('#path').value === '/')
  } finally {
    await page.setViewportSize(viewport)
    await fs.rm(root, { recursive: true, force: true })
  }
  await $('.remote-side [data-action=refresh]').click()
  await rows.filter({ hasText: path.basename(root) }).waitFor({ state: 'detached' })
  await rows.first().waitFor()
  console.log('Passed SFTP columns, lazy fill on resize and sort, selection, Unicode names and narrow layout')
}
