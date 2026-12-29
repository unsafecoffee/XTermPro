import type { Host, Settings } from './api.ts'
export const colors: Record<string, string> = {
  deepSea: '#0D1826',
  graphite: '#17191F',
  pine: '#0D2928',
  dusk: '#292138',
  frost: '#E5EFF8',
  ricePaper: '#F8F1E4',
  whiteTea: '#E5F0E8',
  lilac: '#EDEAF6',
}
export const gallery: Record<string, Record<string, string>> = {
  风景: {
    aurora: '极光雪湾',
    mist: '云海松风',
    cape: '晚霞灯塔',
    forest: '幽谷飞瀑',
    dunes: '星河沙丘',
    canal: '雨落江南',
    train: '雪夜归途',
    reef: '浅海来信',
  },
  纯色: {
    deepSea: '深海蓝',
    graphite: '石墨黑',
    pine: '松针青',
    dusk: '暮山紫',
    frost: '雾凇蓝',
    ricePaper: '暖宣白',
    whiteTea: '白茶绿',
    lilac: '丁香灰',
  },
  原神: {
    liyue: '钟离 · 璃月灯海',
    inazuma: '雷电将军 · 稻妻月夜',
    kazuha: '枫原万叶 · 枫落远帆',
    childe: '公子 · 雪港潮声',
    hutao: '胡桃 · 蝶引灯巷',
    ganyu: '甘雨 · 云间清心',
    nahida: '纳西妲 · 林间初醒',
    furina: '芙宁娜 · 落幕听雨',
  },
  童年回忆: { console: '暑假开机', school: '放学以后', courtyard: '蒲扇与流萤', newyear: '年三十的烟花' },
}
export const isLight = (s: Settings) =>
  colors[s.wallpaper]
    ? ['frost', 'ricePaper', 'whiteTea', 'lilac'].includes(s.wallpaper)
    : s.theme === 'light'
export function imageFor(key: string, custom = '', small = false) {
  if (key === 'custom') return custom.startsWith('data:image/') ? 'url("' + custom + '")' : 'none'
  if (!key || colors[key] || !Object.values(gallery).some((group) => Object.hasOwn(group, key))) return 'none'
  return 'url("/walls/' + key + (small ? '-sm' : '') + '.jpg")'
}
export function background(s: Settings, custom: string) {
  const body = document.documentElement
  body.dataset.theme = s.theme
  body.dataset.density = s.density || 'compact'
  body.style.setProperty('--wall', imageFor(s.wallpaper, custom))
  body.style.setProperty('--wall-opacity', String(s.opacity / 100))
  body.style.setProperty('--terminal', colors[s.wallpaper] || 'var(--canvas)')
  body.style.setProperty('--ink', isLight(s) ? '#152F49' : '#E2EDF8')
}

// Keep the photo inherited from the root unless this profile overrides it.
export function profileTheme(el: HTMLElement, h: Host, s: Settings) {
  const theme = h.palette || s.theme
  const key = h.wallpaper || s.wallpaper
  const light = isLight({ ...s, theme, wallpaper: key })
  const set = (name: string, v?: string) =>
    v ? el.style.setProperty(name, v) : el.style.removeProperty(name)
  set('--terminal', colors[key] || (h.palette ? (light ? '#f4f8fc' : '#0d1826') : 'var(--canvas)'))
  set('--ink', light ? '#152F49' : '#E2EDF8')
  set('--wall', h.wallpaper ? imageFor(h.wallpaper) : '')
  return light
}

export function labelColors(name: string, active = '', inherit = '跟随会话') {
  const entries = [
    ['', inherit],
    ['#f87171', '红色 · 生产'],
    ['#f59e42', '橙色 · 预发'],
    ['#36c396', '绿色 · 测试'],
    ['#55b4f7', '蓝色 · 开发'],
    ['#b497ff', '紫色'],
    ['#ea86be', '粉色'],
  ]
  if (/^#[a-f0-9]{6}$/i.test(active) && !entries.some(([value]) => value === active))
    entries.push([active, active])
  return `<select name="${name}">${entries.map(([v, text]) => `<option value="${v}" ${v === active ? 'selected' : ''}>${text}</option>`).join('')}</select>`
}
export function profileWalls(active = '') {
  const item = (k: string, v: string) =>
    `<option value="${k}" ${k === active ? 'selected' : ''}>${v}</option>`
  return `<select name="wallpaper">${item('', '跟随全局') + item('none', '无图片')}${Object.entries(gallery)
    .map(
      ([g, ls]) =>
        `<optgroup label="${g}">${Object.entries(ls)
          .map(([k, v]) => item(k, v))
          .join('')}</optgroup>`,
    )
    .join('')}</select>`
}
