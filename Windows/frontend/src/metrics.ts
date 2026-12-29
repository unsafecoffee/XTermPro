import type { Settings } from './api.ts'
export type Raw = Record<string, number[]>
export type Sample = { cpu: number; mem: number; disk: number; rx: number; tx: number }
export type Key = 'cpu' | 'mem' | 'disk'
export const labels = { cpu: 'CPU', mem: '内存', disk: '系统盘' }
export function measure(data: Raw, prev?: Raw): Sample {
  const ratio = ([all, used]: number[] = []) =>
    all > 0 && used >= 0 ? Math.min(100, (100 * used) / all) : NaN
  const delta = (key: string, i: number) => data[key]?.[i] - prev?.[key]?.[i]!
  const total = delta('CPU', 0),
    idle = delta('CPU', 1)
  const elapsed = delta('UP', 0)
  const rate = (i: number) => (elapsed > 0 && delta('NET', i) >= 0 ? delta('NET', i) / elapsed : NaN)
  return {
    cpu: total > 0 && idle >= 0 && idle <= total ? 100 * (1 - idle / total) : NaN,
    mem: ratio(data.MEM),
    disk: ratio(data.DISK),
    rx: rate(0),
    tx: rate(1),
  }
}
export function thresholds(s: Settings) {
  return { cpu: s.limitCPU || 90, mem: s.limitMem || 90, disk: s.limitDisk || 85 }
}
export function assess(sample: Sample, limits: Record<Key, number>, high: Set<Key>) {
  const alerts: string[] = []
  for (const k of ['cpu', 'mem', 'disk'] as const) {
    const n = sample[k]
    if (!Number.isFinite(n)) continue
    if (n >= limits[k] && !high.has(k)) {
      high.add(k)
      alerts.push(labels[k] + ' ' + n.toFixed(1) + '%')
    } else if (n <= Math.max(0, limits[k] - 5)) high.delete(k)
  }
  return alerts
}
