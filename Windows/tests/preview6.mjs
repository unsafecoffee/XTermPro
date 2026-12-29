import assert from 'node:assert/strict'
import fs from 'node:fs/promises'
import path from 'node:path'

export async function filterTest(page, shot, dir, read) {
  const $ = (selector) => page.locator(selector)
  const root = path.join(dir, 'remote', 'events')
  const snippet = '2026-12-25 20:55:40.111 connection lost\r\n   at service.run:61\r\n'
  for (const host of ['node-a', 'node-b']) {
    const folder = path.join(root, host, 'app')
    await fs.mkdir(folder, { recursive: true })
    await fs.writeFile(
      path.join(folder, 'events.log'),
      '2026-12-25 20:50:00 old\n' + snippet + '2026-12-25 21:00:00 new\n',
    )
  }
  for (const [name, body] of [
    ['events_20261225205400-20261225205600.gz', 'compressed'],
    ['events_20261225130000-20261225130100.gz', 'unrelated'],
    ['events-other', 'no dates'],
  ])
    await fs.writeFile(path.join(root, name), body)
  await $('.remote-side [data-action=refresh]').click()
  await $('#entries .file-row').filter({ hasText: 'events' }).waitFor()
  assert.equal(await $('.advanced-files').count(), 0)
  await $('.remote-side [data-action=filterFiles]').click()
  const form = $('.advanced-files')
  await form.locator('[name=pattern]').fill('^events')
  await form.locator('.filter-name span').click()
  await form.locator('[name=nested]').check()
  await form.locator('[name=source]').selectOption('auto')
  const center = form.locator('[name=center]')
  await center.evaluate((el) => {
    el.value = '2026-12-25T20:55:40'
    el.dispatchEvent(new Event('input', { bubbles: true }))
  })
  await form.locator('[name=before]').fill('1')
  await form.locator('[name=after]').fill('1')
  await form.locator('[data-action=options]').click()
  await form.locator('[name=zone]').fill('+08:00')
  assert.equal(await form.locator('[name=ordered]').isChecked(), false)
  await form.locator('[name=ordered]').check()
  await form.locator('[data-action=options]').click()
  assert.equal(await $('.filter-results').isVisible(), false)
  const apply = form.locator('[data-apply]')
  await apply.click()
  const matches = $('.filter-results [data-known]')
  const unknown = $('.filter-results [data-unknown]')
  await matches.waitFor()
  assert.equal(await matches.innerText(), '匹配 1')
  assert.equal(await unknown.innerText(), '待确认 3')
  assert.match(
    await $('.filter-entries .file-row').first().getAttribute('title'),
    /20:54:00\.000 \+08:00.*20:56:00\.000 \+08:00/,
  )
  assert.doesNotMatch(await $('#fileCount').innerText(), /抽样/)
  // Exercise the Windows pointer-capture path in the WebView harness.
  // The system drop target itself still needs a Windows desktop.
  await page.evaluate(() =>
    Object.defineProperty(navigator, 'platform', { value: 'Win32', configurable: true }),
  )
  await form.locator('[name=probe]').check()
  const active = path.join(dir, 'remote', 'events-live.log')
  const archive = path.join(dir, 'remote', 'events_20261225205500-20261225205600.gz')
  await fs.writeFile(active, '2026-12-25 20:30:00 before\n')
  await apply.click()
  await matches.waitFor()
  assert.equal(await matches.innerText(), '匹配 3')
  await fs.appendFile(active, snippet)
  await fs.writeFile(archive, 'rotated')
  await apply.click()
  await matches.waitFor()
  assert.equal(await matches.innerText(), '匹配 5')
  await fs.unlink(active)
  await fs.unlink(archive)
  console.log('Passed explicit rescan after append and log rotation without refreshing the browser')
  await apply.click()
  await matches.waitFor()
  assert.equal(await matches.innerText(), '匹配 3')
  assert.equal(await unknown.innerText(), '待确认 1')
  await unknown.click()
  await $('.filter-entries .select-file').check()
  await matches.click()
  assert.equal(await $('.filter-entries .select-file:checked').count(), 0)
  await $('.filter-list').focus()
  await page.keyboard.press('Control+a')
  assert.equal(await $('.filter-entries .select-file:checked').count(), 3)
  await shot('20-filter')
  const done = $('.job[data-state=done]')
  const count = await done.count()
  await $('.filter-results [data-export]').click()
  await done.nth(count).waitFor()
  for (const sub of ['node-a', 'node-b'])
    assert.equal(await read('UI 接收/events/' + sub + '/app/events.log.filtered.log'), snippet)
  await $('.filter-results [data-transfer]').click()
  await done.nth(count + 1).waitFor()
  assert.equal(await read('UI 接收/events/events_20261225205400-20261225205600.gz'), 'compressed')
  await $('#localToggle').click()
  await $('.local-grid').waitFor()
  await $('#alerts .toast').first().waitFor({ state: 'detached' })
  await shot('20-filter-dual')
  const source = await $('.filter-entries .hit-name').first().boundingBox()
  const dest = await $('.local-grid').boundingBox()
  assert.ok(source && dest)
  await page.mouse.move(source.x + 20, source.y + 6)
  await page.mouse.down()
  await page.mouse.move(dest.x + 20, dest.y + 35, { steps: 14 })
  await page.mouse.up()
  await done.nth(count + 2).waitFor()
  assert.equal(
    await read('UI 接收/events/node-a/app/events (2).log'),
    '2026-12-25 20:50:00 old\n' + snippet + '2026-12-25 21:00:00 new\n',
  )
  await $('#localToggle').click()
  await page.evaluate(() => Reflect.deleteProperty(navigator, 'platform'))
  console.log('Passed multi-file pointer drag to the local pane')
  // The list must stay bounded even when jumping thousands of rows.
  const bulk = path.join(root, 'bulk')
  await fs.mkdir(bulk, { recursive: true })
  for (let batch = 0; batch < 30; batch++) {
    await Promise.all(
      Array.from({ length: 60 }, (_, i) =>
        fs.writeFile(path.join(bulk, 'sample-' + String(batch * 60 + i).padStart(4, '0') + '.txt'), 'small'),
      ),
    )
  }
  await form.locator('[name=pattern]').fill('^sample-')
  await form.locator('[name=source]').selectOption('none')
  const time = Date.now()
  await apply.click()
  await matches.waitFor()
  assert.equal(await matches.innerText(), '匹配 1800')
  const list = $('.filter-list')
  const rendered = $('.filter-entries .file-row')
  assert.ok((await rendered.count()) <= 125)
  await rendered.first().click()
  await list.evaluate((el) => {
    el.scrollTop = el.scrollHeight
  })
  await $('.filter-entries [data-index="1799"]').waitFor()
  await rendered.last().click({ modifiers: ['Shift'] })
  assert.match(await $('.filter-results [data-selected]').innerText(), /1800 项/)
  await list.evaluate((el) => {
    el.scrollTop = 0
  })
  await $('.filter-entries [data-index="0"]').waitFor()
  assert.equal(await $('.filter-entries .select-file:checked').count(), await rendered.count())
  // macOS reserves Ctrl + click for a secondary click. Exercise
  // the exact Ctrl-modified primary click sent by Windows separately.
  await rendered.nth(1).dispatchEvent('click', { ctrlKey: true, button: 0 })
  assert.match(await $('.filter-results [data-selected]').innerText(), /1799 项/)
  await $('.filter-results [data-action=order]').click()
  await $('.filter-entries [data-index="0"] .hit-name').filter({ hasText: 'sample-1799' }).waitFor()
  assert.match(await rendered.first().textContent(), /sample-1799/)
  assert.ok((await rendered.count()) <= 125)
  console.log(
    'Passed large result selection, sort and scroll',
    await rendered.count(),
    'rendered rows of 1800 in',
    Date.now() - time,
    'ms including UI actions',
  )
  await fs.rm(bulk, { recursive: true })
  await form.locator('[name=pattern]').fill('[')
  await apply.click()
  await form.locator('.filter-note.red').waitFor()
  assert.match(await form.locator('.filter-note').innerText(), /正则/)
  await form.locator('[data-action=closeFilter]').click()
  await $('#entries .file-row').first().waitFor()
  console.log(
    'Passed on-demand content, recursive time/regex matches, pending bucket, Ctrl+A, original and multiline export',
  )
}
