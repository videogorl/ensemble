import type { LibraryState, PlexSignIn } from '../contract'
import type { BrowserLibrary, LibraryPreferences } from './preferences'
import type { Bootstrap, Operations, Session, WorkerEvent } from './worker'

export type { BrowserLibrary, HiddenMediaMutation, LibraryFlagEntry, LibraryPreferences, LibraryPreferenceSync } from './preferences'

const storage = {
  client: 'ensemble.plex.client',
  session: 'ensemble.plex.session',
  preferences: 'ensemble.library.preferences',
}

function read<T>(key: string): T | undefined {
  try {
    const value = localStorage.getItem(key)
    return value === null ? undefined : JSON.parse(value)
  } catch {
    return undefined
  }
}

function save(key: string, value: unknown) {
  try {
    if (value === null) localStorage.removeItem(key)
    else localStorage.setItem(key, JSON.stringify(value))
  } catch {}
}

export function createLibrary(): BrowserLibrary {
  const worker = new Worker(new URL('./worker.ts', import.meta.url), { type: 'module', name: 'ensemble-library' })
  const subscribers = new Set<(state: LibraryState) => void>()
  const cloudEdits = new Set<(scope: string, delta: LibraryPreferences, version: number) => void>()
  const preferenceSubscribers = new Set<(value: LibraryPreferences) => void>()
  const replies = new Map<number, { resolve(value: unknown): void; reject(error: Error): void }>()
  const pins = new Map<number, { resolve(): void; reject(error: Error): void }>()
  const art = new Map<string, string>()
  let state: LibraryState = { phase: 'opening', sources: [], revision: 0 }
  let sequence = 0
  let failed = false

  function request<K extends keyof Operations>(method: K, ...args: Parameters<Operations[K]>) {
    return new Promise<Awaited<ReturnType<Operations[K]>>>((resolve, reject) => {
      if (failed) {
        reject(new Error('The library worker stopped. Reload the page to try again.'))
        return
      }
      const id = ++sequence
      replies.set(id, { resolve: value => resolve(value as Awaited<ReturnType<Operations[K]>>), reject })
      worker.postMessage({ id, method, args })
    })
  }

  worker.onmessage = ({ data }: MessageEvent<WorkerEvent | { id: number; result?: unknown; error?: string }>) => {
    if ('id' in data) {
      const reply = replies.get(data.id)
      replies.delete(data.id)
      if (data.error) reply?.reject(new Error(data.error))
      else reply?.resolve(data.result)
    } else if ('state' in data) {
      art.clear()
      for (const [server, url] of data.artwork) art.set(server, url)
      state = data.state
      for (const subscriber of subscribers) subscriber(state)
    } else if ('session' in data) {
      save(storage.session, data.session)
    } else if ('preferences' in data) {
      if (data.browser) save(storage.preferences, data.preferences)
      for (const subscriber of preferenceSubscribers) subscriber(data.preferences)
    } else if ('cloudEdit' in data) {
      for (const subscriber of cloudEdits) subscriber(data.scope, data.cloudEdit, data.editVersion)
    } else {
      const pin = pins.get(data.signIn)
      pins.delete(data.signIn)
      if (data.error) pin?.reject(new Error(data.error))
      else pin?.resolve()
    }
  }

  worker.onerror = event => {
    event.preventDefault()
    failed = true
    const error = new Error('The library worker stopped. Reload the page to try again.')
    for (const reply of replies.values()) reply.reject(error)
    for (const pin of pins.values()) pin.reject(error)
    replies.clear()
    pins.clear()
    art.clear()
    state = { ...state, phase: 'ready' }
    for (const subscriber of subscribers) subscriber(state)
  }

  const clientID = read<string>(storage.client) || crypto.randomUUID()
  save(storage.client, clientID)
  const input: Bootstrap = {
    clientID, locale: navigator.language, session: read<Session>(storage.session),
    preferences: read<LibraryPreferences>(storage.preferences),
  }
  void request('initialize', input).catch(() => {})
  const networkChanged = () => { void request('networkChanged').catch(() => {}) }
  window.addEventListener('online', networkChanged)
  const connection = (navigator as Navigator & { connection?: EventTarget }).connection
  connection?.addEventListener('change', networkChanged)

  return {
    get state() { return state },
    subscribe(listener) {
      subscribers.add(listener)
      listener(state)
      return () => { subscribers.delete(listener) }
    },
    preferences: {
      read: () => request('readPreferences'),
      merge: remote => request('mergePreferences', remote),
      subscribe(listener) {
        preferenceSubscribers.add(listener)
        return () => { preferenceSubscribers.delete(listener) }
      },
    },
    cloud: {
      activate: scope => request('activateCloud', scope),
      apply: (scope, settings, playlists, editedThrough) => request('applyCloud', scope, settings, playlists, editedThrough),
      settings: <T>(scope: string, changes: object[]) => request('cloudSettings', scope, changes) as Promise<T>,
      songs: ids => request('sharedSongs', ids),
      subscribeEdits(listener) {
        cloudEdits.add(listener)
        return () => { cloudEdits.delete(listener) }
      },
    },
    async signIn(): Promise<PlexSignIn> {
      const { id, link } = await request('signIn')
      const finished = new Promise<void>((resolve, reject) => pins.set(id, { resolve, reject }))
      void finished.catch(() => {})
      return { link, finished, cancel: () => { void request('cancelSignIn', id).catch(() => {}) } }
    },
    signOut: () => request('signOut'),
    refresh: () => request('refresh'),
    setSourceEnabled: (key, enabled) => request('setSourceEnabled', key, enabled),
    albums: query => request('albums', query),
    artists: () => request('artists'),
    tracks: query => request('tracks', query),
    genres: () => request('genres'),
    playlists: () => request('playlists'),
    hidden: () => request('hidden'),
    search: text => request('search', text),
    album: id => request('album', id),
    artist: id => request('artist', id),
    playlist: id => request('playlist', id),
    lyrics: id => request('lyrics', id),
    setFavorite: (id, favorite) => request('setFavorite', id, favorite),
    setHidden: (kind, id, hidden) => request('setHidden', kind, id, hidden),
    artworkURL(ref, pixels) {
      try {
        const [server, path] = JSON.parse(ref) as [string, string]
        const template = art.get(server)
        if (!template || !/^\/(?!\/)[^\\\u0000-\u0020]*$/.test(path)) return
        const size = [64, 128, 256, 384, 512, 768, 1024, 1536, 2048].find(size => size >= pixels) ?? 2048
        const url = new URL(template)
        url.searchParams.set('url', path)
        url.searchParams.set('width', String(size))
        url.searchParams.set('height', String(size))
        return url.toString()
      } catch {
        return undefined
      }
    },
    async playable(id) {
      const value = await request('playable', id)
      return {
        track: value.track,
        copiesBestFirst: value.copiesBestFirst.map(({ generation, serverID, ratingKey, key, duration, direct, hls }) => ({
          direct, hls,
          report: (event, seconds) => request('report', generation, serverID, ratingKey, key, duration, event, seconds),
          scrobble: () => request('scrobble', generation, serverID, ratingKey),
        })),
      }
    },
  }
}
