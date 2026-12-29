import assert from 'node:assert/strict'

// Test-only transport. Runs only against the synthetic Bash PTYs that the Go
// lab created. Commands are constant, and no host configuration is loaded.
export async function loadTest(page, addLocal, drag) {
  const $ = (s) => page.locator(s)
  const cdp = await page.context().newCDPSession(page)
  const heap = async () => {
    await cdp.send('HeapProfiler.collectGarbage')
    const stats = await cdp.send('Runtime.getHeapUsage')
    const dom = await cdp.send('Memory.getDOMCounters')
    return [
      +(stats.usedSize / 1048576).toFixed(1),
      dom.nodes,
      dom.jsEventListeners,
      +((stats.backingStorageSize || 0) / 1048576).toFixed(1),
    ]
  }
  const tabs = $('[data-tab]')
  const body = $('.pane-body')
  const closeAll = async () => {
    while (await tabs.count()) await $('[data-tab] [data-action=close]').first().click()
    await $('#welcome').waitFor()
    await page.waitForTimeout(350)
  }
  const count = Number(process.env.XTP_LOAD_TABS || 20)
  assert.ok(Number.isInteger(count) && count >= 2 && count <= 40)
  console.log('concurrent output test with', count, 'tabs')
  const start = await heap()
  const used = []
  const clean = []
  const send = async (round, lines) => {
    await page.evaluate(
      async ([round, lines]) => {
        const tabs = Array.from(document.querySelectorAll('[data-tab]'))
        await Promise.all(
          tabs.map((tab, i) =>
            window.go.main.Desktop.Call(
              'input',
              JSON.stringify({
                id: tab.dataset.tab,
                text: `i=0; while [ "$i" -lt ${lines} ]; do echo "[$i] 0123456789 abcdefghijklmnopqrstuvwxyz 终端输出"; i=$((i+1)); done; printf 'END-%d-%d-%d\\n' ${round} ${i} "$i"\r`,
              }),
            ),
          ),
        )
      },
      [round, lines],
    )
    await page.waitForFunction(
      ([round, lines]) =>
        Array.from(document.querySelectorAll('[data-tab]')).every((t, i) => {
          const el = document.querySelector('[data-id="' + t.dataset.tab + '"] .xterm-rows')
          return (
            el.textContent.includes('END-' + round + '-' + i + '-' + lines) ||
            t.getAttribute('aria-selected') === 'false'
          )
        }),
      [round, lines],
      { timeout: 30000 },
    )
    for (let i = 0; i < count; i++) {
      await tabs.nth(i).click()
      await page.waitForFunction(
        (s) => document.querySelector('.tab-view:not([hidden]) .xterm-rows').textContent.includes(s),
        'END-' + round + '-' + i + '-' + lines,
        { timeout: 12000 },
      )
    }
  }
  for (let cycle = 0; cycle < 3; cycle++) {
    for (let i = 0; i < count; i++) await addLocal()
    const before = new Set(await tabs.evaluateAll((els) => els.map((v) => v.dataset.tab)))
    for (let n = 0; n < 4; n++) {
      const at = Date.now()
      await send(cycle * 4 + n, 4000)
      const memory = await heap()
      used.push(memory[0])
      console.log('load sample', cycle, n, Date.now() - at, 'ms', memory.join('/'))
    }
    for (let n = 0; n < 8; n++) {
      await tabs.first().scrollIntoViewIfNeeded()
      await drag(tabs.first(), body.first(), 0.96, 0.55)
      assert.equal(await body.count(), 2)
      await drag($('.pane').nth(1).locator('[data-tab]').first(), body.first(), 0.5, 0.5)
      assert.equal(await body.count(), 1)
      assert.equal(await $('.tab-view:not([hidden])').count(), 1)
      assert.equal(await $('.ended').count(), 0)
      assert.deepEqual(new Set(await tabs.evaluateAll((els) => els.map((v) => v.dataset.tab))), before)
    }
    await $('.tab-view:not([hidden]) .xterm-screen').click()
    await page.keyboard.type('printf "POST-%d\\n" 1234')
    await page.keyboard.press('Enter')
    await page.waitForFunction(() =>
      document.querySelector('.tab-view:not([hidden]) .xterm-rows').textContent.includes('POST-1234'),
    )
    await closeAll()
    clean.push(await heap())
  }
  console.log(
    'load metrics (JS heap MiB / DOM nodes / listeners / backing store MiB)',
    JSON.stringify({ start, used, clean }),
  )
  assert.ok(clean.at(-1)[0] < clean[0][0] + 6, 'retained too much JS heap')
  assert.ok(clean.at(-1)[1] < clean[0][1] + 150, 'stale DOM nodes remained')
  assert.ok(clean.at(-1)[3] < clean[0][3] + 6, 'backing storage not released')
  await cdp.detach()
}
