import { mount } from 'svelte'
import App from './App.svelte'
import { createCloud } from './lib/cloud'
import type { Services } from './lib/contract'
import { createLibrary } from './lib/library'
import { createPlayer } from './lib/player'

async function createServices(): Promise<Services> {
  if (import.meta.env.DEV && new URLSearchParams(location.search).has('sample')) {
    return (await import('./lib/sample')).createSampleServices()
  }
  const library = createLibrary()
  return { library, player: createPlayer(library), cloud: createCloud(library) }
}

const services = await createServices()

mount(App, { target: document.getElementById('app')!, props: { services } })
