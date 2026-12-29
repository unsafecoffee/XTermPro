import assert from 'node:assert/strict'
import test from 'node:test'
import { matching, parameters, substitute } from '../frontend/src/batch.ts'
test('batch separates local and SSH, ignores offline, and matches panes and groups', () => {
  const t = (id, protocol, group = 'A', state = 'ready') => ({
    id,
    host: { protocol, group },
    state,
    isShell: protocol !== 'sftp',
  })
  const list = [
    t('a', 'ssh'),
    t('b', 'local'),
    t('c', 'ssh', 'B'),
    t('d', 'ssh', 'A', 'ended'),
    t('e', 'sftp'),
    t('f', 'ssh'),
  ]
  const pick = (i, mode) =>
    matching(list, list[i], mode, new Set(['a', 'b']), new Set(['b', 'c', 'f']), 'A').map((t) => t.id)
  assert.deepEqual(pick(0, 'all'), ['a', 'c', 'f'])
  assert.deepEqual(pick(1, 'all'), ['b'])
  assert.deepEqual(pick(0, 'some'), ['a'])
  assert.deepEqual(pick(0, 'visible'), ['c', 'f'])
  assert.deepEqual(pick(0, 'group'), ['a', 'f'])
  assert.deepEqual(pick(2, 'one'), ['c'])
})
test('parameters are substituted once, repeated names prompted once, control sequences rejected', () => {
  const cmd = 'echo {{ 名称 }} {{次数}} {{名称}}'
  assert.deepEqual(parameters(cmd), ['名称', '次数'])
  assert.equal(
    substitute(
      cmd,
      new Map([
        ['名称', '$&{{次数}}'],
        ['次数', '3'],
      ]),
    ),
    'echo $&{{次数}} 3 $&{{次数}}',
  )
  assert.throws(() => substitute('{{path}}', new Map([['path', 'abc\recho x']])))
})
