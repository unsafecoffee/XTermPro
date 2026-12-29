import test from 'node:test'
import assert from 'node:assert/strict'
import { Layout, dropZone } from '../frontend/src/layout.ts'
import { parseQuick } from '../frontend/src/api.ts'

test('quick connect preserves explicit user, port and IPv6', () => {
  assert.deepEqual(parseQuick('user@[2001:db8::5]:2022'), {
    user: 'user',
    host: '2001:db8::5',
    port: 2022,
    protocol: 'ssh',
  })
  assert.equal(parseQuick('ftps://tester@example.org').port, 21)
  assert.equal(parseQuick('example.org').user, '')
  for (const bad of ['a:b@example.org', 'ssh://a:0', 'ab:99999', 'user@host/path', 'x y'])
    assert.throws(() => parseQuick(bad))
})
test('drag right to the end and collapse emptied panes', () => {
  const l = new Layout()
  for (const id of ['A', 'B', 'C']) l.add(id)
  l.move('A', l.current.id, 'center', 3)
  assert.deepEqual(l.tabs, ['B', 'C', 'A'])
  l.move('C', l.current.id, 'left')
  l.move('A', l.current.id, 'bottom')
  assert.equal(l.panes.length, 3)
  l.move('C', l.find('A').id, 'center', 0)
  assert.equal(l.panes.length, 2)
  l.remove('B')
  assert.equal(l.root.type, 'leaf')
  assert.deepEqual(l.tabs, ['C', 'A'])
  assert.equal(dropZone(0.5, 0.5), 'center')
  assert.equal(dropZone(0.98, 0.25), 'right')
  assert.equal(dropZone(0.49, 0.04), 'top')
})
test('20000 deterministic add, reorder, split, merge and close operations', () => {
  let n = 4338
  const random = () => {
    n = (Math.imul(n, 1664525) + 1013904223) >>> 0
    return n / 4294967296
  }
  const choice = (xs) => xs[Math.floor(random() * xs.length)]
  const sides = ['left', 'right', 'top', 'bottom', 'center', 'center']
  const l = new Layout(),
    ids = new Set()
  for (let i = 0; i < 20000; i++) {
    const p = choice(l.panes),
      id = choice([...ids]),
      roll = random()
    if (!p || (ids.size < 44 && roll < 0.23)) {
      const name = 's' + i
      ids.add(name)
      l.add(name, p, random() < 0.7 ? undefined : choice(sides.slice(0, 4)))
    } else if (roll < 0.44) {
      l.remove(id)
      ids.delete(id)
    } else if (roll < 0.46) l.merge()
    else if (roll < 0.53) l.focus(id)
    else l.move(id, p.id, choice(sides), Math.floor(random() * (p.tabs.length + 1)))
    const all = l.tabs
    assert.equal(all.length, ids.size)
    assert.deepEqual(new Set(all), ids)
    assert.ok(l.panes.every((leaf) => leaf.tabs.length && leaf.tabs.includes(leaf.current)))
    if (ids.size) assert.equal(l.active, l.current.current)
    else assert.equal(l.root, null)
  }
})
