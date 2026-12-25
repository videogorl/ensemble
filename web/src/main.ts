import { mount } from 'svelte'
import App from './App.svelte'
import type { Cloud, CloudState, Services } from './lib/contract'
import { createLibrary } from './lib/library'
import { createPlayer } from './lib/player'
import { createObservable } from './lib/player/observable'

function createUnavailableCloud(): Cloud {
  const state = createObservable<CloudState>({ phase: 'unavailable', accent: 'blue' })
  const unavailable = () => Promise.reject(new Error('iCloud isn’t available here yet.'))
  return {
    get state() { return state.state },
    subscribe: state.subscribe,
    signIn: unavailable,
    signOut: unavailable,
    setAccent: async accent => state.set({ ...state.state, accent }),
    openShareLink: unavailable,
    addToSharedPlaylist: unavailable,
    removeFromSharedPlaylist: unavailable,
  }
}

async function createServices(): Promise<Services> {
  if (import.meta.env.DEV && new URLSearchParams(location.search).has('sample')) {
    return (await import('./lib/sample')).createSampleServices()
  }
  const library = createLibrary()
  return { library, player: createPlayer(library), cloud: createUnavailableCloud() }
}

const services = await createServices()

mount(App, { target: document.getElementById('app')!, props: { services } })
