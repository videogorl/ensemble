import { mount } from 'svelte'
import App from './App.svelte'
import { createCloud } from './lib/cloud'
import { cloudOwnerStorageKey, configuration } from './lib/cloud/auth'
import type { Services } from './lib/contract'
import { createLibrary } from './lib/library'
import { createPlayer } from './lib/player'
import { preloadHls } from './lib/player/engine'

async function createServices(): Promise<Services> {
  if (import.meta.env.DEV && new URLSearchParams(location.search).has('sample')) {
    return (await import('./lib/sample')).createSampleServices()
  }
  const cloudConfig = configuration(import.meta.env)
  const library = createLibrary(cloudConfig && cloudOwnerStorageKey(cloudConfig))
  const cloud = createCloud(library)
  return { library, player: createPlayer(library, { plexSession: library.plexSession, cloud }), cloud }
}

const services = await createServices()

mount(App, { target: document.getElementById('app')!, props: { services } })
preloadHls()
