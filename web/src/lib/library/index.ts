import { forgetLegacyQueue } from '../player/storage'
import type { LibraryState, PlexSignIn } from '../contract'
import { serverPath } from './plex'
import type { BrowserLibrary, LibraryPreferences } from './preferences'
import { bindCloudOwner, legacySessionKey, parse, readSessions, readStoredSessions, removeSession, restoreCloudOwner, sessionsKey, setSession, writeSessions } from './session'
import { SessionRevision, visibleSessions } from './sessionRevision'
import { sourceAccount } from './source'
import type { Bootstrap, LibraryWorker, WorkerEvent } from './worker'

const preferencesKey = 'ensemble.library.preferences'

function stored(key: string) {
  try { return localStorage.getItem(key) } catch { return null }
}

function savePreferences(value: LibraryPreferences) {
  try { localStorage.setItem(preferencesKey, JSON.stringify(value)) } catch {}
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

export function createLibrary(ownerKey?: string): BrowserLibrary {
  let sessions = readSessions({ getItem: stored })
  if (ownerKey) {
    try { sessions = restoreCloudOwner(sessions, localStorage, ownerKey) } catch {}
  }
  const worker = new Worker(new URL('./worker.ts', import.meta.url), { type: 'module', name: 'ensemble-library' })
  const subscribers = new Set<(state: LibraryState) => void>()
  const cloudEdits = new Set<(scope: string, delta: LibraryPreferences, version: number) => void>()
  const replies = new Map<number, { resolve(value: unknown): void; reject(error: Error): void }>()
  const art = new Map<string, string>()
  const revisions = new SessionRevision()
  const sessionSubscribers = new Set<() => void>()
  const ids = (value: ReturnType<typeof readSessions>) => new Set(value.accounts.map(session => session.account.id))
  let accountIDs = ids(sessions)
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

  async function mutateSessions(edit = (current: typeof sessions) => current, owner?: string | null) {
    const change = await navigator.locks.request(sessionsKey, async () => {
      const revision = await revisions.read()
      const persisted = await visibleSessions(localStorage, revision, ownerKey)
      const reconcile = (current: typeof sessions) => {
        const visibleOwner = ownerKey ? localStorage.getItem(ownerKey) : null
        const checked = ownerKey && (owner === undefined || visibleOwner === owner)
          ? restoreCloudOwner(current, localStorage, ownerKey) : current
        return owner === undefined ? edit(checked) : bindCloudOwner(checked, owner, visibleOwner)
      }
      let current = readSessions(localStorage, persisted)
      let next = reconcile(current)
      const updateOwner = ownerKey && owner !== undefined && localStorage.getItem(ownerKey) !== owner
      const recoverRevision = (persisted.revision ?? 0) < (revision ?? 0)
      if (updateOwner || recoverRevision || JSON.stringify(next) !== localStorage.getItem(sessionsKey)) {
        const nextRevision = Math.max(persisted.revision ?? 0, revision ?? 0) + 1
        await revisions.reserve(nextRevision)
        current = readSessions(localStorage, readStoredSessions(localStorage))
        next = { ...reconcile(current), revision: nextRevision }
        if (ownerKey && owner !== undefined) {
          if (owner === null) localStorage.removeItem(ownerKey)
          else localStorage.setItem(ownerKey, owner)
        }
        writeSessions(localStorage, next)
      }
      const previous = sessions
      sessions = next
      if (next.epoch !== previous.epoch) void request('cancelSignIn').catch(() => {})
      accountIDs = ids(next)
      const forgotten = [...new Set([...ids(previous), ...ids(persisted), ...ids(current)])]
        .filter(id => !accountIDs.has(id))
      for (const id of forgotten) forgetLegacyQueue(localStorage, id)
      if (!forgotten.length && JSON.stringify(next.accounts) === JSON.stringify(previous.accounts)) return
      for (const key of art.keys()) {
        if (!accountIDs.has(sourceAccount(key)!)) art.delete(key)
      }
      const applied = request('followSessions', ++sessionVersion, next.accounts, forgotten)
      const accounts = next.accounts.map(session => session.account)
      const sources = state.sources.filter(source => accountIDs.has(sourceAccount(source.key)!))
      state = {
        ...state, accounts, sources, revision: state.revision + 1,
        phase: accounts.length ? (previous.accounts.length ? state.phase : 'opening') : 'signedOut',
      }
      for (const listener of sessionSubscribers) listener()
      for (const subscriber of subscribers) subscriber(state)
      if (forgotten.length) await applied
      return { applied }
    })
    await change?.applied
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
    } else if ('preferences' in data) {
      savePreferences(data.preferences)
    } else if ('cloudEdit' in data) {
      for (const subscriber of cloudEdits) subscriber(data.scope, data.cloudEdit, data.editVersion)
    } else if ('pageLoad' in data) {
      void canLoad(data.origin).then(loaded => request('pageLoaded', data.pageLoad, loaded)).catch(() => {})
    }
  }

  worker.onerror = event => {
    event.preventDefault()
    failed = true
    const error = new Error('The library worker stopped. Reload the page to try again.')
    for (const reply of replies.values()) reply.reject(error)
    replies.clear()
    art.clear()
    state = { ...state, phase: 'ready' }
    for (const subscriber of subscribers) subscriber(state)
  }

  const input: Bootstrap = {
    locale: navigator.language, sessions: sessions.accounts,
    preferences: parse<LibraryPreferences>(stored(preferencesKey)),
  }
  void request('initialize', input).catch(() => {})
  void mutateSessions().catch(() => {})
  const networkChanged = () => { void request('networkChanged').catch(() => {}) }
  window.addEventListener('online', networkChanged)
  const setLive = (visible: boolean) => { void request('setLiveVisible', visible).catch(() => {}) }
  const followVisibility = () => setLive(!document.hidden && navigator.onLine)
  followVisibility()
  document.addEventListener('visibilitychange', followVisibility)
  window.addEventListener('online', followVisibility)
  window.addEventListener('offline', followVisibility)
  window.addEventListener('pageshow', followVisibility)
  window.addEventListener('pagehide', () => setLive(false))
  window.addEventListener('storage', event => {
    if (event.storageArea === localStorage && (event.key === legacySessionKey || event.key === sessionsKey || event.key === ownerKey || event.key === null)) {
      if (event.key === null) void request('cancelSignIn').catch(() => {})
      void mutateSessions().catch(() => {})
    }
  })
  const connection = (navigator as Navigator & { connection?: EventTarget }).connection
  connection?.addEventListener('change', networkChanged)

  return {
    get state() { return state },
    plexSession: {
      get accounts() { return accountIDs },
      get legacyAccount() { return sessions.legacyID },
      get current() {
        return JSON.stringify(readSessions({ getItem: stored }).accounts) === JSON.stringify(sessions.accounts)
      },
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
      async activate(scope, owner) {
        if (owner !== undefined) await mutateSessions(undefined, owner)
        const activated = request('activateCloud', scope)
        if (owner === null) void activated.catch(() => {})
        else await activated
      },
      apply: (scope, settings, playlists, editedThrough) => request('applyCloud', scope, settings, playlists, editedThrough),
      settings: <T>(scope: string, changes: object[]) => request('cloudSettings', scope, changes) as Promise<T>,
      songs: ids => request('sharedSongs', ids),
      subscribeEdits(listener) {
        cloudEdits.add(listener)
        return () => { cloudEdits.delete(listener) }
      },
    },
    async signIn(): Promise<PlexSignIn> {
      await mutateSessions()
      const epoch = sessions.epoch
      const { id, link } = await request('signIn', crypto.randomUUID())
      let canceled = false
      const finished = request('finishSignIn', id).then(session => mutateSessions(current => {
        if (canceled || current.epoch !== epoch) throw new Error('Plex sign-in was canceled.')
        return setSession(current, session)
      }))
      void finished.catch(() => {})
      return { link, finished, cancel() {
        canceled = true
        void request('cancelSignIn', id).catch(() => {})
      } }
    },
    async signOut(accountID) {
      await mutateSessions(current => removeSession(current, accountID)).catch(error => {
        if (!failed || (accountID === undefined ? accountIDs.size > 0 : accountIDs.has(accountID))) throw error
      })
    },
    refresh: () => request('refresh'),
    setSourceEnabled: (key, enabled) => request('setSourceEnabled', key, enabled),
    home: () => request('home'),
    plexStats: (periods, source, clearedAt) => request('plexStats', periods, source, clearedAt),
    recordedStats: (history, period) => request('recordedStats', history, period),
    plexInsights: (period, source, clearedAt) => request('plexInsights', period, source, clearedAt),
    recordedInsights: (history, period) => request('recordedInsights', history, period),
    albums: query => request('albums', query),
    artists: query => request('artists', query),
    tracks: query => request('tracks', query),
    genres: () => request('genres'),
    moods: () => request('moods'),
    mood: id => request('mood', id),
    playlists: () => request('listPlaylists'),
    playlistDestinations: ids => request('playlistDestinations', ids),
    createPlaylist: command => request('createPlaylist', command),
    editPlaylist: (id, command) => request('editPlaylist', id, command),
    resolvePins: pins => request('resolvePins', pins),
    hidden: () => request('hidden'),
    search: (text, plexServerKeys) => request('search', text, plexServerKeys),
    album: id => request('album', id),
    artist: id => request('artist', id),
    albumDetails: id => request('albumDetails', id),
    artistDetails: id => request('artistDetails', id),
    playlist: id => request('playlist', id),
    info: (kind, id) => request('info', kind, id),
    nearestTracks: ids => request('nearestTracks', ids),
    waveform: id => request('waveform', id),
    trackRadio: id => request('trackRadio', id),
    lyrics: id => request('lyrics', id),
    setFavorite: (id, favorite) => request('setFavorite', id, favorite),
    setRating: (id, rating) => request('setRating', id, rating),
    setHidden: (kind, id, hidden) => request('setHidden', kind, id, hidden),
    artworkURL(ref, pixels) {
      try {
        const [serverKey, path] = JSON.parse(ref) as [string, string]
        const template = art.get(serverKey)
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
    async playable(id, quality) {
      const value = await request('playable', id, quality)
      return {
        track: value.track,
        copiesBestFirst: value.copiesBestFirst.map(({ accountID, generation, serverKey, ratingKey, duration, direct, hls, track, source }) => ({
          accountID, direct, hls, track, source,
          report: (event, seconds) => request('report', generation, serverKey, ratingKey, duration, event, seconds),
          scrobble: () => request('scrobble', generation, serverKey, ratingKey),
        })),
      }
    },
  }
}
