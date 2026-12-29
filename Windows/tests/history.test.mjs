import assert from 'node:assert/strict'
import test from 'node:test'
import { CommandHistory, historyKey } from '../frontend/src/history.ts'
import { blankHost } from '../frontend/src/api.ts'
const line = (text = '', caret = text.length) => ({ text, caret })

test('prefix search keeps the caret fixed and restores the complete draft, including the suffix', () => {
  const entries = new CommandHistory()
  for (const s of ['ss -lt', 'ls', 'ss -lntp', 'ps -ef', 'ss -ti | vim -', 'echo ss', 'ss -ti | vim -'])
    entries.record('dev', s)
  const draft = line('ss -draft', 2)
  const first = entries.move('dev', draft, true, true)
  assert.deepEqual(first, line('ss -ti | vim -', 2))
  entries.record('dev', 'ss -new')
  const second = entries.move('dev', first, true, true)
  assert.deepEqual(second, line('ss -lntp', 2))
  const last = entries.move('dev', second, true, true)
  assert.deepEqual(last, line('ss -lt', 2))
  assert.equal(entries.move('dev', last, true, true), undefined)
  assert.deepEqual(entries.move('dev', last, false, true), second)
  assert.deepEqual(entries.move('dev', second, false, true), first)
  assert.deepEqual(entries.move('dev', first, false, true), draft)
  assert.equal(entries.move('dev', draft, false, true), undefined)
  assert.deepEqual(entries.move('dev', draft, true, true), line('ss -new', 2))
  assert.deepEqual(entries.cancel(), draft)
  assert.deepEqual(entries.move('dev', draft, true, false), line('ss -new'))
  assert.equal(entries.move('dev', line('no match'), true, true), undefined)
})

test('history is separated by endpoint, account, port and local shell', () => {
  const h = { ...blankHost(), host: 'Lab', user: 'test' }
  const entries = new CommandHistory()
  const scope = historyKey(h)
  assert.equal(scope, historyKey({ ...h, host: 'lab', name: 'Duplicate' }))
  entries.record(scope, 'echo 开发')
  assert.deepEqual(entries.move(scope, line('echo 开'), true, true), line('echo 开发', 6))
  for (const change of [{ user: 'dev' }, { host: 'other' }, { port: 2222 }])
    assert.equal(entries.move(historyKey({ ...h, ...change }), line(), true, true), undefined)
  const local = { ...h, protocol: 'local' }
  assert.notEqual(historyKey(local, 'cmd'), historyKey(local, 'powershell'))
  assert.equal(entries.move(scope, line('echo 开发\n'), true, false), undefined)
  entries.discard()
  assert.equal(entries.move(scope, line(), true, true), undefined)
})

test('ignore multiline, opt-out, control and common sensitive arguments, bound recent entries', () => {
  const entries = new CommandHistory()
  for (const s of [
    ' echo hidden',
    'echo test\npwd',
    'ab\r',
    'TOKEN=example',
    'a'.repeat(2049),
    'echo \x1b[32m',
    'test --password=demo',
    'https://user:pass@example.com',
  ])
    entries.record('dev', s)
  assert.equal(entries.move('dev', line(), true, true), undefined)
  entries.record('dev', 'earliest')
  for (let i = 0; i < 1000; i++) entries.record('dev', 'echo ' + i)
  assert.equal(entries.move('dev', line('ear'), true, true), undefined)
  assert.deepEqual(entries.move('dev', line(), true, false), line('echo 999'))
})
