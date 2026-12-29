import { build } from 'esbuild'
import { copyFile, mkdir, writeFile } from 'node:fs/promises'
import { execFileSync } from 'node:child_process'
await mkdir('frontend/dist', { recursive: true })
execFileSync('go', ['run', './cmd/assets'], { stdio: 'inherit' })
await copyFile('frontend/index.html', 'frontend/dist/index.html')
await copyFile('../Docs/Images/icon.png', 'frontend/dist/icon.png')
const result = await build({
  entryPoints: ['frontend/src/main.ts'],
  bundle: true,
  external: ['/walls/*'],
  target: 'chrome110',
  legalComments: 'external',
  minify: true,
  outfile: 'frontend/dist/main.js',
  format: 'iife',
  metafile: true,
  logLevel: 'info',
})
await mkdir('out', { recursive: true })
await writeFile('out/bundle.json', JSON.stringify(result.metafile))
