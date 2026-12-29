import { execFileSync } from 'node:child_process'
execFileSync('go', ['test', '-race', '-count=1', '-timeout=4m', '-run=TestDesktopUI', '-v', '.'], {
  env: { ...process.env, XTP_UI_LAB: '1' },
  stdio: 'inherit',
})
