import { spawnSync } from 'node:child_process'
import { defineConfig } from 'vite'
import { svelte } from '@sveltejs/vite-plugin-svelte'

const commit = spawnSync('git', ['log', '-1', '--date=format:%Y.%m.%d', '--format=%cd (%h)'], { encoding: 'utf8' })

export default defineConfig({
  plugins: [svelte()],
  define: { 'import.meta.env.VITE_APP_VERSION': JSON.stringify(commit.stdout?.trim() || 'Development') },
})
