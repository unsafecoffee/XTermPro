import test from 'node:test'
import assert from 'node:assert/strict'
import { assess, measure, thresholds } from '../frontend/src/metrics.ts'

test('monitor rates reflect elapsed remote seconds and handle resets and missing counters', () => {
  const a = { CPU: [100, 50], MEM: [4096, 3072], DISK: [40, 10], NET: [900, 1800], UP: [210] }
  const b = { ...a, CPU: [200, 75], NET: [1400, 3800], UP: [215] }
  const first = measure(a)
  assert.ok(Number.isNaN(first.cpu) && Number.isNaN(first.rx) && Number.isNaN(first.tx))
  assert.deepEqual(measure(b, a), { cpu: 75, mem: 75, disk: 25, rx: 100, tx: 400 })
  const reset = measure(a, b)
  assert.ok(Number.isNaN(reset.cpu) && Number.isNaN(reset.rx))
  assert.ok(Number.isNaN(measure({ ...b, NET: [0, 1] }, a).tx))
  assert.ok(Number.isNaN(measure({}, a).disk))
})

test('thresholds are independent and trigger again only after five points of recovery', () => {
  const high = new Set()
  const sample = (cpu, mem, disk) => assess({ cpu, mem, disk }, thresholds({ limitCPU: 80 }), high)
  assert.deepEqual(sample(80, 50, 85), ['CPU 80.0%', '系统盘 85.0%'])
  assert.deepEqual(sample(76, 91, 90), ['内存 91.0%'])
  assert.deepEqual(sample(NaN, NaN, NaN), [])
  assert.deepEqual(sample(88, 90, 90), [])
  assert.deepEqual(sample(75, 86, 80), [])
  assert.deepEqual(sample(80, 95, 92), ['CPU 80.0%', '系统盘 92.0%'])
})
