import type { LibraryState, PlexSignIn } from '../contract'
import { serverPath } from './plex'
import type { BrowserLibrary, LibraryPreferences } from './preferences'
import type { Bootstrap, LibraryWorker, Session, WorkerEvent } from './worker'

const storage = {
  client: 'ensemble.plex.client',
  session: 'ensemble.plex.session',
  preferences: 'ensemble.library.preferences',
}

function stored(key: string) {
  try { return localStorage.getItem(key) } catch { return null }
}

function parse<T>(value: string | null): T | undefined {
  try {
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

function canLoad(origin: string) {
  return new Promise<boolean>(resolve => {
    const image = new Image()
    const finish = (loaded: boolean) => {
      clearTimeout(timer)
      image.onload = image.onerror = null
      resolve(loaded)
    }
    const timer = setTimeout(() => {
      finish(false)
      image.src = ''
    }, 4000)
    image.onload = () => finish(true)
    image.onerror = () => finish(false)
    image.src = `${origin}/favicon.ico?check=${crypto.randomUUID()}`
  })
}

export function createLibrary(): BrowserLibrary {
  const worker = new Worker(new URL('./worker.ts', import.meta.url), { type: 'module', name: 'ensemble-library' })
  const subscribers = new Set<(state: LibraryState) => void>()
  const cloudEdits = new Set<(scope: string, delta: LibraryPreferences, version: number) => void>()
  const replies = new Map<number, { resolve(value: unknown): void; reject(error: Error): void }>()
  const pins = new Map<number, { resolve(): void; reject(error: Error): void }>()
  const art = new Map<string, string>()
  const sessionSubscribers = new Set<() => void>()
  let persistedSession = stored(storage.session)
  let session = parse<Session>(persistedSession)
  let sessionVersion = 0
  let state: LibraryState = { phase: 'opening', accounts: [], sources: [], revision: 0 }
  let sequence = 0
  let failed = false

  function request<K extends keyof LibraryWorker>(method: K, ...args: Parameters<LibraryWorker[K]>) {
    return new Promise<Awaited<ReturnType<LibraryWorker[K]>>>((resolve, reject) => {
      if (failed) {
        reject(new Error('The library worker stopped. Reload the page to try again.'))
        return
      }
      const id = ++sequence
      replies.set(id, { resolve: value => resolve(value as Awaited<ReturnType<LibraryWorker[K]>>), reject })
      worker.postMessage({ id, method, args })
    })
  }

  function updateSession(value: string | null, next?: Session) {
    if (value === persistedSession && next?.token === session?.token && next?.account.id === session?.account.id) return
    persistedSession = value
    session = next
    for (const listener of sessionSubscribers) listener()
  }

  function followStoredSession() {
    const value = stored(storage.session)
    if (value === persistedSession) return
    const next = parse<Session>(value)
    void request('followSession', ++sessionVersion, next).catch(() => {})
    showSession(value, next, 'The Plex session changed in another tab.')
  }

  function showSession(value: string | null, next: Session | undefined, reason: string) {
    updateSession(value, next)
    const error = new Error(reason)
    for (const pin of pins.values()) pin.reject(error)
    pins.clear()
    art.clear()
    state = { phase: session ? 'opening' : 'signedOut', accounts: session ? [session.account] : [], sources: [], revision: state.revision + 1 }
    for (const listener of subscribers) listener(state)
  }

  worker.onmessage = ({ data }: MessageEvent<WorkerEvent | { id: number; result?: unknown; error?: string }>) => {
    if ('id' in data) {
      const reply = replies.get(data.id)
      replies.delete(data.id)
      if (data.error) reply?.reject(new Error(data.error))
      else reply?.resolve(data.result)
    } else if ('state' in data) {
      if (data.sessionVersion !== sessionVersion) return
      art.clear()
      for (const [server, url] of data.artwork) art.set(server, url)
      state = data.state
      for (const subscriber of subscribers) subscriber(state)
    } else if ('session' in data) {
      if (data.sessionVersion !== sessionVersion) return
      if (stored(storage.session) !== persistedSession) {
        followStoredSession()
        return
      }
      save(storage.session, data.session)
      updateSession(stored(storage.session), data.session ?? undefined)
    } else if ('preferences' in data) {
      save(storage.preferences, data.preferences)
    } else if ('cloudEdit' in data) {
      for (const subscriber of cloudEdits) subscriber(data.scope, data.cloudEdit, data.editVersion)
    } else if ('pageLoad' in data) {
      void canLoad(data.origin).then(loaded => request('pageLoaded', data.pageLoad, loaded)).catch(() => {})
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

  const clientID = parse<string>(stored(storage.client)) || crypto.randomUUID()
  save(storage.client, clientID)
  const input: Bootstrap = {
    clientID, locale: navigator.language, session,
    preferences: parse<LibraryPreferences>(stored(storage.preferences)),
  }
  void request('initialize', input).catch(() => {})
  const networkChanged = () => { void request('networkChanged').catch(() => {}) }
  window.addEventListener('online', networkChanged)
  window.addEventListener('storage', event => {
    if (event.storageArea === localStorage && (event.key === storage.session || event.key === null)) followStoredSession()
  })
  const connection = (navigator as Navigator & { connection?: EventTarget }).connection
  connection?.addEventListener('change', networkChanged)

  return {
    get state() { return state },
    plexSession: {
      get account() { return session?.account.id },
      get current() { return stored(storage.session) === persistedSession },
      subscribe(listener) {
        sessionSubscribers.add(listener)
        return () => { sessionSubscribers.delete(listener) }
      },
    },
    subscribe(listener) {
      subscribers.add(listener)
      listener(state)
      return () => { subscribers.delete(listener) }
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
    async signOut() {
      try {
        await request('signOut')
        return
      } catch (error) {
        if (!failed) throw error
      }
      save(storage.session, null)
      showSession(null, undefined, 'Plex was disconnected.')
    },
    refresh: () => request('refresh'),
    setSourceEnabled: (key, enabled) => request('setSourceEnabled', key, enabled),
    albums: query => request('albums', query),
    artists: () => request('artists'),
    tracks: query => request('tracks', query),
    genres: () => request('genres'),
    playlists: () => request('listPlaylists'),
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
        if (!template || !serverPath(path)) return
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
        copiesBestFirst: value.copiesBestFirst.map(({ generation, serverID, ratingKey, duration, direct, hls }) => ({
          direct, hls,
          report: (event, seconds) => request('report', generation, serverID, ratingKey, duration, event, seconds),
          scrobble: () => request('scrobble', generation, serverID, ratingKey),
        })),
      }
    },
  }
}
